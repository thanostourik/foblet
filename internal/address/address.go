package address

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/thanostourik/foblet/internal/api"
	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/peer"
)

type Status struct {
	Name       string
	Local      string
	Upstream   string
	Login      string
	Git        bool
	Error      string
	Entry      string
	EntryFrom  string
	EntryError string
}

type Address struct {
	name       string
	config     config.Address
	upstream   *url.URL
	lookup     entry.Lookup
	allowedUID int
	user       string

	transport http.RoundTripper
	login     api.Login
	server    *http.Server
	listenMu  sync.Mutex
	listening map[string]bool
	listenErr error
}

type uidKey struct{}
type localKey struct{}

func New(name string, cfg config.Address, user string, allowedUID int, lookup entry.Lookup) *Address {
	upstream, _ := url.Parse(cfg.Upstream)
	a := &Address{name: name, config: cfg, upstream: upstream, lookup: lookup, allowedUID: allowedUID, user: user, listening: map[string]bool{},
		transport: http.DefaultTransport.(*http.Transport).Clone()}
	newLogin := api.Basic
	if cfg.Login == "bearer" {
		newLogin = api.Bearer
	}
	a.login = newLogin(cfg.LoginKey(), lookup)
	proxy := &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(a.upstream)
			r.Out.Header.Del("Authorization")
			r.Out.Header.Del("Cookie")
			// plain answers, so that the login can be blanked out of them
			r.Out.Header.Set("Accept-Encoding", "identity")
		},
		Transport:      roundTripper(a.addLogin),
		FlushInterval:  -1,
		ModifyResponse: a.hideUpstream,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			http.Error(w, "foblet: "+err.Error(), http.StatusBadGateway)
		},
	}
	a.server = &http.Server{
		ReadHeaderTimeout: 30 * time.Second,
		ConnContext: func(ctx context.Context, conn net.Conn) context.Context {
			uid, err := peer.LoopbackUID(conn)
			if err != nil {
				uid = -1
			}
			return context.WithValue(ctx, uidKey{}, uid)
		},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if uid, _ := r.Context().Value(uidKey{}).(int); uid != a.allowedUID {
				http.Error(w, fmt.Sprintf("foblet: only the user %q may use this address", a.user), http.StatusForbidden)
				return
			}
			// a service that answers TRACE sends the request back, with the login foblet added
			if r.Method == http.MethodTrace || r.Method == http.MethodConnect {
				http.Error(w, "foblet: a local address does not forward "+r.Method, http.StatusMethodNotAllowed)
				return
			}
			// The user's browser runs as the user too. A page in it must not get to use the login:
			// browsers mark their requests with these headers, and a page that points its own
			// host name at this machine arrives with that name.
			if r.Header.Get("Origin") != "" || r.Header.Get("Sec-Fetch-Site") != "" {
				http.Error(w, "foblet: a local address is for programs, not for pages in a browser", http.StatusForbidden)
				return
			}
			switch {
			case r.URL.Host != "" || r.URL.Opaque != "":
				http.Error(w, "foblet: a local address is not a proxy: send the path only", http.StatusBadRequest)
				return
			case !isLocalName(r.Host):
				http.Error(w, "foblet: a local address is for programs, not for pages in a browser", http.StatusForbidden)
				return
			}
			// for an upstream under a path, ".." would lead out of it, to another service on that host
			if slices.Contains(api.PathSegments(r.URL.Path), "..") {
				http.Error(w, "foblet: a path with \"..\" is not forwarded", http.StatusBadRequest)
				return
			}
			proxy.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), localKey{}, "http://"+r.Host)))
		}),
	}
	return a
}

func isLocalName(hostPort string) bool {
	host := hostPort
	if name, _, err := net.SplitHostPort(hostPort); err == nil {
		host = name
	}
	if strings.EqualFold(host, "localhost") {
		return true
	}
	// loopback only: a browser also reaches a local port as 0.0.0.0, and does not mark that request
	ip, err := netip.ParseAddr(strings.Trim(host, "[]"))
	return err == nil && ip.IsLoopback()
}

type roundTripper func(*http.Request) (*http.Response, error)

func (f roundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func (a *Address) Start() {
	a.listenMu.Lock()
	defer a.listenMu.Unlock()
	a.listenErr = nil
	for _, host := range []string{"127.0.0.1", "[::1]"} {
		if a.listening[host] {
			continue
		}
		listener, err := net.Listen("tcp", host+":"+strconv.Itoa(a.config.Port))
		if err != nil {
			ipv6IsOff := errors.Is(err, syscall.EADDRNOTAVAIL) || errors.Is(err, syscall.EAFNOSUPPORT)
			if host != "[::1]" || !ipv6IsOff {
				a.listenErr = errors.Join(a.listenErr, err)
			}
			continue
		}
		a.listening[host] = true
		go a.server.Serve(listener)
	}
}

func (a *Address) Stop() {
	a.server.Close()
}

func (a *Address) addLogin(r *http.Request) (*http.Response, error) {
	response, secrets, err := a.login.RoundTrip(r, a.send)
	if err != nil {
		return nil, api.HideInError(err, secrets...)
	}
	api.HideSecrets(response, secrets...)
	return response, nil
}

func (a *Address) send(r *http.Request) (*http.Response, error) {
	response, err := a.transport.RoundTrip(r)
	if err != nil {
		return nil, fmt.Errorf("could not reach %s: %w", a.upstream.Host, err)
	}
	return response, nil
}

func (a *Address) hideUpstream(response *http.Response) error {
	// a session cookie can stand in for the login, so the caller does not get one
	response.Header.Del("Set-Cookie")
	// the caller talks http to this address, and must not be told to go to the service instead
	response.Header.Del("Strict-Transport-Security")
	local, _ := response.Request.Context().Value(localKey{}).(string)
	if location := response.Header.Get("Location"); location != "" {
		response.Header.Set("Location", a.localLocation(location, local))
	}
	return nil
}

func (a *Address) localLocation(location, local string) string {
	target, err := url.Parse(location)
	if err != nil {
		return location
	}
	switch {
	case target.Scheme == "" && target.Host == "" && strings.HasPrefix(target.Path, "/"):
		local = ""
	case target.Scheme == a.upstream.Scheme && strings.EqualFold(target.Hostname(), a.upstream.Hostname()) && port(target) == port(a.upstream):
	default:
		return location
	}
	// the escaped path, so that an encoded slash in it stays encoded
	path := target.EscapedPath()
	if base := a.basePath(); base != "" {
		if path != base && !strings.HasPrefix(path, base+"/") {
			return location
		}
		path = "/" + strings.TrimLeft(strings.TrimPrefix(path, base), "/")
	}
	local += path
	if target.RawQuery != "" {
		local += "?" + target.RawQuery
	}
	if target.Fragment != "" {
		local += "#" + target.EscapedFragment()
	}
	return local
}

func port(address *url.URL) string {
	switch {
	case address.Port() != "":
		return address.Port()
	case address.Scheme == "https":
		return "443"
	}
	return "80"
}

func (a *Address) Same(cfg config.Address, user string, allowedUID int) bool {
	return a.config == cfg && a.user == user && a.allowedUID == allowedUID
}

func (a *Address) Status(ctx context.Context) Status {
	status := Status{Name: a.name, Local: a.config.Local(), Upstream: a.config.Upstream, Login: a.config.Login,
		Git: a.config.Git, Entry: a.config.LoginKey()}
	a.listenMu.Lock()
	if a.listenErr != nil {
		status.Error = a.listenErr.Error()
	}
	a.listenMu.Unlock()
	_, from, err := a.lookup(ctx, a.config.LoginKey())
	status.EntryFrom = from
	if err != nil {
		status.EntryError = err.Error()
	}
	return status
}

func (a *Address) basePath() string {
	return strings.TrimRight(a.upstream.EscapedPath(), "/")
}
