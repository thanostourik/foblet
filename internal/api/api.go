package api

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"slices"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/module"
	"github.com/thanostourik/foblet/internal/peer"
)

const (
	LoginHeader   = "Foblet-Login"
	AddressHeader = "Foblet-Address"
)

type Settings struct {
	User    string
	UID     int
	Modules []module.Module
}

type Server struct {
	logins    map[string]NewLogin
	lookup    entry.Lookup
	transport http.RoundTripper
	settings  atomic.Pointer[settings]

	mu   sync.Mutex
	made map[madeKey]Login
}

type settings struct {
	Settings
	fronts map[string]module.Module
}

type madeKey struct {
	login, address string
}

type forward struct {
	target    *url.URL
	loginName string
	login     Login
	front     *module.Module
}

type uidKey struct{}
type forwardKey struct{}

var errFrontConflict = errors.New("the front login takes the Authorization header")

func New(logins map[string]NewLogin, lookup entry.Lookup) *Server {
	return &Server{logins: logins, lookup: lookup, made: map[madeKey]Login{},
		transport: http.DefaultTransport.(*http.Transport).Clone()}
}

func (s *Server) Set(now Settings) {
	fronts := map[string]module.Module{}
	for _, found := range now.Modules {
		for _, host := range found.Front.Hosts {
			fronts[host] = found
		}
	}
	s.settings.Store(&settings{Settings: now, fronts: fronts})
}

func (s *Server) HTTPServer() *http.Server {
	proxy := &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.Out.URL = r.In.Context().Value(forwardKey{}).(forward).target
			r.Out.Host = ""
			for _, name := range []string{"Authorization", "Cookie", LoginHeader, AddressHeader} {
				r.Out.Header.Del(name)
			}
			// plain answers, so that the login can be blanked out of them
			r.Out.Header.Set("Accept-Encoding", "identity")
		},
		Transport:     roundTripper(s.addLogins),
		FlushInterval: -1,
		ModifyResponse: func(response *http.Response) error {
			// a session cookie can stand in for the login, so the caller does not get one
			response.Header.Del("Set-Cookie")
			response.Trailer = nil
			response.Body = withoutTrailers{response.Body, response}
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			status := http.StatusBadGateway
			if errors.Is(err, errFrontConflict) {
				status = http.StatusBadRequest
			}
			http.Error(w, "foblet: "+err.Error(), status)
		},
	}
	return &http.Server{
		ReadHeaderTimeout: 30 * time.Second,
		IdleTimeout:       30 * time.Second,
		ConnContext: func(ctx context.Context, conn net.Conn) context.Context {
			uid, err := peer.UnixUID(conn)
			if err != nil {
				uid = -1
			}
			return context.WithValue(ctx, uidKey{}, uid)
		},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			to, status, err := s.route(r)
			if err != nil {
				w.Header().Set("Connection", "close")
				http.Error(w, "foblet: "+err.Error(), status)
				return
			}
			proxy.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), forwardKey{}, to)))
		}),
	}
}

func (s *Server) route(r *http.Request) (forward, int, error) {
	now := s.settings.Load()
	if uid, _ := r.Context().Value(uidKey{}).(int); uid != now.UID {
		return forward{}, http.StatusForbidden, fmt.Errorf("only the user %q may use foblet's logins", now.User)
	}
	// a service that answers TRACE sends the request back, with the login foblet added
	if r.Method == http.MethodTrace || r.Method == http.MethodConnect {
		return forward{}, http.StatusMethodNotAllowed, fmt.Errorf("%s is not forwarded", r.Method)
	}
	// an upgraded connection is passed on as it is, and the login would no longer be blanked out of it
	if len(r.Header.Values("Upgrade")) > 0 {
		return forward{}, http.StatusBadRequest, errors.New("a protocol upgrade is not forwarded")
	}
	if r.URL.Host != "" || r.URL.Opaque != "" {
		return forward{}, http.StatusBadRequest, errors.New("send the path in the request line and the service's host in the Host header")
	}
	target := &url.URL{Scheme: "https", Host: r.Host, Path: r.URL.Path, RawPath: r.URL.RawPath, RawQuery: r.URL.RawQuery}
	if parsed, err := url.Parse(target.String()); err != nil || !module.ValidHost(r.Host) || parsed.Host != r.Host {
		return forward{}, http.StatusBadRequest, fmt.Errorf("the Host header must name the service, such as jira.example.com, got %q", r.Host)
	}
	// for an address under a path, ".." would lead out of it, to another service on that host
	if slices.Contains(PathSegments(r.URL.Path), "..") {
		return forward{}, http.StatusBadRequest, errors.New(`a path with ".." is not forwarded`)
	}
	to := forward{target: target}
	if front, ok := now.fronts[module.HostKey(r.Host)]; ok {
		to.front = &front
	}

	name, address := r.Header.Get(LoginHeader), r.Header.Get(AddressHeader)
	switch {
	case name == "" && address == "":
		if to.front == nil {
			return forward{}, http.StatusBadRequest, fmt.Errorf("no login to add for %s: name one with the %s and %s headers", r.Host, LoginHeader, AddressHeader)
		}
		return to, 0, nil
	case name == "" || address == "":
		return forward{}, http.StatusBadRequest, fmt.Errorf("the %s and %s headers go together", LoginHeader, AddressHeader)
	}
	newLogin, ok := s.logins[name]
	if !ok {
		return forward{}, http.StatusBadRequest, fmt.Errorf("there is no login %q, only %s", name, strings.Join(s.loginNames(), ", "))
	}
	base, err := url.Parse(address)
	if err != nil || base.Scheme != "https" || !module.ValidHost(base.Host) || base.User != nil || base.RawQuery != "" || base.Fragment != "" {
		return forward{}, http.StatusBadRequest, fmt.Errorf("%s must look like https://host or https://host/path, got %q", AddressHeader, address)
	}
	// a login goes only to the address of its own entry
	basePath := strings.TrimRight(base.EscapedPath(), "/")
	path := r.URL.EscapedPath()
	if module.HostKey(base.Host) != module.HostKey(r.Host) || (path != basePath && !strings.HasPrefix(path, basePath+"/")) {
		return forward{}, http.StatusForbidden, fmt.Errorf("the login for %s is not sent to https://%s%s", address, r.Host, path)
	}
	// only addresses with an entry get a login kept for them, so callers cannot grow that list
	if _, _, err := s.lookup(r.Context(), address); err != nil {
		return forward{}, http.StatusBadGateway, err
	}
	to.loginName, to.login = name, s.loginFor(name, newLogin, entry.Normalize(address))
	return to, 0, nil
}

func (s *Server) loginNames() []string {
	names := make([]string, 0, len(s.logins))
	for name := range s.logins {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

func (s *Server) loginFor(name string, newLogin NewLogin, address string) Login {
	s.mu.Lock()
	defer s.mu.Unlock()
	key := madeKey{login: name, address: address}
	if s.made[key] == nil {
		s.made[key] = newLogin(address, s.lookup)
	}
	return s.made[key]
}

func (s *Server) addLogins(r *http.Request) (*http.Response, error) {
	to := r.Context().Value(forwardKey{}).(forward)
	// The proxy puts a hook into the context that passes 1xx answers, such as 103 Early Hints, to
	// the caller before anything can blank the login out of them. The request keeps only the
	// context's end.
	r = r.WithContext(withoutValues{r.Context()})
	var secrets []string
	send := s.send
	if to.front != nil {
		front, _, err := s.lookup(r.Context(), to.front.Front.Login)
		if err != nil {
			return nil, fmt.Errorf("the front login of the module %q: %w", to.front.Name, err)
		}
		secrets = append(secrets, front.Secret, BasicValue(front.Username, front.Secret))
		send = func(out *http.Request) (*http.Response, error) {
			if out.Header.Get("Authorization") != "" {
				return nil, fmt.Errorf("%w of %s, set by the module %q, so the login %q cannot be used there",
					errFrontConflict, out.URL.Host, to.front.Name, to.loginName)
			}
			withFront := out.Clone(out.Context())
			withFront.SetBasicAuth(front.Username, front.Secret)
			return s.send(withFront)
		}
	}
	var response *http.Response
	var err error
	if to.login == nil {
		response, err = send(r)
	} else {
		var own []string
		response, own, err = to.login.RoundTrip(r, send)
		secrets = append(secrets, own...)
	}
	if err != nil {
		return nil, HideInError(err, secrets...)
	}
	// the proxy would pass the switched connection on as it is, or quote the service's Upgrade header
	if response.StatusCode == http.StatusSwitchingProtocols {
		response.Body.Close()
		return nil, errors.New("the service switched protocols, which is not forwarded")
	}
	HideSecrets(response, secrets...)
	return response, nil
}

type withoutValues struct {
	context.Context
}

func (withoutValues) Value(any) any { return nil }

func (s *Server) send(r *http.Request) (*http.Response, error) {
	response, err := s.transport.RoundTrip(r)
	if err != nil {
		return nil, fmt.Errorf("could not reach %s: %w", r.URL.Host, err)
	}
	return response, nil
}

// Trailers arrive after the body, where nothing blanks the login out of them. The transport
// fills them in while the body is read, so they are dropped when it is closed.
type withoutTrailers struct {
	io.ReadCloser
	response *http.Response
}

func (w withoutTrailers) Close() error {
	err := w.ReadCloser.Close()
	w.response.Trailer = nil
	return err
}

type roundTripper func(*http.Request) (*http.Response, error)

func (f roundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
