package api

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"maps"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/thanostourik/foblet/internal/activity"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/forward"
	"github.com/thanostourik/foblet/internal/module"
	"github.com/thanostourik/foblet/internal/peer"
)

const (
	loginHeader   = "Foblet-Login"
	addressHeader = "Foblet-Address"
	followWithin  = time.Minute
)

// logins are the kinds of service login a request can name. A module adds its own kind here.
var logins = map[string]forward.Kind{
	"basic":  forward.Basic,
	"bearer": forward.Bearer,
	"jira":   forward.Jira,
}

type Settings struct {
	User    string
	UID     int
	Modules []module.Module
}

type Server struct {
	lookup   entry.Lookup
	settings func() Settings
	send     forward.Send

	mu   sync.Mutex
	made map[madeKey]forward.Login

	redirects map[string]redirect
}

type redirect struct {
	from  string
	until time.Time
}

type madeKey struct {
	kind, address string
}

type route struct {
	target  *url.URL
	front   *module.Module
	login   forward.Login
	address string
}

type callerKey struct{}

func New(lookup entry.Lookup, settings func() Settings) *Server {
	return &Server{lookup: lookup, settings: settings, made: map[madeKey]forward.Login{},
		redirects: map[string]redirect{}, send: forward.Sender()}
}

func (s *Server) HTTPServer() *http.Server {
	return &http.Server{
		Handler:           s,
		ReadHeaderTimeout: 30 * time.Second,
		IdleTimeout:       30 * time.Second,
		ConnContext: func(ctx context.Context, conn net.Conn) context.Context {
			caller, err := peer.UnixCaller(conn)
			if err != nil {
				caller.UID = -1
			}
			return context.WithValue(ctx, callerKey{}, caller)
		},
	}
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	now := s.settings()
	caller, _ := r.Context().Value(callerKey{}).(peer.Caller)
	if caller.UID != now.UID {
		w.Header().Set("Connection", "close")
		fail(w, http.StatusForbidden, fmt.Errorf("only the user %q may use foblet's logins", now.User))
		return
	}
	to, status, err := s.route(r, now)
	if err != nil {
		fail(w, status, err)
		return
	}
	forward.Forward(w, r, to.target, func(out *http.Request) (*http.Response, error) {
		attributes := []any{"program", caller.Program, "pid", caller.PID}
		if to.login != nil {
			attributes = append(attributes, "login", activity.EntryKey(to.address))
		}
		if to.front != nil {
			attributes = append(attributes, "front", activity.EntryKey(to.front.Front.Login))
		}
		return activity.Exchange(out, s.send, func(send forward.Send) (*http.Response, error) {
			return s.exchange(out, to, send)
		}, attributes...)
	})
}

func fail(w http.ResponseWriter, status int, err error) {
	http.Error(w, "foblet: "+err.Error(), status)
}

func (s *Server) route(r *http.Request, now Settings) (route, int, error) {
	// a service that answers TRACE sends the request back, with the login foblet added
	if r.Method == http.MethodTrace || r.Method == http.MethodConnect {
		return route{}, http.StatusMethodNotAllowed, fmt.Errorf("%s is not forwarded", r.Method)
	}
	if len(r.Header.Values("Upgrade")) > 0 {
		return route{}, http.StatusBadRequest, errors.New("a protocol upgrade is not forwarded")
	}
	if r.URL.Host != "" || r.URL.Opaque != "" {
		return route{}, http.StatusBadRequest, errors.New("send the path in the request line and the service's host in the Host header")
	}
	if !module.ValidHost(r.Host) {
		return route{}, http.StatusBadRequest, fmt.Errorf("the Host header must name the service, such as jira.example.com, got %q", r.Host)
	}
	// for an address under a path, ".." would lead out of it, to another service on that host
	if slices.Contains(forward.PathSegments(r.URL.Path), "..") {
		return route{}, http.StatusBadRequest, errors.New(`a path with ".." is not forwarded`)
	}
	to := route{target: &url.URL{Scheme: "https", Host: r.Host, Path: r.URL.Path, RawPath: r.URL.RawPath, RawQuery: r.URL.RawQuery}}
	if front, ok := module.FrontFor(now.Modules, r.Host); ok {
		to.front = &front
	}

	name, address := r.Header.Get(loginHeader), r.Header.Get(addressHeader)
	switch {
	case name == "" && address == "":
		if to.front == nil && !s.redirectedTo(r, now) {
			return route{}, http.StatusBadRequest, fmt.Errorf("no login to add for %s: name one with the %s and %s headers", r.Host, loginHeader, addressHeader)
		}
		return to, 0, nil
	case name == "" || address == "":
		return route{}, http.StatusBadRequest, fmt.Errorf("the %s and %s headers go together", loginHeader, addressHeader)
	}
	kind, ok := logins[name]
	if !ok {
		return route{}, http.StatusBadRequest, fmt.Errorf("there is no login %q, only %s", name, strings.Join(slices.Sorted(maps.Keys(logins)), ", "))
	}
	base, err := url.Parse(address)
	if err != nil || !forward.ValidAddress(base) {
		return route{}, http.StatusBadRequest, fmt.Errorf("%s must look like https://host or https://host/path, got %q", addressHeader, address)
	}
	// a login goes only to the address of its own entry
	if !forward.Covers(base, r.Host, r.URL.EscapedPath()) {
		return route{}, http.StatusForbidden, fmt.Errorf("the login for %s is not sent to https://%s%s", address, r.Host, r.URL.EscapedPath())
	}
	if to.front != nil && kind.UsesAuthorization(base) {
		return route{}, http.StatusBadRequest, fmt.Errorf("the module %q puts a front login on %s, which takes the Authorization header, so the login %q cannot be used there",
			to.front.Name, r.Host, name)
	}
	// only addresses with an entry get a login kept for them, so callers cannot grow that list
	if _, _, err := s.lookup(r.Context(), address); err != nil {
		return route{}, http.StatusBadGateway, err
	}
	to.login = s.loginFor(name, kind, base)
	to.address = address
	return to, 0, nil
}

func (s *Server) loginFor(name string, kind forward.Kind, base *url.URL) forward.Login {
	s.mu.Lock()
	defer s.mu.Unlock()
	// the path as written: a service under a path may tell upper and lower case apart, and an
	// entry is looked up by the address as it was written, escapes included. RawPath holds the
	// path as written whenever that differs from Go's own escaping of it
	address := "https://" + strings.ToLower(base.Host) + strings.TrimRight(cmp.Or(base.RawPath, base.EscapedPath()), "/")
	key := madeKey{kind: name, address: address}
	if s.made[key] == nil {
		s.made[key] = kind.New(address, s.lookup)
	}
	return s.made[key]
}

func (s *Server) exchange(out *http.Request, to route, send forward.Send) (*http.Response, error) {
	if to.front == nil {
		return forward.Exchange(out, to.login, send)
	}
	front, _, err := s.lookup(out.Context(), to.front.Front.Login)
	if err != nil {
		return nil, fmt.Errorf("the front login of the module %q: %w", to.front.Name, err)
	}
	// HTTP/1.1 sends a header without the spaces around it, and an answer must be searched for what was sent
	if to.front.Front.Type == module.Bearer {
		front.Secret = strings.TrimSpace(front.Secret)
	}
	frontSecrets := []string{front.Secret, forward.BasicValue(front.Username, front.Secret)}
	sendWithFront := func(r *http.Request) (*http.Response, error) {
		withFront := r.Clone(r.Context())
		if to.front.Front.Type == module.Bearer {
			withFront.Header.Set("Authorization", "Bearer "+front.Secret)
		} else {
			withFront.SetBasicAuth(front.Username, front.Secret)
		}
		response, err := send(withFront)
		// a login may keep this error after the front login's entry has changed
		if err != nil {
			return nil, forward.HideInError(err, frontSecrets...)
		}
		return response, nil
	}
	response, err := forward.Exchange(out, to.login, sendWithFront, frontSecrets...)
	if err == nil && to.front.Front.Type == module.Bearer && response.StatusCode/100 == 3 {
		s.keepRedirect(to.target, response.Header.Get("Location"))
	}
	return response, err
}

func (s *Server) keepRedirect(from *url.URL, location string) {
	to, err := from.Parse(location)
	if err != nil || to.Scheme != "https" {
		return
	}
	now := time.Now()
	s.mu.Lock()
	defer s.mu.Unlock()
	maps.DeleteFunc(s.redirects, func(_ string, old redirect) bool { return now.After(old.until) })
	s.redirects[module.HostKey(to.Host)] = redirect{from: from.Host, until: now.Add(followWithin)}
}

// redirectedTo lets a program such as gh, which sends every request to the socket, follow a
// redirect with no login. Any other host stays refused: the socket is not an open proxy.
func (s *Server) redirectedTo(r *http.Request, now Settings) bool {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return false
	}
	s.mu.Lock()
	last := s.redirects[module.HostKey(r.Host)]
	s.mu.Unlock()
	front, ok := module.FrontFor(now.Modules, last.from)
	return ok && front.Front.Type == module.Bearer && time.Now().Before(last.until)
}
