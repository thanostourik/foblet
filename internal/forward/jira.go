package forward

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/url"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/thanostourik/foblet/internal/entry"
)

const (
	jiraSessionPath = "/rest/auth/1/session"
	// no retry while the entry is the same: a few wrong logins make Jira ask for a CAPTCHA, or
	// lock the account
	wrongLoginPause  = time.Hour
	failedLoginPause = time.Minute
	// a 401 this soon after a login is about something other than the session
	youngSession = 10 * time.Second
	replayLimit  = 16 << 20
	// the token Jira's pages read to send forms back; it is no login, and pages break without it
	jiraXSRFCookie = "atlassian.xsrf.token"
)

var Jira = Kind{UsesAuthorization: JiraCloud, New: func(address string, lookup entry.Lookup) Login {
	if JiraCloud(address) {
		return &tokenLogin{address: address, lookup: lookup}
	}
	return &jiraSession{address: address, lookup: lookup}
}}

func JiraCloud(address string) bool {
	parsed, err := url.Parse(address)
	return err == nil && strings.HasSuffix(strings.ToLower(parsed.Hostname()), ".atlassian.net")
}

var (
	errOwnLogin  = errors.New("this login keeps its own Jira session, and does not forward a login or logout")
	errResend    = errors.New("Jira had ended the session, and foblet logged in again, but it keeps no body over 16 MiB to send twice: send the request again")
	errNoSession = errors.New("the Jira session ended, or its entry changed, while this request waited: send the request again")
	errAnonymous = errors.New("Jira answered as if nobody were logged in, though foblet had just logged in: it did not take the session")
)

type jiraSession struct {
	address string
	lookup  entry.Lookup

	loginMu sync.Mutex

	mu       sync.Mutex
	session  session
	rejected rejection
}

type session struct {
	cookies       map[string]string
	secretCookies []string
	generation    int
	madeWith      entry.Entry
	since         time.Time
}

type rejection struct {
	with       entry.Entry
	at         time.Time
	err        error
	wrongLogin bool
}

func (j *jiraSession) RoundTrip(r *http.Request, send Send) (*http.Response, []string, error) {
	using, _, err := j.lookup(r.Context(), j.address)
	if err != nil {
		return nil, nil, err
	}
	sent := map[string]bool{}
	secrets := func() []string {
		values := []string{using.Secret}
		for value := range sent {
			values = append(values, value)
		}
		return append(values, j.sessionCookieValues()...)
	}
	// a program's own login attempt would count as a failed login of the real account, and its
	// logout would end the session for every other program
	if j.isOwnLogin(r) {
		return nil, secrets(), errOwnLogin
	}
	var body []byte
	replayable := true
	if r.Body != nil {
		if body, err = io.ReadAll(io.LimitReader(r.Body, replayLimit+1)); err != nil {
			return nil, secrets(), err
		}
		replayable = len(body) <= replayLimit
	}
	if _, err := j.ensureSession(r.Context(), using, 0, send); err != nil {
		return nil, secrets(), err
	}
	response, generation, err := j.send(r, using, body, replayable, send, sent)
	if err != nil {
		return nil, secrets(), err
	}
	reading := r.Method == http.MethodGet || r.Method == http.MethodHead
	refused := response.StatusCode >= 400 && response.StatusCode < 500
	// a write that Jira took without a session is done, and must not be done twice: its answer
	// goes back as it is
	if sessionEnded(response) && (reading || refused) {
		renewed, err := j.ensureSession(r.Context(), using, generation, send)
		if err != nil {
			response.Body.Close()
			return nil, secrets(), err
		}
		if renewed != generation && !replayable {
			response.Body.Close()
			return nil, secrets(), errResend
		}
		if renewed != generation {
			io.Copy(io.Discard, io.LimitReader(response.Body, 1<<20))
			response.Body.Close()
			if response, generation, err = j.send(r, using, body, replayable, send, sent); err != nil {
				return nil, secrets(), err
			}
		}
		// a visitor's answer, such as no issues, must not pass for the user's
		if sessionEnded(response) && response.StatusCode < 400 {
			response.Body.Close()
			return nil, secrets(), errAnonymous
		}
	}
	j.keepCookies(response, generation)
	return response, secrets(), nil
}

func (j *jiraSession) isOwnLogin(r *http.Request) bool {
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		return false
	}
	base, _ := url.Parse(j.address)
	segments, own := PathSegments(r.URL.Path), PathSegments(base.Path+jiraSessionPath)
	if len(segments) != len(own) {
		return false
	}
	// Jira also answers /rest/auth/latest/session, and any version number in that place
	version := len(own) - 2
	return slices.EqualFunc(segments[:version], own[:version], strings.EqualFold) && strings.EqualFold(segments[version+1], own[version+1])
}

func (j *jiraSession) ensureSession(ctx context.Context, using entry.Entry, ended int, send Send) (int, error) {
	j.loginMu.Lock()
	defer j.loginMu.Unlock()
	j.mu.Lock()
	current, loggedIn := j.session, len(j.session.cookies) > 0
	if j.rejected.with != using {
		j.rejected = rejection{}
	}
	j.mu.Unlock()
	if loggedIn && current.madeWith == using {
		// callers that saw the same session end share one new login
		if current.generation != ended || time.Since(current.since) < youngSession {
			return current.generation, nil
		}
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	// not on the caller's context: a caller that gives up must not undo a login that others wait
	// for, or keep a refused one from being remembered
	loginCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	cookies, err := j.login(loginCtx, using, send)
	if err != nil {
		// the ended session's cookies would still be sent, past the pause of a refused login
		j.mu.Lock()
		j.session = session{generation: current.generation + 1}
		j.mu.Unlock()
		return 0, err
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	j.session = session{cookies: map[string]string{}, generation: current.generation + 1, madeWith: using, since: time.Now()}
	for _, cookie := range cookies {
		j.session.cookies[cookie.Name] = cookie.Value
		if cookie.Name != jiraXSRFCookie {
			j.session.secretCookies = append(j.session.secretCookies, cookie.Name)
		}
	}
	return j.session.generation, nil
}

func (j *jiraSession) login(ctx context.Context, using entry.Entry, send Send) ([]*http.Cookie, error) {
	j.mu.Lock()
	rejected := j.rejected
	j.mu.Unlock()
	if rejected.err != nil && rejected.with == using {
		if rejected.wrongLogin && time.Since(rejected.at) < wrongLoginPause {
			return nil, fmt.Errorf("%w (not tried again until that entry changes, or for an hour)", rejected.err)
		}
		if time.Since(rejected.at) < failedLoginPause {
			return nil, fmt.Errorf("%w (not tried again for a minute)", rejected.err)
		}
	}

	payload, err := json.Marshal(map[string]string{"username": using.Username, "password": using.Secret})
	if err != nil {
		return nil, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, j.address+jiraSessionPath, bytes.NewReader(payload))
	if err != nil {
		return nil, err
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json")
	// send is the transport itself, not a client: a redirect must never carry the password elsewhere
	response, err := send(request)
	if err != nil {
		err = fmt.Errorf("the login at %s failed: %w", request.URL.Host, err)
		j.mu.Lock()
		j.rejected = rejection{with: using, at: time.Now(), err: err}
		j.mu.Unlock()
		return nil, err
	}
	defer response.Body.Close()
	io.Copy(io.Discard, io.LimitReader(response.Body, 1<<16))
	live := map[string]*http.Cookie{}
	for _, cookie := range response.Cookies() {
		if cleared(cookie) {
			delete(live, cookie.Name)
		} else {
			live[cookie.Name] = cookie
		}
	}
	_, xsrf := live[jiraXSRFCookie]
	var refused error
	wrongLogin := false
	switch {
	case response.StatusCode < 200 || response.StatusCode > 299:
		refused, wrongLogin = j.loginFailure(request.URL.Host, response.StatusCode)
	case len(live) == 0 || xsrf && len(live) == 1:
		refused = fmt.Errorf("the login at %s%s returned no session cookie", request.URL.Host, request.URL.Path)
	}
	if refused != nil {
		j.mu.Lock()
		j.rejected = rejection{with: using, at: time.Now(), err: refused, wrongLogin: wrongLogin}
		j.mu.Unlock()
		return nil, refused
	}
	j.mu.Lock()
	j.rejected = rejection{}
	j.mu.Unlock()
	return slices.Collect(maps.Values(live)), nil
}

func (j *jiraSession) loginFailure(host string, status int) (err error, wrongLogin bool) {
	switch status {
	case http.StatusUnauthorized:
		return fmt.Errorf("%s rejected the login: check the entry for %s", host, j.address), true
	case http.StatusForbidden:
		return fmt.Errorf("%s refused the login (403), as Jira does once it asks for a CAPTCHA after failed logins: "+
			"check the entry for %s, and sign in once in a browser", host, j.address), true
	}
	return fmt.Errorf("the login at %s failed (%d)", host, status), false
}

// Jira answers a request whose session has ended as it answers a visitor: with less data, and
// X-AUSERNAME: anonymous.
func sessionEnded(response *http.Response) bool {
	return response.StatusCode == http.StatusUnauthorized ||
		strings.EqualFold(strings.TrimSpace(response.Header.Get("X-AUSERNAME")), "anonymous")
}

func (j *jiraSession) send(r *http.Request, using entry.Entry, body []byte, replayable bool, send Send, sent map[string]bool) (*http.Response, int, error) {
	out := r.Clone(r.Context())
	switch {
	case r.Body == nil:
	case replayable && len(body) == 0:
		out.Body = http.NoBody
		out.ContentLength = 0
	case replayable:
		out.Body = io.NopCloser(bytes.NewReader(body))
		out.ContentLength = int64(len(body))
	default:
		// too large to keep for a second try: the part already read, then the rest as it comes
		out.Body = struct {
			io.Reader
			io.Closer
		}{io.MultiReader(bytes.NewReader(body), r.Body), r.Body}
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		out.Header.Set("X-Atlassian-Token", "no-check")
	}
	j.mu.Lock()
	if len(j.session.cookies) == 0 || j.session.madeWith != using {
		j.mu.Unlock()
		return nil, 0, errNoSession
	}
	generation := j.session.generation
	pairs := make([]string, 0, len(j.session.cookies))
	for name, value := range j.session.cookies {
		pairs = append(pairs, name+"="+value)
		if slices.Contains(j.session.secretCookies, name) {
			sent[value] = true
		}
	}
	j.mu.Unlock()
	sort.Strings(pairs)
	out.Header.Set("Cookie", strings.Join(pairs, "; "))
	response, err := send(out)
	return response, generation, err
}

func (j *jiraSession) keepCookies(response *http.Response, sentWith int) {
	j.mu.Lock()
	defer j.mu.Unlock()
	// an answer to a request of an older session, or of an ended one, carries cookies of that one
	if j.session.generation != sentWith || len(j.session.cookies) == 0 || sessionEnded(response) {
		return
	}
	for _, cookie := range response.Cookies() {
		if cleared(cookie) {
			delete(j.session.cookies, cookie.Name)
		} else {
			j.session.cookies[cookie.Name] = cookie.Value
			if cookie.Name != jiraXSRFCookie && !slices.Contains(j.session.secretCookies, cookie.Name) {
				j.session.secretCookies = append(j.session.secretCookies, cookie.Name)
			}
		}
	}
}

func cleared(cookie *http.Cookie) bool {
	return cookie.MaxAge < 0 || cookie.Value == "" || (cookie.MaxAge == 0 && !cookie.Expires.IsZero() && !cookie.Expires.After(time.Now()))
}

func (j *jiraSession) sessionCookieValues() []string {
	j.mu.Lock()
	defer j.mu.Unlock()
	values := make([]string, 0, len(j.session.secretCookies))
	for _, name := range j.session.secretCookies {
		values = append(values, j.session.cookies[name])
	}
	return values
}
