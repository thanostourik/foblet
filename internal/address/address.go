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

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/peer"
)

type Status struct {
	Name         string
	Local        string
	Upstream     string
	Login        string
	Gate         string
	Git          bool
	Error        string
	Entries      []EntryStatus
	Session      string
	SessionError string
}

type EntryStatus struct {
	Role  string
	Key   string
	From  string
	Error string
}

type Address struct {
	name       string
	config     config.Address
	upstream   *url.URL
	lookup     entry.Lookup
	allowedUID int
	user       string

	transport http.RoundTripper
	session   *cookieLogin
	server    *http.Server
	listenMu  sync.Mutex
	listening map[string]bool
	listenErr error
}

type uidKey struct{}
type localKey struct{}

// reach is where a caller reaches the upstream: the local address itself, or, for a caller that
// uses it as a proxy, the upstream's own address with "http".
type reach struct {
	origin string
	base   string
}

func New(name string, cfg config.Address, user string, allowedUID int, lookup entry.Lookup) *Address {
	upstream, _ := url.Parse(cfg.Upstream)
	a := &Address{name: name, config: cfg, upstream: upstream, lookup: lookup, allowedUID: allowedUID, user: user, listening: map[string]bool{},
		transport: http.DefaultTransport.(*http.Transport).Clone()}
	if cfg.Login == "session" {
		a.session = &cookieLogin{address: a}
	}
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
			status := http.StatusBadGateway
			if errors.Is(err, errOwnLogin) {
				status = http.StatusForbidden
			}
			http.Error(w, "foblet: "+err.Error(), status)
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
			caller := reach{origin: "http://" + r.Host}
			switch {
			case r.URL.Opaque != "":
				http.Error(w, "foblet: a request for "+r.URL.Opaque+" is not forwarded", http.StatusBadRequest)
				return
			case r.URL.Host != "":
				// A program that has this address as its proxy names the upstream in the request
				// line. A browser sends that form only when this address is set as its proxy.
				path, ok := a.pathBelowUpstream(r.URL)
				if !ok {
					http.Error(w, "foblet: as a proxy, this address forwards only http://"+a.upstream.Host+a.basePath(), http.StatusForbidden)
					return
				}
				caller.base = a.basePath()
				r = r.Clone(r.Context())
				r.URL = path
			case !isLocalName(r.Host):
				http.Error(w, "foblet: a local address is for programs, not for pages in a browser", http.StatusForbidden)
				return
			}
			segments := pathSegments(r.URL.Path)
			// for an upstream under a path, ".." would lead out of it, to another service on that host
			if slices.Contains(segments, "..") {
				http.Error(w, "foblet: a path with \"..\" is not forwarded", http.StatusBadRequest)
				return
			}
			// a program's own login attempt would count as a failed login of the real account,
			// and its logout would end the session for every other program
			if a.session != nil && a.isOwnLogin(r, segments) {
				http.Error(w, "foblet: "+errOwnLogin.Error(), http.StatusForbidden)
				return
			}
			r = r.WithContext(context.WithValue(r.Context(), localKey{}, caller))
			if err := a.upstreamLinks(r, caller); err != nil {
				http.Error(w, "foblet: could not read the request: "+err.Error(), http.StatusBadRequest)
				return
			}
			proxy.ServeHTTP(w, r)
		}),
	}
	return a
}

// pathSegments reads a path the way the most forgiving servers do: Tomcat
// drops what follows a ";" in a segment and ignores empty segments, and some take "\" as "/".
func pathSegments(path string) []string {
	var segments []string
	for _, segment := range strings.Split(strings.ReplaceAll(path, "\\", "/"), "/") {
		segment, _, _ = strings.Cut(segment, ";")
		if segment != "" && segment != "." {
			segments = append(segments, segment)
		}
	}
	return segments
}

var errOwnLogin = errors.New("this address keeps its own session, and does not forward a login or logout")

// isOwnLogin knows the one way into and out of a session that the config names. A program
// that looks for others can find them: foblet stops reading a login, not misuse of one.
func (a *Address) isOwnLogin(r *http.Request, segments []string) bool {
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		return false
	}
	return slices.EqualFunc(segments, pathSegments(a.config.SessionLogin), strings.EqualFold)
}

func (a *Address) basePath() string {
	return strings.TrimRight(a.upstream.EscapedPath(), "/")
}

func (a *Address) pathBelowUpstream(target *url.URL) (*url.URL, bool) {
	if target.Scheme != "http" || !strings.EqualFold(target.Host, a.upstream.Host) {
		return nil, false
	}
	path := target.EscapedPath()
	if base := a.basePath(); base != "" {
		if path != base && !strings.HasPrefix(path, base+"/") {
			return nil, false
		}
		path = path[len(base):]
	}
	below, err := url.Parse("/" + strings.TrimLeft(path, "/"))
	if err != nil {
		return nil, false
	}
	below.RawQuery = target.RawQuery
	return below, true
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
	if a.session != nil {
		return a.session.roundTrip(r)
	}
	found, _, err := a.lookup(r.Context(), a.config.LoginKey())
	if err != nil {
		return nil, err
	}
	if a.config.Login == "basic" {
		r.SetBasicAuth(found.Username, found.Secret)
	} else {
		r.Header.Set("Authorization", "Bearer "+found.Secret)
	}
	response, err := a.send(r)
	if err != nil {
		return nil, err
	}
	hideSecrets(response, found.Secret, basicValue(found.Username, found.Secret))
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
	caller, known := response.Request.Context().Value(localKey{}).(reach)
	if !known {
		return nil
	}
	if location := response.Header.Get("Location"); location != "" {
		response.Header.Set("Location", a.localLocation(location, caller))
	}
	a.localLinks(response, caller)
	return nil
}

func (a *Address) localLocation(location string, caller reach) string {
	target, err := url.Parse(location)
	if err != nil {
		return location
	}
	local := caller.base
	switch {
	case target.Scheme == "" && target.Host == "" && strings.HasPrefix(target.Path, "/"):
	case target.Scheme == a.upstream.Scheme && strings.EqualFold(target.Hostname(), a.upstream.Hostname()) && port(target) == port(a.upstream):
		local = caller.origin + caller.base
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
		Gate: a.config.Gate, Git: a.config.Git}
	a.listenMu.Lock()
	if a.listenErr != nil {
		status.Error = a.listenErr.Error()
	}
	a.listenMu.Unlock()
	status.Entries = append(status.Entries, a.entryStatus(ctx, "login", a.config.LoginKey()))
	if a.config.Gate != "" {
		status.Entries = append(status.Entries, a.entryStatus(ctx, "gate", a.config.GateKey()))
	}
	if a.session != nil {
		status.Session, status.SessionError = a.session.status()
	}
	return status
}

func (a *Address) entryStatus(ctx context.Context, role, key string) EntryStatus {
	status := EntryStatus{Role: role, Key: key}
	_, from, err := a.lookup(ctx, key)
	status.From = from
	if err != nil {
		status.Error = err.Error()
	}
	return status
}
