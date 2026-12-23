package main

import (
	"bytes"
	"compress/gzip"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"net/http/cgi"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	dataDir   = "/data"
	brokenDir = "/data/broken"
	jiraTime  = "2006-01-02T15:04:05.000-0700"
	embedMost = 3
	mediaHost = "api.media.atlassian.com"
	githubAPI = "api.github.com"
)

type seen struct {
	Time    string              `json:"time"`
	From    string              `json:"from"`
	Method  string              `json:"method"`
	Path    string              `json:"path"`
	Headers map[string][]string `json:"headers"`
	Body    string              `json:"body"`
}

type stub struct {
	mu       sync.Mutex
	jira     map[string]*jiraHost
	requests map[string][]seen
	files    map[string]attachmentFile
	// githubTokens are the tokens api.github.com and uploads.github.com take
	githubTokens map[string]bool
}

type jiraConfig struct {
	Users      map[string]string `json:"users"`
	Assignable []string          `json:"assignable"`
	Front      string            `json:"front"`
	// LoginMode makes the session login fail the way Jira can: forbidden, xsrfonly or cleared
	LoginMode string `json:"loginMode"`
	// LoginLate is how many milliseconds after it took a session login the Jira answers it
	LoginLate int `json:"loginLate"`
	// ContentBase and SizeExtra let a recipe make attachment links point elsewhere or lie about their size
	ContentBase string `json:"contentBase"`
	SizeExtra   int    `json:"sizeExtra"`
	// UploadAnswer changes how an attachment upload is answered: "numeric" or "bad"
	UploadAnswer string `json:"uploadAnswer"`
	// SearchExtra makes the Cloud search answer this many issues more than maxResults asks for
	SearchExtra int `json:"searchExtra"`
}

type jiraHost struct {
	config   jiraConfig
	cloud    bool
	sessions map[string]string
	logins   int
	failed   int
	issues   map[string]*issue
	order    []string
	next     int
}

type attachmentFile struct {
	host, name, mime string
	data             []byte
}

type comment struct {
	ID      string         `json:"id"`
	Body    string         `json:"body"`
	Author  map[string]any `json:"author"`
	Created string         `json:"created"`
	Updated string         `json:"updated"`
}

type link struct {
	ID        string
	Type      string
	OtherKey  string
	Direction string
}

type attachment struct {
	ID       string
	Filename string
	Size     int
	Mime     string
	Created  string
	Author   map[string]any
}

type issue struct {
	ID          string
	Key         string
	Project     string
	Type        string
	Summary     string
	Description string
	Status      string
	Resolution  string
	Assignee    string
	Reporter    string
	Labels      []string
	Components  []string
	Parent      string
	Priority    string
	NoPriority  bool
	Created     string
	Updated     string
	Custom      map[string]json.RawMessage
	Comments    []comment
	Links       []link
	Attachments []attachment
}

type transition struct {
	ID, Name, To string
	Required     string
}

var workflow = map[string][]transition{
	"To Do":       {{ID: "11", Name: "Start", To: "In Progress"}, {ID: "21", Name: "Finish", To: "Done"}, {ID: "41", Name: "Close", To: "Done"}},
	"In Progress": {{ID: "51", Name: "Resolve", To: "Done", Required: "resolution"}, {ID: "61", Name: "Stop", To: "To Do"}},
	"Done":        {{ID: "31", Name: "Reopen", To: "To Do"}},
}

var linkTypes = map[string][2]string{
	"Blocks":    {"is blocked by", "blocks"},
	"Relates":   {"relates to", "relates to"},
	"Duplicate": {"is duplicated by", "duplicates"},
}

func main() {
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	s := &stub{jira: map[string]*jiraHost{}, requests: map[string][]seen{}, files: map[string]attachmentFile{},
		githubTokens: map[string]bool{}}
	go func() {
		log.Fatal(http.ListenAndServe(":8080", http.HandlerFunc(s.admin)))
	}()
	// a name that starts with "h1-" is served over HTTP/1.1 only (HTTP/2 cannot carry a 101 answer)
	certificate, err := tls.LoadX509KeyPair("/certs/server.crt", "/certs/server.key")
	if err != nil {
		log.Fatal(err)
	}
	base := &tls.Config{Certificates: []tls.Certificate{certificate}}
	base.GetConfigForClient = func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
		if !strings.HasPrefix(strings.ToLower(hello.ServerName), "h1-") {
			return nil, nil
		}
		only := base.Clone()
		only.GetConfigForClient = nil
		only.NextProtos = []string{"http/1.1"}
		return only, nil
	}
	server := &http.Server{Addr: ":443", Handler: http.HandlerFunc(s.serve), ReadHeaderTimeout: 30 * time.Second, TLSConfig: base}
	log.Fatal(server.ListenAndServeTLS("", ""))
}

func hostOf(r *http.Request) string {
	host := strings.ToLower(r.Host)
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	return host
}

func remoteIP(r *http.Request) string {
	ip, _, _ := net.SplitHostPort(r.RemoteAddr)
	return ip
}

func passOnToPassbolt(w http.ResponseWriter, r *http.Request) {
	broken, _ := os.ReadFile(filepath.Join(brokenDir, hostOf(r)))
	if r.URL.Path == strings.TrimSpace(string(broken)) {
		http.Error(w, "broken by the recipe", http.StatusInternalServerError)
		return
	}
	(&httputil.ReverseProxy{Rewrite: func(p *httputil.ProxyRequest) {
		p.SetURL(&url.URL{Scheme: "https", Host: "passbolt.example.com"})
	}}).ServeHTTP(w, r)
}

func (s *stub) serve(w http.ResponseWriter, r *http.Request) {
	host := hostOf(r)
	// unread=<code> answers that status at once, without reading the body, as a server refusing an upload does
	refusal, refuseErr := strconv.Atoi(r.URL.Query().Get("unread"))
	var body []byte
	if refuseErr != nil {
		body, _ = io.ReadAll(io.LimitReader(r.Body, 32<<20))
	}
	r.Body = io.NopCloser(bytes.NewReader(body))
	shown := string(body)
	if len(shown) > 4096 {
		shown = shown[:4096]
	}
	s.mu.Lock()
	s.requests[host] = append(s.requests[host], seen{Time: time.Now().UTC().Format(time.RFC3339Nano), From: remoteIP(r),
		Method: r.Method, Path: r.URL.RequestURI(), Headers: r.Header.Clone(), Body: shown})
	s.mu.Unlock()
	if strings.HasPrefix(hostOf(r), "passbolt-") {
		passOnToPassbolt(w, r)
		return
	}
	if refuseErr == nil {
		// Go's HTTP/1.1 server holds such an answer back until the body arrives, so write it on the connection itself
		if hijacker, can := w.(http.Hijacker); can {
			if conn, _, err := hijacker.Hijack(); err == nil {
				fmt.Fprintf(conn, "HTTP/1.1 %d %s\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", refusal, http.StatusText(refusal))
				conn.Close()
				return
			}
		}
		w.WriteHeader(refusal)
		return
	}
	switch {
	case slices.Contains(githubDownloads, host):
		s.githubDownload(w, r, host)
	case host == githubUploads, host == githubAPI && r.URL.Path != "/repos/thanostourik/foblet/releases/latest":
		s.githubAPIServe(w, r, host, body)
	case host == githubAPI || host == "github.com":
		s.github(w, r, host)
	case host == mediaHost:
		s.media(w, r)
	case strings.HasSuffix(host, ".atlassian.net") || strings.HasPrefix(host, "jira"):
		s.jiraServe(w, r, host, body)
	case strings.HasPrefix(host, "git"):
		s.git(w, r, host)
	default:
		echo(w, r, body)
	}
}

func echo(w http.ResponseWriter, r *http.Request, body []byte) {
	q := r.URL.Query()
	// early=<Name>:<value> (repeatable) sends a 103 Early Hints answer with these headers before the real one
	if early := q["early"]; len(early) > 0 {
		for _, header := range early {
			if name, value, ok := strings.Cut(header, ":"); ok {
				w.Header().Add(strings.TrimSpace(name), strings.TrimSpace(value))
			}
		}
		w.WriteHeader(http.StatusEarlyHints)
		clear(w.Header())
	}
	for _, header := range q["header"] {
		if name, value, ok := strings.Cut(header, ":"); ok {
			w.Header().Add(strings.TrimSpace(name), strings.TrimSpace(value))
		}
	}
	if location := q.Get("location"); location != "" {
		w.Header().Set("Location", location)
	}
	status := http.StatusOK
	if code, err := strconv.Atoi(q.Get("status")); err == nil {
		status = code
	}
	// trailer=<Name>:<value> (repeatable) sends a trailer after the body
	for _, trailer := range q["trailer"] {
		if name, _, ok := strings.Cut(trailer, ":"); ok {
			w.Header().Add("Trailer", strings.TrimSpace(name))
		}
	}
	defer func() {
		for _, trailer := range q["trailer"] {
			if name, value, ok := strings.Cut(trailer, ":"); ok {
				w.Header().Set(strings.TrimSpace(name), strings.TrimSpace(value))
			}
		}
	}()
	// cut=1 announces a longer body than it sends, then breaks the connection
	if q.Get("cut") != "" {
		w.Header().Set("Content-Type", "text/plain")
		w.Header().Set("Content-Length", "100000")
		w.WriteHeader(status)
		io.WriteString(w, "verify-cut-short-start ")
		w.(http.Flusher).Flush()
		panic(http.ErrAbortHandler)
	}
	// garbage=<text> answers with a line that is not HTTP; trailerjunk=<text> answers 200 "hello" whose chunked body ends
	// in a broken trailer line holding <text>; upgrade=<text> switches to the protocol the request's Upgrade names
	// (websocket when none) and sends <text> on the switched connection. All need HTTP/1.1 (an h1- host).
	for _, raw := range []string{"garbage", "trailerjunk", "upgrade"} {
		text, ok := q[raw]
		hijacker, can := w.(http.Hijacker)
		if !ok || !can {
			continue
		}
		conn, _, err := hijacker.Hijack()
		if err != nil {
			continue
		}
		switch raw {
		case "garbage":
			io.WriteString(conn, text[0]+"\r\n\r\n")
		case "upgrade":
			protocol := r.Header.Get("Upgrade")
			if protocol == "" {
				protocol = "websocket"
			}
			io.WriteString(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: "+protocol+"\r\nConnection: Upgrade\r\n\r\n"+text[0])
		default:
			io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\nBad Line "+text[0]+"\r\n\r\n")
		}
		conn.Close()
		return
	}
	if text, ok := q["body"]; ok {
		w.Header().Set("Content-Type", "text/plain")
		if r.Header.Get("Range") != "" {
			http.ServeContent(w, r, "", time.Time{}, strings.NewReader(text[0]))
			return
		}
		// gzip=1 compresses the body, whatever encoding the request accepts
		if q.Has("gzip") {
			w.Header().Set("Content-Encoding", "gzip")
			w.WriteHeader(status)
			zipped := gzip.NewWriter(w)
			io.WriteString(zipped, text[0])
			zipped.Close()
			return
		}
		if q.Has("notype") { // notype=1 sends no Content-Type at all
			w.Header()["Content-Type"] = nil
		}
		w.WriteHeader(status)
		// wait=<ms> sends the headers at once and the body only after that many milliseconds
		if ms, err := strconv.Atoi(q.Get("wait")); err == nil && ms > 0 {
			w.(http.Flusher).Flush()
			time.Sleep(time.Duration(ms) * time.Millisecond)
		}
		// split=<n> sends the first n bytes, then the rest 300 ms later, as two separate writes
		if n, err := strconv.Atoi(q.Get("split")); err == nil && n > 0 && n < len(text[0]) {
			io.WriteString(w, text[0][:n])
			w.(http.Flusher).Flush()
			time.Sleep(300 * time.Millisecond)
			io.WriteString(w, text[0][n:])
			return
		}
		io.WriteString(w, text[0])
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(map[string]any{"method": r.Method, "host": r.Host, "path": r.URL.Path, "query": r.URL.RawQuery,
		"headers": r.Header, "body": string(body)})
}

func (s *stub) github(w http.ResponseWriter, r *http.Request, host string) {
	folder := filepath.Join(dataDir, "github", remoteIP(r))
	if host == githubAPI {
		data, err := os.ReadFile(filepath.Join(folder, "latest.json"))
		if err != nil {
			http.Error(w, `{"message":"Not Found"}`, http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Write(data)
		return
	}
	file := filepath.Join(folder, "files", filepath.Base(r.URL.Path))
	if _, err := os.Stat(file); err != nil {
		http.Error(w, "Not Found", http.StatusNotFound)
		return
	}
	http.ServeFile(w, r, file)
}

func (s *stub) git(w http.ResponseWriter, r *http.Request, host string) {
	root := filepath.Join(dataDir, "git", host)
	auth, err := os.ReadFile(filepath.Join(root, "auth"))
	if err != nil {
		http.Error(w, "stub: git host "+host+" is not set up (bin/stub git-host)", http.StatusNotFound)
		return
	}
	kind, value, _ := strings.Cut(strings.TrimSpace(string(auth)), " ")
	wanted := ""
	switch kind {
	case "basic":
		user, pass, _ := strings.Cut(value, ":")
		wanted = "Basic " + base64.StdEncoding.EncodeToString([]byte(user+":"+pass))
	case "bearer":
		wanted = "Bearer " + value
	}
	if r.Header.Get("Authorization") != wanted {
		w.Header().Set("WWW-Authenticate", `Basic realm="git"`)
		http.Error(w, "stub: wrong or missing login", http.StatusUnauthorized)
		return
	}
	handler := &cgi.Handler{Path: "/usr/lib/git-core/git-http-backend", Root: "/",
		Env: []string{"GIT_PROJECT_ROOT=" + root, "GIT_HTTP_EXPORT_ALL=1", "REMOTE_USER=verify"}}
	handler.ServeHTTP(w, r)
}

func (s *stub) media(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" {
		http.Error(w, "stub: a login was sent to the media host", http.StatusBadRequest)
		return
	}
	id := strings.TrimPrefix(r.URL.Path, "/file/")
	s.mu.Lock()
	file, ok := s.files[id]
	s.mu.Unlock()
	if !ok {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", file.mime)
	w.Write(file.data)
}

func jiraError(w http.ResponseWriter, status int, messages []string, fields map[string]string) {
	if messages == nil {
		messages = []string{}
	}
	if fields == nil {
		fields = map[string]string{}
	}
	writeJSON(w, status, map[string]any{"errorMessages": messages, "errors": fields})
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json;charset=UTF-8")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(value)
}

func randomHex(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func now() string { return time.Now().UTC().Format(jiraTime) }

var jiraSession = regexp.MustCompile(`^/rest/auth/(1|latest)/session$`)

// late=<ms> on any Jira request, and loginLate of the host's config on a login, hold the answer back that long after
// the Jira has handled the request. A path that starts with /jira, in any case, is the same Jira under a path.
func (s *stub) jiraServe(w http.ResponseWriter, r *http.Request, host string, body []byte) {
	if len(r.URL.Path) > 6 && strings.EqualFold(r.URL.Path[:6], "/jira/") {
		under := *r.URL
		under.Path, under.RawPath = r.URL.Path[5:], ""
		r.URL = &under
	}
	late, _ := strconv.Atoi(r.URL.Query().Get("late"))
	s.mu.Lock()
	if h := s.jira[host]; h != nil && r.Method == http.MethodPost && jiraSession.MatchString(r.URL.Path) {
		late = h.config.LoginLate
	}
	s.mu.Unlock()
	if late <= 0 {
		s.jiraAnswer(w, r, host, body)
		return
	}
	held := httptest.NewRecorder()
	s.jiraAnswer(held, r, host, body)
	time.Sleep(time.Duration(late) * time.Millisecond)
	for name, values := range held.Header() {
		w.Header()[name] = values
	}
	w.WriteHeader(held.Code)
	w.Write(held.Body.Bytes())
}

func (s *stub) jiraAnswer(w http.ResponseWriter, r *http.Request, host string, body []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	h := s.jira[host]
	if h == nil {
		http.Error(w, "stub: Jira host "+host+" is not set up (bin/stub jira "+host+" ...)", http.StatusNotFound)
		return
	}
	if h.config.Front != "" && !h.cloud {
		user, pass, _ := strings.Cut(h.config.Front, ":")
		u, p, ok := r.BasicAuth()
		if !ok || u != user || p != pass {
			w.Header().Set("WWW-Authenticate", `Basic realm="front login"`)
			http.Error(w, "stub: front login required", http.StatusUnauthorized)
			return
		}
	}
	path := r.URL.Path
	if !h.cloud && jiraSession.MatchString(path) {
		h.session(w, r, body)
		return
	}
	me, ok := h.authenticate(r)
	if !ok {
		jiraError(w, http.StatusUnauthorized, []string{"You are not authenticated. Authentication required to perform this operation."}, nil)
		return
	}
	h.route(w, r, host, me, body, s)
}

func (h *jiraHost) session(w http.ResponseWriter, r *http.Request, body []byte) {
	switch r.Method {
	case http.MethodPost:
		var login struct{ Username, Password string }
		json.Unmarshal(body, &login)
		if h.config.LoginMode == "forbidden" {
			jiraError(w, http.StatusForbidden, []string{"Captcha required"}, nil)
			return
		}
		if want, ok := h.config.Users[login.Username]; !ok || want != login.Password {
			h.failed++
			jiraError(w, http.StatusUnauthorized, []string{"Login failed"}, nil)
			return
		}
		h.logins++
		id := randomHex(16)
		h.sessions[id] = login.Username
		switch h.config.LoginMode {
		case "xsrfonly":
			http.SetCookie(w, &http.Cookie{Name: "atlassian.xsrf.token", Value: "verify-xsrf", Path: "/", Secure: true})
		case "cleared":
			http.SetCookie(w, &http.Cookie{Name: "JSESSIONID", Value: id, Path: "/", HttpOnly: true, Secure: true})
			http.SetCookie(w, &http.Cookie{Name: "JSESSIONID", Value: "", Path: "/", MaxAge: -1, Secure: true})
		default:
			http.SetCookie(w, &http.Cookie{Name: "JSESSIONID", Value: id, Path: "/", HttpOnly: true, Secure: true})
		}
		writeJSON(w, http.StatusOK, map[string]any{"session": map[string]string{"name": "JSESSIONID", "value": id},
			"loginInfo": map[string]any{"loginCount": h.logins, "previousLoginTime": now()}})
	case http.MethodGet:
		if cookie, err := r.Cookie("JSESSIONID"); err == nil && h.sessions[cookie.Value] != "" {
			writeJSON(w, http.StatusOK, map[string]any{"self": "/rest/api/2/user?username=" + h.sessions[cookie.Value], "name": h.sessions[cookie.Value]})
			return
		}
		jiraError(w, http.StatusUnauthorized, []string{"You are not authenticated."}, nil)
	case http.MethodDelete:
		if cookie, err := r.Cookie("JSESSIONID"); err == nil {
			delete(h.sessions, cookie.Value)
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func (h *jiraHost) authenticate(r *http.Request) (string, bool) {
	if h.cloud {
		u, p, ok := r.BasicAuth()
		if ok && h.config.Users[u] == p && p != "" {
			return u, true
		}
		return "", false
	}
	cookie, err := r.Cookie("JSESSIONID")
	if err != nil || h.sessions[cookie.Value] == "" {
		return "", false
	}
	return h.sessions[cookie.Value], true
}

func (h *jiraHost) user(name string) map[string]any {
	if name == "" {
		return nil
	}
	if h.cloud {
		return map[string]any{"accountId": name, "displayName": "User " + name, "active": true}
	}
	return map[string]any{"name": name, "key": name, "displayName": "User " + name, "active": true}
}

func (h *jiraHost) assignable(name string) bool {
	if _, ok := h.config.Users[name]; ok {
		return true
	}
	for _, other := range h.config.Assignable {
		if other == name {
			return true
		}
	}
	return false
}

var issuePattern = regexp.MustCompile(`^/rest/api/(?:2|latest)/issue/([^/]+)(?:/([a-z]+))?$`)

func (h *jiraHost) route(w http.ResponseWriter, r *http.Request, host, me string, body []byte, s *stub) {
	path := r.URL.Path
	base := "https://" + r.Host
	switch {
	case path == "/rest/api/2/myself":
		writeJSON(w, http.StatusOK, h.user(me))
	case path == "/rest/api/2/serverInfo":
		writeJSON(w, http.StatusOK, map[string]any{"baseUrl": base, "version": "9.12.0", "deploymentType": map[bool]string{true: "Cloud", false: "Server"}[h.cloud]})
	case path == "/stub/redirect":
		q := r.URL.Query()
		status, err := strconv.Atoi(q.Get("status"))
		if err != nil {
			status = http.StatusFound
		}
		w.Header().Set("Location", q.Get("to"))
		w.WriteHeader(status)
	case path == "/stub/echo":
		echo(w, r, body)
	case path == "/rest/api/2/search" && r.Method == http.MethodGet && !h.cloud:
		h.searchServer(w, r, me, base)
	case path == "/rest/api/2/search/jql" && r.Method == http.MethodGet && h.cloud:
		h.searchCloud(w, r, me, base)
	case path == "/rest/api/2/issue" && r.Method == http.MethodPost:
		h.create(w, body, me, base)
	case path == "/rest/api/2/issueLink" && r.Method == http.MethodPost:
		h.link(w, body)
	case path == "/rest/api/2/issueLinkType":
		var types []map[string]string
		for name, verbs := range linkTypes {
			types = append(types, map[string]string{"name": name, "inward": verbs[0], "outward": verbs[1]})
		}
		writeJSON(w, http.StatusOK, map[string]any{"issueLinkTypes": types})
	case strings.HasPrefix(path, "/secure/attachment/") && !h.cloud:
		parts := strings.Split(strings.TrimPrefix(path, "/secure/attachment/"), "/")
		s.serveFile(w, r, host, parts[0])
	case strings.HasPrefix(path, "/rest/api/2/attachment/content/") && h.cloud:
		id := strings.TrimPrefix(path, "/rest/api/2/attachment/content/")
		if file, ok := s.files[id]; !ok || file.host != host {
			jiraError(w, http.StatusNotFound, []string{"The attachment does not exist."}, nil)
			return
		}
		w.Header().Set("Location", "https://"+mediaHost+"/file/"+id)
		w.WriteHeader(http.StatusSeeOther)
	default:
		m := issuePattern.FindStringSubmatch(path)
		if m == nil {
			jiraError(w, http.StatusNotFound, []string{"null for uri: " + base + path}, nil)
			return
		}
		key := strings.ToUpper(m[1])
		is := h.issues[key]
		if is == nil {
			jiraError(w, http.StatusNotFound, []string{"Issue does not exist or you do not have permission to see it."}, nil)
			return
		}
		h.issueRoute(w, r, is, m[2], body, me, base, host, s)
	}
}

func (s *stub) serveFile(w http.ResponseWriter, r *http.Request, host, id string) {
	file, ok := s.files[id]
	if !ok || file.host != host {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", file.mime)
	w.Write(file.data)
}

func (h *jiraHost) issueRoute(w http.ResponseWriter, r *http.Request, is *issue, sub string, body []byte, me, base, host string, s *stub) {
	switch {
	case sub == "" && r.Method == http.MethodGet:
		writeJSON(w, http.StatusOK, h.render(is, base, true))
	case sub == "" && r.Method == http.MethodPut:
		var payload struct {
			Fields map[string]json.RawMessage `json:"fields"`
		}
		if err := json.Unmarshal(body, &payload); err != nil {
			jiraError(w, http.StatusBadRequest, []string{"Unexpected request body"}, nil)
			return
		}
		if problems := h.apply(is, payload.Fields, false); len(problems) > 0 {
			jiraError(w, http.StatusBadRequest, nil, problems)
			return
		}
		is.Updated = now()
		w.WriteHeader(http.StatusNoContent)
	case sub == "comment" && r.Method == http.MethodPost:
		var payload struct{ Body string }
		json.Unmarshal(body, &payload)
		if strings.TrimSpace(payload.Body) == "" {
			jiraError(w, http.StatusBadRequest, nil, map[string]string{"comment": "Comment body can not be empty!"})
			return
		}
		c := comment{ID: strconv.Itoa(10000 + len(is.Comments) + 1), Body: payload.Body, Author: h.user(me), Created: now(), Updated: now()}
		is.Comments = append(is.Comments, c)
		is.Updated = now()
		writeJSON(w, http.StatusCreated, c)
	case sub == "comment" && r.Method == http.MethodGet:
		start, _ := strconv.Atoi(r.URL.Query().Get("startAt"))
		most, err := strconv.Atoi(r.URL.Query().Get("maxResults"))
		if err != nil || most <= 0 {
			most = 50
		}
		page := []comment{}
		for i := start; i < len(is.Comments) && len(page) < most; i++ {
			page = append(page, is.Comments[i])
		}
		writeJSON(w, http.StatusOK, map[string]any{"startAt": start, "maxResults": most, "total": len(is.Comments), "comments": page})
	case sub == "transitions" && r.Method == http.MethodGet:
		var list []map[string]any
		for _, t := range workflow[is.Status] {
			fields := map[string]any{}
			if t.Required != "" {
				fields[t.Required] = map[string]any{"required": true, "name": t.Required}
			}
			list = append(list, map[string]any{"id": t.ID, "name": t.Name, "to": map[string]any{"name": t.To}, "fields": fields})
		}
		writeJSON(w, http.StatusOK, map[string]any{"expand": "transitions", "transitions": list})
	case sub == "transitions" && r.Method == http.MethodPost:
		var payload struct {
			Transition struct{ ID string } `json:"transition"`
			Fields     map[string]json.RawMessage
		}
		json.Unmarshal(body, &payload)
		for _, t := range workflow[is.Status] {
			if t.ID != payload.Transition.ID {
				continue
			}
			if t.Required != "" && payload.Fields[t.Required] == nil {
				jiraError(w, http.StatusBadRequest, nil, map[string]string{t.Required: "Field '" + t.Required + "' is required"})
				return
			}
			if problems := h.apply(is, payload.Fields, false); len(problems) > 0 {
				jiraError(w, http.StatusBadRequest, nil, problems)
				return
			}
			is.Status = t.To
			is.Updated = now()
			w.WriteHeader(http.StatusNoContent)
			return
		}
		jiraError(w, http.StatusBadRequest, []string{"It seems that you have tried to perform a workflow operation (" + payload.Transition.ID + ") that is not valid for the current state of this issue (" + is.Key + ")."}, nil)
	case sub == "assignee" && r.Method == http.MethodPut:
		var payload map[string]*string
		json.Unmarshal(body, &payload)
		field := "name"
		if h.cloud {
			field = "accountId"
		}
		value, present := payload[field]
		if !present {
			jiraError(w, http.StatusBadRequest, nil, map[string]string{field: "Specify the " + field})
			return
		}
		if value == nil || *value == "" || *value == "-1" {
			is.Assignee = ""
		} else if !h.assignable(*value) {
			jiraError(w, http.StatusBadRequest, nil, map[string]string{"assignee": "User '" + *value + "' does not exist."})
			return
		} else {
			is.Assignee = *value
		}
		is.Updated = now()
		w.WriteHeader(http.StatusNoContent)
	case sub == "attachments" && r.Method == http.MethodPost:
		if r.Header.Get("X-Atlassian-Token") != "no-check" {
			http.Error(w, "XSRF check failed", http.StatusForbidden)
			return
		}
		r.Body = io.NopCloser(bytes.NewReader(body))
		if err := r.ParseMultipartForm(32 << 20); err != nil {
			jiraError(w, http.StatusBadRequest, []string{"stub: " + err.Error()}, nil)
			return
		}
		var added []map[string]any
		for _, header := range r.MultipartForm.File["file"] {
			f, _ := header.Open()
			data, _ := io.ReadAll(f)
			f.Close()
			kind := header.Header.Get("Content-Type")
			if kind == "" {
				kind = mime.TypeByExtension(filepath.Ext(header.Filename))
			}
			a := attachment{ID: strconv.Itoa(20000 + len(s.files) + 1), Filename: header.Filename, Size: len(data), Mime: kind, Created: now(), Author: h.user(me)}
			s.files[a.ID] = attachmentFile{host: host, name: a.Filename, mime: kind, data: data}
			is.Attachments = append(is.Attachments, a)
			rendered := h.renderAttachment(a, base)
			switch h.config.UploadAnswer {
			case "numeric":
				id, _ := strconv.Atoi(a.ID)
				rendered["id"], rendered["created"] = id, 1700000000000
			case "bad":
				rendered["id"] = map[string]int{"x": 1}
			}
			added = append(added, rendered)
		}
		if len(added) == 0 {
			jiraError(w, http.StatusBadRequest, []string{"stub: no file field"}, nil)
			return
		}
		is.Updated = now()
		writeJSON(w, http.StatusOK, added)
	default:
		jiraError(w, http.StatusMethodNotAllowed, []string{"stub: " + r.Method + " is not answered here"}, nil)
	}
}

func (h *jiraHost) apply(is *issue, fields map[string]json.RawMessage, creating bool) map[string]string {
	problems := map[string]string{}
	for id, raw := range fields {
		var text string
		switch id {
		case "summary", "description", "resolution":
			if id == "resolution" {
				var named struct{ Name string }
				if json.Unmarshal(raw, &named) != nil || named.Name == "" {
					problems[id] = "Could not find valid 'name' for resolution"
					continue
				}
				is.Resolution = named.Name
				continue
			}
			if json.Unmarshal(raw, &text) != nil {
				problems[id] = "Operation value must be a string"
				continue
			}
			if id == "summary" {
				if strings.TrimSpace(text) == "" {
					problems[id] = "You must specify a summary of the issue."
					continue
				}
				is.Summary = text
			} else {
				is.Description = text
			}
		case "labels":
			var labels []string
			if json.Unmarshal(raw, &labels) != nil {
				problems[id] = "data was not an array"
				continue
			}
			is.Labels = labels
		case "priority":
			var named struct{ Name string }
			if string(raw) == "null" {
				is.NoPriority, is.Priority = true, ""
			} else if json.Unmarshal(raw, &named) != nil || named.Name == "" {
				problems[id] = "Could not find valid 'name' for priority"
			} else {
				is.NoPriority, is.Priority = false, named.Name
			}
		case "components":
			var list []struct{ Name string }
			if json.Unmarshal(raw, &list) != nil {
				problems[id] = "data was not an array"
				continue
			}
			is.Components = nil
			for _, c := range list {
				is.Components = append(is.Components, c.Name)
			}
		case "parent":
			var parent struct{ Key string }
			if json.Unmarshal(raw, &parent) != nil || h.issues[strings.ToUpper(parent.Key)] == nil {
				problems[id] = "Given parent issue does not exist"
				continue
			}
			is.Parent = strings.ToUpper(parent.Key)
		case "project", "issuetype":
			if !creating {
				problems[id] = "Field '" + id + "' cannot be set. It is not on the appropriate screen, or unknown."
			}
		default:
			if !strings.HasPrefix(id, "customfield_") {
				problems[id] = "Field '" + id + "' cannot be set. It is not on the appropriate screen, or unknown."
				continue
			}
			is.Custom[id] = raw
		}
	}
	return problems
}

func (h *jiraHost) create(w http.ResponseWriter, body []byte, me, base string) {
	var payload struct {
		Fields map[string]json.RawMessage `json:"fields"`
	}
	if err := json.Unmarshal(body, &payload); err != nil || payload.Fields == nil {
		jiraError(w, http.StatusBadRequest, []string{"Unexpected request body"}, nil)
		return
	}
	var project struct{ Key string }
	var kind struct{ Name string }
	json.Unmarshal(payload.Fields["project"], &project)
	json.Unmarshal(payload.Fields["issuetype"], &kind)
	problems := map[string]string{}
	if project.Key == "" {
		problems["project"] = "project is required"
	}
	if kind.Name == "" {
		problems["issuetype"] = "issue type is required"
	} else if kind.Name != "Task" && kind.Name != "Bug" && kind.Name != "Story" {
		problems["issuetype"] = "Specify a valid issue type"
	}
	if payload.Fields["summary"] == nil {
		problems["summary"] = "You must specify a summary of the issue."
	}
	is := &issue{Project: strings.ToUpper(project.Key), Type: kind.Name, Status: "To Do", Reporter: me, Created: now(), Updated: now(), Custom: map[string]json.RawMessage{}}
	for id, text := range h.apply(is, payload.Fields, true) {
		problems[id] = text
	}
	if len(problems) > 0 {
		jiraError(w, http.StatusBadRequest, nil, problems)
		return
	}
	h.next++
	count := 0
	for _, key := range h.order {
		if strings.HasPrefix(key, is.Project+"-") {
			count++
		}
	}
	is.ID = strconv.Itoa(10000 + h.next)
	is.Key = fmt.Sprintf("%s-%d", is.Project, count+1)
	h.issues[is.Key] = is
	h.order = append(h.order, is.Key)
	writeJSON(w, http.StatusCreated, map[string]string{"id": is.ID, "key": is.Key, "self": base + "/rest/api/2/issue/" + is.ID})
}

func (h *jiraHost) link(w http.ResponseWriter, body []byte) {
	var payload struct {
		Type         struct{ Name string } `json:"type"`
		InwardIssue  struct{ Key string }  `json:"inwardIssue"`
		OutwardIssue struct{ Key string }  `json:"outwardIssue"`
	}
	json.Unmarshal(body, &payload)
	name := ""
	for known := range linkTypes {
		if strings.EqualFold(known, payload.Type.Name) {
			name = known
		}
	}
	if name == "" {
		jiraError(w, http.StatusNotFound, []string{"No issue link type with name '" + payload.Type.Name + "' found."}, nil)
		return
	}
	in, out := h.issues[strings.ToUpper(payload.InwardIssue.Key)], h.issues[strings.ToUpper(payload.OutwardIssue.Key)]
	if in == nil || out == nil {
		jiraError(w, http.StatusNotFound, []string{"Issue Does Not Exist"}, nil)
		return
	}
	id := randomHex(4)
	in.Links = append(in.Links, link{ID: id, Type: name, OtherKey: out.Key, Direction: "outward"})
	out.Links = append(out.Links, link{ID: id, Type: name, OtherKey: in.Key, Direction: "inward"})
	w.WriteHeader(http.StatusCreated)
}

func (h *jiraHost) renderAttachment(a attachment, base string) map[string]any {
	content := base + "/secure/attachment/" + a.ID + "/" + a.Filename
	if h.config.ContentBase != "" {
		content = h.config.ContentBase + "/secure/attachment/" + a.ID + "/" + a.Filename
	}
	if h.cloud {
		content = base + "/rest/api/2/attachment/content/" + a.ID
	}
	return map[string]any{"id": a.ID, "self": base + "/rest/api/2/attachment/" + a.ID, "filename": a.Filename, "size": a.Size + h.config.SizeExtra,
		"mimeType": a.Mime, "created": a.Created, "author": a.Author, "content": content}
}

func (h *jiraHost) render(is *issue, base string, full bool) map[string]any {
	fields := map[string]any{
		"summary":   is.Summary,
		"status":    map[string]any{"name": is.Status, "statusCategory": map[string]string{"name": is.Status}},
		"issuetype": map[string]any{"name": is.Type},
		"project":   map[string]any{"key": is.Project, "name": is.Project},
		"assignee":  h.user(is.Assignee),
		"reporter":  h.user(is.Reporter),
		"created":   is.Created,
		"updated":   is.Updated,
	}
	switch {
	case is.NoPriority:
		fields["priority"] = nil
	case is.Priority != "":
		fields["priority"] = map[string]any{"name": is.Priority}
	default:
		fields["priority"] = map[string]any{"name": "Medium"}
	}
	if is.Resolution != "" {
		fields["resolution"] = map[string]any{"name": is.Resolution}
	} else {
		fields["resolution"] = nil
	}
	if full {
		fields["description"] = nil
		if is.Description != "" {
			fields["description"] = is.Description
		}
		labels := is.Labels
		if labels == nil {
			labels = []string{}
		}
		fields["labels"] = labels
		embedded := is.Comments
		if len(embedded) > embedMost {
			embedded = embedded[:embedMost]
		}
		fields["comment"] = map[string]any{"comments": append([]comment{}, embedded...), "maxResults": embedMost, "total": len(is.Comments), "startAt": 0}
		attachments := []map[string]any{}
		for _, a := range is.Attachments {
			attachments = append(attachments, h.renderAttachment(a, base))
		}
		fields["attachment"] = attachments
		links := []map[string]any{}
		for _, l := range is.Links {
			verbs := linkTypes[l.Type]
			other := h.issues[l.OtherKey]
			entry := map[string]any{"id": l.ID, "type": map[string]string{"name": l.Type, "inward": verbs[0], "outward": verbs[1]}}
			brief := map[string]any{"key": l.OtherKey, "fields": map[string]any{"summary": other.Summary, "status": map[string]string{"name": other.Status}}}
			if l.Direction == "outward" {
				entry["outwardIssue"] = brief
			} else {
				entry["inwardIssue"] = brief
			}
			links = append(links, entry)
		}
		fields["issuelinks"] = links
		subtasks := []map[string]any{}
		for _, key := range h.order {
			if sub := h.issues[key]; sub.Parent == is.Key {
				subtasks = append(subtasks, map[string]any{"id": sub.ID, "key": sub.Key, "fields": map[string]any{"summary": sub.Summary,
					"status": map[string]any{"name": sub.Status}, "issuetype": map[string]any{"name": sub.Type}}})
			}
		}
		fields["subtasks"] = subtasks
		components := []map[string]string{}
		for _, name := range is.Components {
			components = append(components, map[string]string{"name": name})
		}
		fields["components"] = components
		if is.Parent != "" {
			fields["parent"] = map[string]any{"key": is.Parent}
		}
		fields["customfield_99999"] = nil
		for id, raw := range is.Custom {
			fields[id] = raw
		}
	}
	return map[string]any{"id": is.ID, "key": is.Key, "self": base + "/rest/api/2/issue/" + is.ID, "fields": fields}
}

func (h *jiraHost) match(jql, me string) ([]*issue, error) {
	jql = regexp.MustCompile(`(?i)\s+order\s+by\s+.*$`).ReplaceAllString(strings.TrimSpace(jql), "")
	clause := regexp.MustCompile(`(?i)^(project|key|status|assignee|summary|text|resolution|labels)\s*(=|~|!=)\s*(.+)$`)
	type test func(*issue) bool
	var tests []test
	if jql != "" {
		for _, part := range regexp.MustCompile(`(?i)\s+and\s+`).Split(jql, -1) {
			m := clause.FindStringSubmatch(strings.TrimSpace(part))
			if m == nil {
				return nil, fmt.Errorf("Error in the JQL Query: Expecting operator but got '%s'.", strings.TrimSpace(part))
			}
			field, op, value := strings.ToLower(m[1]), m[2], strings.Trim(strings.TrimSpace(m[3]), `"'`)
			if value == "currentUser()" {
				value = me
			}
			var t test
			switch field {
			case "project":
				t = func(i *issue) bool { return strings.EqualFold(i.Project, value) }
			case "key":
				t = func(i *issue) bool { return strings.EqualFold(i.Key, value) }
			case "status":
				t = func(i *issue) bool { return strings.EqualFold(i.Status, value) }
			case "assignee":
				t = func(i *issue) bool { return i.Assignee == value || (value == "EMPTY" && i.Assignee == "") }
			case "summary", "text":
				t = func(i *issue) bool {
					return strings.Contains(strings.ToLower(i.Summary+" "+i.Description), strings.ToLower(value))
				}
			case "resolution":
				t = func(i *issue) bool {
					return (strings.EqualFold(value, "Unresolved") && i.Resolution == "") || strings.EqualFold(i.Resolution, value)
				}
			case "labels":
				t = func(i *issue) bool {
					for _, l := range i.Labels {
						if l == value {
							return true
						}
					}
					return false
				}
			}
			if op == "!=" {
				inner := t
				t = func(i *issue) bool { return !inner(i) }
			}
			tests = append(tests, t)
		}
	}
	var found []*issue
	for i := len(h.order) - 1; i >= 0; i-- {
		is := h.issues[h.order[i]]
		ok := true
		for _, t := range tests {
			ok = ok && t(is)
		}
		if ok {
			found = append(found, is)
		}
	}
	return found, nil
}

func (h *jiraHost) searchServer(w http.ResponseWriter, r *http.Request, me, base string) {
	q := r.URL.Query()
	found, err := h.match(q.Get("jql"), me)
	if err != nil {
		jiraError(w, http.StatusBadRequest, []string{err.Error()}, nil)
		return
	}
	start, _ := strconv.Atoi(q.Get("startAt"))
	most, err := strconv.Atoi(q.Get("maxResults"))
	if err != nil || most <= 0 || most > 50 {
		most = 50
	}
	page := []map[string]any{}
	for i := start; i < len(found) && len(page) < most; i++ {
		page = append(page, h.render(found[i], base, false))
	}
	writeJSON(w, http.StatusOK, map[string]any{"startAt": start, "maxResults": most, "total": len(found), "issues": page})
}

func (h *jiraHost) searchCloud(w http.ResponseWriter, r *http.Request, me, base string) {
	q := r.URL.Query()
	found, err := h.match(q.Get("jql"), me)
	if err != nil {
		jiraError(w, http.StatusBadRequest, []string{err.Error()}, nil)
		return
	}
	start := 0
	if token := q.Get("nextPageToken"); token != "" {
		start, _ = strconv.Atoi(strings.TrimPrefix(token, "page-"))
	}
	most, err := strconv.Atoi(q.Get("maxResults"))
	if err != nil || most <= 0 || most > 100 {
		most = 50
	}
	page := []map[string]any{}
	most += h.config.SearchExtra
	for i := start; i < len(found) && len(page) < most; i++ {
		page = append(page, h.render(found[i], base, false))
	}
	answer := map[string]any{"issues": page, "isLast": start+len(page) >= len(found)}
	if start+len(page) < len(found) {
		answer["nextPageToken"] = fmt.Sprintf("page-%d", start+len(page))
	}
	writeJSON(w, http.StatusOK, answer)
}

func (s *stub) admin(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	if len(parts) < 2 {
		http.Error(w, "stub admin: unknown path", http.StatusNotFound)
		return
	}
	host := strings.ToLower(parts[1])
	switch {
	case parts[0] == "requests" && r.Method == http.MethodGet:
		list := s.requests[host]
		if list == nil {
			list = []seen{}
		}
		writeJSON(w, http.StatusOK, list)
	case parts[0] == "requests" && r.Method == http.MethodDelete:
		delete(s.requests, host)
		w.WriteHeader(http.StatusNoContent)
	case parts[0] == "github" && r.Method == http.MethodPut:
		s.githubTokens[parts[1]] = true
		w.WriteHeader(http.StatusNoContent)
	case parts[0] == "jira" && len(parts) == 2 && r.Method == http.MethodPut:
		var config jiraConfig
		if err := json.NewDecoder(r.Body).Decode(&config); err != nil {
			http.Error(w, "stub admin: "+err.Error(), http.StatusBadRequest)
			return
		}
		if h := s.jira[host]; h != nil {
			h.config = config
			h.sessions = map[string]string{}
		} else {
			s.jira[host] = &jiraHost{config: config, cloud: strings.HasSuffix(host, ".atlassian.net"), sessions: map[string]string{}, issues: map[string]*issue{}}
		}
		w.WriteHeader(http.StatusNoContent)
	case parts[0] == "jira" && len(parts) == 2 && r.Method == http.MethodGet:
		h := s.jira[host]
		if h == nil {
			http.NotFound(w, r)
			return
		}
		var keys []string
		keys = append(keys, h.order...)
		sort.Strings(keys)
		issues := map[string]any{}
		for _, key := range keys {
			issues[key] = h.render(h.issues[key], "https://"+host, true)
		}
		writeJSON(w, http.StatusOK, map[string]any{"cloud": h.cloud, "logins": h.logins, "failed": h.failed, "sessions": len(h.sessions), "issues": issues})
	case parts[0] == "jira" && len(parts) == 3 && parts[2] == "end-sessions" && r.Method == http.MethodPost:
		if h := s.jira[host]; h != nil {
			h.sessions = map[string]string{}
		}
		w.WriteHeader(http.StatusNoContent)
	case parts[0] == "jira" && len(parts) == 2 && r.Method == http.MethodDelete:
		delete(s.jira, host)
		delete(s.requests, host)
		w.WriteHeader(http.StatusNoContent)
	default:
		http.Error(w, "stub admin: unknown path", http.StatusNotFound)
	}
}
