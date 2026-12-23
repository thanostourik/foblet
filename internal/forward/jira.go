package forward

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"regexp"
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
	noneEnded      = -1
)

var Jira = jiraKind()

var pathParameter = regexp.MustCompile(`;[^/]*`)

func jiraKind() Kind {
	var mu sync.Mutex
	byEntry := map[string]*entryLogin{}
	return Kind{UsesAuthorization: JiraCloud, New: func(address string, lookup entry.Lookup) Login {
		// loginFor builds the address from a URL it has parsed
		base, _ := url.Parse(address)
		if JiraCloud(base) {
			return &tokenLogin{address: address, lookup: lookup}
		}
		mu.Lock()
		defer mu.Unlock()
		key := entry.Normalize(address)
		if byEntry[key] == nil {
			byEntry[key] = &entryLogin{}
		}
		return &jiraSession{address: address, lookup: lookup, entry: byEntry[key]}
	}}
}

func JiraCloud(address *url.URL) bool {
	return strings.HasSuffix(strings.ToLower(address.Hostname()), ".atlassian.net")
}

var (
	errOwnLogin  = errors.New("this login keeps its own Jira session, and does not forward a login or logout")
	errNewToken  = errors.New("creating a Jira token is not forwarded: the answer would hold a new login that the caller can read")
	errResend    = errors.New("Jira had ended the session, and foblet logged in again, but it keeps no body over 16 MiB to send twice: send the request again")
	errNoSession = errors.New("the Jira session ended, or its entry changed, while this request waited: send the request again")
	errAnonymous = errors.New("Jira answered as if nobody were logged in, though foblet had just logged in: it did not take the session")
)

type jiraSession struct {
	address string
	lookup  entry.Lookup
	entry   *entryLogin

	mu      sync.Mutex
	session session
}

// The spellings of one address, such as /Jira and /jira, share their entry, so they log in one at
// a time and share the pause after a refused login.
type entryLogin struct {
	mu    sync.Mutex
	pause pause
}

type pause struct {
	with  entry.Entry
	until time.Time
	err   error
}

type session struct {
	cookies    map[string]string
	generation int
	madeWith   entry.Entry
	since      time.Time
}

func (j *jiraSession) RoundTrip(r *http.Request, send Send) (*http.Response, []string, error) {
	using, _, err := j.lookup(r.Context(), j.address)
	if err != nil {
		return nil, nil, err
	}
	secrets := []string{using.Secret}
	// a program's own login attempt would count as a failed login of the real account, and its
	// logout would end the session for every other program
	if changesJira(r, "auth", "session") {
		return nil, secrets, errOwnLogin
	}
	var body []byte
	replayable := true
	if r.Body != nil {
		if body, err = io.ReadAll(io.LimitReader(r.Body, replayLimit+1)); err != nil {
			return nil, secrets, err
		}
		replayable = len(body) <= replayLimit
	}
	if _, err := j.ensureSession(r.Context(), using, noneEnded, send); err != nil {
		return nil, secrets, err
	}
	response, generation, sent, err := j.send(r, using, body, replayable, send)
	secrets = append(secrets, sent...)
	if err != nil {
		return nil, secrets, err
	}
	reading := r.Method == http.MethodGet || r.Method == http.MethodHead
	refused := response.StatusCode >= 400 && response.StatusCode < 500
	// a write that Jira took without a session is done, and must not be done twice: its answer
	// goes back as it is
	if sessionEnded(response) && (reading || refused) {
		renewed, err := j.ensureSession(r.Context(), using, generation, send)
		if err != nil {
			response.Body.Close()
			return nil, secrets, err
		}
		if renewed != generation && !replayable {
			response.Body.Close()
			return nil, secrets, errResend
		}
		if renewed != generation {
			io.Copy(io.Discard, io.LimitReader(response.Body, 1<<20))
			response.Body.Close()
			response, generation, sent, err = j.send(r, using, body, replayable, send)
			secrets = append(secrets, sent...)
			if err != nil {
				return nil, secrets, err
			}
		}
		// a visitor's answer, such as no issues, must not pass for the user's
		if reading && sessionEnded(response) && response.StatusCode < 400 {
			response.Body.Close()
			return nil, secrets, errAnonymous
		}
	}
	j.afterAnswer(response, generation)
	for _, cookie := range response.Cookies() {
		if cookie.Name != jiraXSRFCookie {
			secrets = append(secrets, cookie.Value)
		}
	}
	return response, secrets, nil
}

func createsJiraToken(r *http.Request) bool {
	return changesJira(r, "pat", "tokens")
}

func changesJira(r *http.Request, api, resource string) bool {
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		return false
	}
	// Tomcat drops a ";" parameter before it decodes the path, so an encoded slash in one starts no
	// segment there. A server that decodes first sees one
	decodedLast, _ := url.PathUnescape(pathParameter.ReplaceAllString(r.URL.EscapedPath(), ""))
	return isJiraResource(decodedLast, api, resource) || isJiraResource(r.URL.Path, api, resource)
}

func isJiraResource(address, api, resource string) bool {
	address = strings.Join(PathSegments(address), "/")
	// Jira takes an extension, such as ".json", off the end of a REST path
	segments := PathSegments(strings.TrimSuffix(address, path.Ext(address)))
	if len(segments) < 4 {
		return false
	}
	// any version: Jira also answers /rest/auth/latest/session, and any version number in that place
	last := segments[len(segments)-4:]
	return strings.EqualFold(last[0], "rest") && strings.EqualFold(last[1], api) && strings.EqualFold(last[3], resource)
}

func (j *jiraSession) ensureSession(ctx context.Context, using entry.Entry, ended int, send Send) (int, error) {
	if current, usable := j.current(using, ended); usable {
		return current.generation, nil
	}
	j.entry.mu.Lock()
	defer j.entry.mu.Unlock()
	// callers that saw the same session end share one new login
	current, usable := j.current(using, ended)
	if usable {
		return current.generation, nil
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	// a request that waited here may hold an entry changed since: its old password would count as a
	// failed login, and end the session of the new one
	if latest, _, err := j.lookup(ctx, j.address); err != nil || latest != using {
		return 0, cmp.Or(err, errNoSession)
	}
	// not on the caller's context: a caller that gives up must not undo a login that others wait
	// for, or keep a refused one from being remembered
	loginCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	cookies, err := j.login(loginCtx, using, send)
	j.mu.Lock()
	defer j.mu.Unlock()
	// a failed login ends the session too, or its cookies would still be sent past the pause
	j.session = session{cookies: cookies, generation: current.generation + 1, madeWith: using, since: time.Now()}
	if err != nil {
		return 0, err
	}
	return j.session.generation, nil
}

func (j *jiraSession) current(using entry.Entry, ended int) (current session, usable bool) {
	j.mu.Lock()
	defer j.mu.Unlock()
	usable = len(j.session.cookies) > 0 && j.session.madeWith == using &&
		(j.session.generation != ended || time.Since(j.session.since) < youngSession)
	return j.session, usable
}

func (j *jiraSession) login(ctx context.Context, using entry.Entry, send Send) (map[string]string, error) {
	paused := j.entry.pause
	if paused.with == using && time.Now().Before(paused.until) {
		return nil, paused.err
	}
	cookies, wrongLogin, err := j.postLogin(ctx, using, send)
	if err == nil {
		j.entry.pause = pause{}
		return cookies, nil
	}
	length, until := failedLoginPause, "for a minute"
	if wrongLogin {
		length, until = wrongLoginPause, "until that entry changes, or for an hour"
	}
	err = fmt.Errorf("%w (not tried again %s)", err, until)
	j.entry.pause = pause{with: using, until: time.Now().Add(length), err: err}
	return nil, err
}

func (j *jiraSession) postLogin(ctx context.Context, using entry.Entry, send Send) (cookies map[string]string, wrongLogin bool, err error) {
	payload, err := json.Marshal(map[string]string{"username": using.Username, "password": using.Secret})
	if err != nil {
		return nil, false, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, j.address+jiraSessionPath, bytes.NewReader(payload))
	if err != nil {
		return nil, false, err
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json")
	// send is the transport itself, not a client: a redirect must never carry the password elsewhere
	response, err := send(request)
	if err != nil {
		return nil, false, fmt.Errorf("the login at %s failed: %w", request.URL.Host, err)
	}
	defer response.Body.Close()
	io.Copy(io.Discard, io.LimitReader(response.Body, 1<<16))
	switch response.StatusCode {
	case http.StatusUnauthorized:
		return nil, true, fmt.Errorf("%s rejected the login: check the entry for %s", request.URL.Host, j.address)
	case http.StatusForbidden:
		return nil, true, fmt.Errorf("%s refused the login (403), as Jira does once it asks for a CAPTCHA after failed logins: "+
			"check the entry for %s, and sign in once in a browser", request.URL.Host, j.address)
	}
	if response.StatusCode < 200 || response.StatusCode > 299 {
		return nil, false, fmt.Errorf("the login at %s failed (%d)", request.URL.Host, response.StatusCode)
	}
	cookies = map[string]string{}
	for _, cookie := range response.Cookies() {
		if cleared(cookie) {
			delete(cookies, cookie.Name)
		} else {
			cookies[cookie.Name] = cookie.Value
		}
	}
	if !hasSessionCookie(cookies) {
		return nil, false, fmt.Errorf("the login at %s%s returned no session cookie", request.URL.Host, request.URL.Path)
	}
	return cookies, false, nil
}

// Jira answers a request whose session has ended as it answers a visitor: with less data, and
// X-AUSERNAME: anonymous.
func sessionEnded(response *http.Response) bool {
	return response.StatusCode == http.StatusUnauthorized ||
		strings.EqualFold(strings.TrimSpace(response.Header.Get("X-AUSERNAME")), "anonymous")
}

func (j *jiraSession) send(r *http.Request, using entry.Entry, body []byte, replayable bool, send Send) (response *http.Response, generation int, secrets []string, err error) {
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
		return nil, 0, nil, errNoSession
	}
	generation = j.session.generation
	pairs := make([]string, 0, len(j.session.cookies))
	for name, value := range j.session.cookies {
		pairs = append(pairs, name+"="+value)
		if name != jiraXSRFCookie {
			secrets = append(secrets, value)
		}
	}
	j.mu.Unlock()
	sort.Strings(pairs)
	out.Header.Set("Cookie", strings.Join(pairs, "; "))
	response, err = send(out)
	return response, generation, secrets, err
}

func (j *jiraSession) afterAnswer(response *http.Response, sentWith int) {
	j.mu.Lock()
	defer j.mu.Unlock()
	// an answer to a request of an older session carries cookies of that one
	if j.session.generation != sentWith || len(j.session.cookies) == 0 {
		return
	}
	if sessionEnded(response) {
		// a write Jira took as a visitor's: the next request logs in before it is sent
		if response.StatusCode < 400 {
			j.session.cookies = nil
		}
		return
	}
	for _, cookie := range response.Cookies() {
		if cleared(cookie) {
			delete(j.session.cookies, cookie.Name)
		} else {
			j.session.cookies[cookie.Name] = cookie.Value
		}
	}
	if !hasSessionCookie(j.session.cookies) {
		j.session.cookies = nil
	}
}

func hasSessionCookie(cookies map[string]string) bool {
	for name := range cookies {
		if name != jiraXSRFCookie {
			return true
		}
	}
	return false
}

func cleared(cookie *http.Cookie) bool {
	return cookie.MaxAge < 0 || cookie.Value == "" || (cookie.MaxAge == 0 && !cookie.Expires.IsZero() && !cookie.Expires.After(time.Now()))
}
