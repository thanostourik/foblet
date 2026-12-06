package api

import (
	"context"
	"errors"
	"fmt"
	"io"
	"maps"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/forward"
	"github.com/thanostourik/foblet/internal/module"
	"github.com/thanostourik/foblet/internal/peer"
)

const (
	loginHeader   = "Foblet-Login"
	addressHeader = "Foblet-Address"
)

// logins are the kinds of service login a request can name. A module adds its own kind here.
var logins = map[string]forward.Kind{
	"basic":  forward.Basic,
	"bearer": forward.Bearer,
	"jira":   forward.Jira,
}

var hopByHop = []string{"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade"}

type Settings struct {
	User    string
	UID     int
	Modules []module.Module
}

type Server struct {
	lookup    entry.Lookup
	settings  func() Settings
	transport http.RoundTripper

	mu   sync.Mutex
	made map[madeKey]forward.Login
}

type madeKey struct {
	kind, address string
}

type route struct {
	target *url.URL
	front  *module.Module
	login  forward.Login
}

type uidKey struct{}

func New(lookup entry.Lookup, settings func() Settings) *Server {
	return &Server{lookup: lookup, settings: settings, made: map[madeKey]forward.Login{},
		transport: http.DefaultTransport.(*http.Transport).Clone()}
}

func (s *Server) HTTPServer() *http.Server {
	return &http.Server{
		Handler:           s,
		ReadHeaderTimeout: 30 * time.Second,
		IdleTimeout:       30 * time.Second,
		ConnContext: func(ctx context.Context, conn net.Conn) context.Context {
			uid, err := peer.UnixUID(conn)
			if err != nil {
				uid = -1
			}
			return context.WithValue(ctx, uidKey{}, uid)
		},
	}
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	now := s.settings()
	if uid, _ := r.Context().Value(uidKey{}).(int); uid != now.UID {
		w.Header().Set("Connection", "close")
		fail(w, http.StatusForbidden, fmt.Errorf("only the user %q may use foblet's logins", now.User))
		return
	}
	to, status, err := s.route(r, now)
	if err != nil {
		fail(w, status, err)
		return
	}
	response, err := s.send(r, to)
	if err != nil {
		fail(w, http.StatusBadGateway, err)
		return
	}
	defer response.Body.Close()
	relay(w, response)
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
		if to.front == nil {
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
	if err != nil || base.Scheme != "https" || !module.ValidHost(base.Host) || base.User != nil || base.RawQuery != "" || base.ForceQuery || base.Fragment != "" {
		return route{}, http.StatusBadRequest, fmt.Errorf("%s must look like https://host or https://host/path, got %q", addressHeader, address)
	}
	// a login goes only to the address of its own entry
	if !forward.Covers(base, r.Host, r.URL.EscapedPath()) {
		return route{}, http.StatusForbidden, fmt.Errorf("the login for %s is not sent to https://%s%s", address, r.Host, r.URL.EscapedPath())
	}
	if to.front != nil && kind.UsesAuthorization(address) {
		return route{}, http.StatusBadRequest, fmt.Errorf("the module %q puts a front login on %s, which takes the Authorization header, so the login %q cannot be used there",
			to.front.Name, r.Host, name)
	}
	// only addresses with an entry get a login kept for them, so callers cannot grow that list
	if _, _, err := s.lookup(r.Context(), address); err != nil {
		return route{}, http.StatusBadGateway, err
	}
	to.login = s.loginFor(name, kind, address)
	return to, 0, nil
}

func (s *Server) loginFor(name string, kind forward.Kind, written string) forward.Login {
	s.mu.Lock()
	defer s.mu.Unlock()
	// the path as written: a service under a path may tell upper and lower case apart, and an
	// entry is looked up by the address as it was written, escapes included
	_, afterScheme, _ := strings.Cut(written, "://")
	host, path, _ := strings.Cut(afterScheme, "/")
	address := "https://" + strings.ToLower(host) + strings.TrimRight("/"+path, "/")
	key := madeKey{kind: name, address: address}
	if s.made[key] == nil {
		s.made[key] = kind.New(address, s.lookup)
	}
	return s.made[key]
}

func (s *Server) send(r *http.Request, to route) (*http.Response, error) {
	out := (&http.Request{Method: r.Method, URL: to.target, Header: outgoingHeader(r.Header),
		Body: r.Body, ContentLength: r.ContentLength}).WithContext(r.Context())
	var secrets []string
	send := s.roundTrip
	if to.front != nil {
		front, _, err := s.lookup(r.Context(), to.front.Front.Login)
		if err != nil {
			return nil, fmt.Errorf("the front login of the module %q: %w", to.front.Name, err)
		}
		frontSecrets := []string{front.Secret, forward.BasicValue(front.Username, front.Secret)}
		secrets = append(secrets, frontSecrets...)
		send = func(r *http.Request) (*http.Response, error) {
			withFront := r.Clone(r.Context())
			withFront.SetBasicAuth(front.Username, front.Secret)
			response, err := s.roundTrip(withFront)
			// a login may keep this error after the front login's entry has changed
			if err != nil {
				return nil, forward.HideInError(err, frontSecrets...)
			}
			return response, nil
		}
	}
	var response *http.Response
	var err error
	if to.login == nil {
		response, err = send(out)
	} else {
		var own []string
		response, own, err = to.login.RoundTrip(out, send)
		secrets = append(secrets, own...)
	}
	if err != nil {
		return nil, forward.HideInError(err, secrets...)
	}
	// a switched protocol would hand the caller the connection itself, where nothing blanks the login
	if response.StatusCode == http.StatusSwitchingProtocols {
		response.Body.Close()
		return nil, errors.New("the service switched protocols, which is not forwarded")
	}
	forward.HideSecrets(response, secrets...)
	return response, nil
}

func (s *Server) roundTrip(r *http.Request) (*http.Response, error) {
	response, err := s.transport.RoundTrip(r)
	if err != nil {
		return nil, fmt.Errorf("could not reach %s: %w", r.URL.Host, err)
	}
	return response, nil
}

func outgoingHeader(in http.Header) http.Header {
	out := in.Clone()
	dropHopByHop(out)
	for name := range out {
		if strings.HasPrefix(name, "Foblet-") {
			delete(out, name)
		}
	}
	out.Del("Authorization")
	out.Del("Cookie")
	// plain answers, so that the login can be blanked out of them
	out.Set("Accept-Encoding", "identity")
	return out
}

func dropHopByHop(header http.Header) {
	for _, field := range header.Values("Connection") {
		for _, name := range strings.Split(field, ",") {
			header.Del(strings.TrimSpace(name))
		}
	}
	for _, name := range hopByHop {
		header.Del(name)
	}
}

// relay passes the answer on as it arrives. Its trailers are not passed on: they come after the
// body, where nothing blanks the login out of them.
func relay(w http.ResponseWriter, response *http.Response) {
	header := w.Header()
	for name, values := range response.Header {
		header[name] = values
	}
	dropHopByHop(header)
	// a session cookie can stand in for the login, so the caller does not get one
	header.Del("Set-Cookie")
	// without a Content-Type the server would guess one, and the answer would no longer be as sent
	if _, typed := header["Content-Type"]; !typed {
		header["Content-Type"] = nil
	}
	w.WriteHeader(response.StatusCode)
	flusher := http.NewResponseController(w)
	buffer := make([]byte, 32<<10)
	for {
		n, err := response.Body.Read(buffer)
		if n > 0 {
			if _, err := w.Write(buffer[:n]); err != nil {
				return
			}
			flusher.Flush()
		}
		if errors.Is(err, io.EOF) {
			return
		}
		if err != nil {
			// the status is already sent: an answer cut short must not look complete to the caller
			panic(http.ErrAbortHandler)
		}
	}
}
