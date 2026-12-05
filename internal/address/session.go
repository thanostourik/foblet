package address

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/thanostourik/foblet/internal/entry"
)

const (
	// no retry while the entry is the same: a few wrong logins make a service ask for a CAPTCHA,
	// or lock the account
	wrongLoginPause  = time.Hour
	failedLoginPause = time.Minute
	// a 401 this soon after a login is about something other than the session
	youngSession = 10 * time.Second
	replayLimit  = 16 << 20
)

type cookieLogin struct {
	address *Address

	loginMu sync.Mutex

	mu       sync.Mutex
	session  session
	rejected rejection
}

type credentials struct {
	login, gate entry.Entry
}

type session struct {
	cookies    map[string]string
	fromLogin  []string
	generation int
	madeWith   credentials
	since      time.Time
}

type rejection struct {
	credentials credentials
	at          time.Time
	err         error
	wrongLogin  bool
}

func (c *cookieLogin) roundTrip(r *http.Request) (*http.Response, error) {
	using, err := c.credentials(r.Context())
	if err != nil {
		return nil, err
	}
	var body []byte
	replayable := true
	if r.Body != nil {
		if body, err = io.ReadAll(io.LimitReader(r.Body, replayLimit+1)); err != nil {
			return nil, err
		}
		replayable = len(body) <= replayLimit
	}
	generation, err := c.ensureSession(r.Context(), using, 0)
	if err != nil {
		return nil, err
	}
	response, err := c.send(r, using, body, replayable)
	if err != nil {
		return nil, err
	}
	if c.sessionEnded(response) {
		renewed, err := c.ensureSession(r.Context(), using, generation)
		if err != nil {
			response.Body.Close()
			return nil, err
		}
		// a write that the service took without a session is done, and must not be done twice
		refused := response.StatusCode >= 400 && response.StatusCode < 500
		again := refused || r.Method == http.MethodGet || r.Method == http.MethodHead
		if renewed != generation && replayable && again {
			io.Copy(io.Discard, io.LimitReader(response.Body, 1<<20))
			response.Body.Close()
			generation = renewed
			if response, err = c.send(r, using, body, replayable); err != nil {
				return nil, err
			}
		}
	}
	secrets := []string{using.login.Secret, using.gate.Secret, basicValue(using.gate.Username, using.gate.Secret)}
	c.keepCookies(response, generation)
	hideSecrets(response, append(secrets, c.sessionCookieValues()...)...)
	return response, nil
}

func (c *cookieLogin) credentials(ctx context.Context) (credentials, error) {
	a := c.address
	var found credentials
	var err error
	if found.login, _, err = a.lookup(ctx, a.config.LoginKey()); err != nil {
		return found, err
	}
	if a.config.Gate != "" {
		found.gate, _, err = a.lookup(ctx, a.config.GateKey())
	}
	return found, err
}

func (c *cookieLogin) ensureSession(ctx context.Context, using credentials, ended int) (int, error) {
	c.loginMu.Lock()
	defer c.loginMu.Unlock()
	c.mu.Lock()
	current, loggedIn := c.session, len(c.session.cookies) > 0
	if c.rejected.credentials != using {
		c.rejected = rejection{}
	}
	c.mu.Unlock()
	if loggedIn && current.madeWith == using {
		// callers that saw the same session end share one new login
		if current.generation != ended || time.Since(current.since) < youngSession {
			return current.generation, nil
		}
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	// not on the caller's context: a caller that gives up must not undo a login that others
	// wait for, or keep a refused one from being remembered
	loginCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	cookies, err := c.login(loginCtx, using)
	if err != nil {
		return 0, err
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.session = session{cookies: map[string]string{}, generation: current.generation + 1, madeWith: using, since: time.Now()}
	for _, cookie := range cookies {
		c.session.cookies[cookie.Name] = cookie.Value
		// a cookie that pages may read is not a secret: a service prints such a one into its
		// pages, where blanking it would break them
		if cookie.HttpOnly {
			c.session.fromLogin = append(c.session.fromLogin, cookie.Name)
		}
	}
	return c.session.generation, nil
}

func (c *cookieLogin) login(ctx context.Context, using credentials) ([]*http.Cookie, error) {
	a := c.address
	c.mu.Lock()
	rejected := c.rejected
	c.mu.Unlock()
	if rejected.err != nil && rejected.credentials == using {
		if rejected.wrongLogin && time.Since(rejected.at) < wrongLoginPause {
			return nil, fmt.Errorf("%w (not tried again until that entry changes, or for an hour)", rejected.err)
		}
		if time.Since(rejected.at) < failedLoginPause {
			return nil, fmt.Errorf("%w (not tried again for a minute)", rejected.err)
		}
	}

	payload, err := json.Marshal(map[string]string{"username": using.login.Username, "password": using.login.Secret})
	if err != nil {
		return nil, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, a.upstream.JoinPath(a.config.SessionLogin).String(), bytes.NewReader(payload))
	if err != nil {
		return nil, err
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json")
	if a.config.Gate != "" {
		request.SetBasicAuth(using.gate.Username, using.gate.Secret)
	}
	// the transport itself, not a client: a redirect must never carry the password elsewhere
	response, err := a.send(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	io.Copy(io.Discard, io.LimitReader(response.Body, 1<<16))
	if response.StatusCode < 200 || response.StatusCode > 299 {
		err, wrongLogin := c.loginFailure(response.StatusCode)
		c.mu.Lock()
		c.rejected = rejection{credentials: using, at: time.Now(), err: err, wrongLogin: wrongLogin}
		c.mu.Unlock()
		return nil, err
	}
	cookies := response.Cookies()
	if len(cookies) == 0 {
		return nil, fmt.Errorf("the login at %s returned no cookie", a.config.SessionLogin)
	}
	c.mu.Lock()
	c.rejected = rejection{}
	c.mu.Unlock()
	return cookies, nil
}

func (c *cookieLogin) loginFailure(status int) (err error, wrongLogin bool) {
	a := c.address
	if status != http.StatusUnauthorized {
		return fmt.Errorf("the login at %s failed (%d)", a.upstream.Host, status), false
	}
	entries := "the entry for " + a.config.LoginKey()
	if a.config.Gate != "" {
		entries += " and the entry for " + a.config.GateKey()
	}
	return fmt.Errorf("%s rejected the login: check %s", a.upstream.Host, entries), true
}

// a service may answer a request whose session has ended without an error, as it would answer
// a visitor, with less data. The config says which header of the answer tells.
func (c *cookieLogin) sessionEnded(response *http.Response) bool {
	if response.StatusCode == http.StatusUnauthorized {
		return true
	}
	name, value := c.address.config.EndedHeader()
	return name != "" && strings.EqualFold(strings.TrimSpace(response.Header.Get(name)), value)
}

func (c *cookieLogin) send(r *http.Request, using credentials, body []byte, replayable bool) (*http.Response, error) {
	out := r.Clone(r.Context())
	switch {
	case r.Body == nil:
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
	if c.address.config.Gate != "" {
		out.SetBasicAuth(using.gate.Username, using.gate.Secret)
	}
	c.mu.Lock()
	pairs := make([]string, 0, len(c.session.cookies))
	for name, value := range c.session.cookies {
		pairs = append(pairs, name+"="+value)
	}
	c.mu.Unlock()
	sort.Strings(pairs)
	out.Header.Set("Cookie", strings.Join(pairs, "; "))
	return c.address.send(out)
}

func (c *cookieLogin) keepCookies(response *http.Response, sentWith int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	// an answer to a request of an older session, or of an ended one, carries cookies of that one
	if c.session.generation != sentWith || c.sessionEnded(response) {
		return
	}
	for _, cookie := range response.Cookies() {
		if cookie.MaxAge >= 0 && cookie.Value != "" {
			c.session.cookies[cookie.Name] = cookie.Value
		}
	}
}

func (c *cookieLogin) sessionCookieValues() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	values := make([]string, 0, len(c.session.fromLogin))
	for _, name := range c.session.fromLogin {
		values = append(values, c.session.cookies[name])
	}
	return values
}

func (c *cookieLogin) status() (state string, problem string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	switch {
	case c.rejected.err != nil:
		return "", c.rejected.err.Error()
	case len(c.session.cookies) > 0:
		return "logged in", ""
	}
	return "not logged in yet: it logs in on the first request", ""
}
