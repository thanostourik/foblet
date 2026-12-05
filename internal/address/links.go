package address

import (
	"bytes"
	"io"
	"net/http"
	"strings"
)

// A service writes links to itself into its JSON answers, with its real address: where to
// download an attachment, where the next page is. A program that follows such a link would
// leave the local address, and arrive at the service with no login. So a JSON value that
// starts with the upstream's address gets the caller's address for it instead.
func (a *Address) localLinks(response *http.Response, caller reach) {
	answer := response.Header
	// a file, which may be JSON with such a link in it, has to arrive as it is
	if response.StatusCode == http.StatusPartialContent || answer.Get("Content-Disposition") != "" {
		return
	}
	body := a.linkBody(response.Body, answer, caller, false)
	if body == nil {
		return
	}
	// the answer changes length, and a HEAD must not promise the old one
	answer.Del("Content-Length")
	response.ContentLength = -1
	if response.Request.Method != http.MethodHead {
		response.Body = body
	}
}

// What the program sends back gets the upstream's address again, wherever it stands: a link it
// read in one answer and saves with the next request, alone or inside a text, must not reach the
// service with the caller's address in it.
func (a *Address) upstreamLinks(r *http.Request, caller reach) error {
	if r.Body == nil || r.Body == http.NoBody {
		return nil
	}
	body := a.linkBody(r.Body, r.Header, caller, true)
	if body == nil {
		return nil
	}
	// sent with its new length when it is small enough to hold: not every service takes a
	// body that comes without one
	held, err := io.ReadAll(io.LimitReader(body, replayLimit+1))
	if err != nil {
		return err
	}
	r.Header.Del("Content-Length")
	if len(held) <= replayLimit {
		r.Body = io.NopCloser(bytes.NewReader(held))
		r.ContentLength = int64(len(held))
		r.TransferEncoding = nil
	} else {
		r.Body = struct {
			io.Reader
			io.Closer
		}{io.MultiReader(bytes.NewReader(held), body), body}
		r.ContentLength = -1
	}
	return nil
}

func (a *Address) linkBody(source io.ReadCloser, header http.Header, caller reach, toUpstream bool) *linkBody {
	from := a.upstream.Scheme + "://" + a.upstream.Host + a.basePath()
	to := caller.origin + caller.base
	if toUpstream {
		from, to = to, from
	} else {
		from, to = `"`+from, `"`+to
	}
	if strings.EqualFold(from, to) || header.Get("Content-Encoding") != "" ||
		!strings.HasPrefix(strings.ToLower(header.Get("Content-Type")), "application/json") {
		return nil
	}
	return &linkBody{source: source, from: []byte(strings.ToLower(from)), to: []byte(to), anywhere: toUpstream}
}

type linkBody struct {
	source   io.ReadCloser
	from, to []byte
	// in a text too, not only where a value starts with the address
	anywhere bool
	pending  []byte
	lowered  []byte
	ready    []byte
	last     byte
	err      error
}

func (l *linkBody) Read(into []byte) (int, error) {
	for len(l.ready) == 0 && l.err == nil {
		chunk := make([]byte, 32<<10)
		var n int
		n, l.err = l.source.Read(chunk)
		l.pending = append(l.pending, chunk[:n]...)
		for _, c := range chunk[:n] {
			if 'A' <= c && c <= 'Z' {
				c += 'a' - 'A'
			}
			l.lowered = append(l.lowered, c)
		}
		l.settle()
	}
	n := copy(into, l.ready)
	l.ready = l.ready[n:]
	if n == 0 {
		return 0, l.err
	}
	return n, nil
}

func (l *linkBody) settle() {
	for {
		at := bytes.Index(l.lowered, l.from)
		if at < 0 {
			// an end that may be the start of a link stays back until the rest of it has arrived
			held := 0
			for size := min(len(l.from)-1, len(l.lowered)); size > 0 && l.err == nil; size-- {
				if bytes.HasSuffix(l.lowered, l.from[:size]) {
					held = size
					break
				}
			}
			l.pass(len(l.pending)-held, nil)
			return
		}
		l.pass(at, nil)
		if len(l.pending) == len(l.from) && l.err == nil {
			return
		}
		if l.isLink() {
			l.pass(len(l.from), l.to)
		} else {
			l.pass(len(l.from), nil)
		}
	}
}

func (l *linkBody) isLink() bool {
	if len(l.pending) == len(l.from) {
		return false
	}
	next := l.pending[len(l.from)]
	if l.anywhere {
		// a link has a path. Without one, the text only names the address, and stays as written.
		return next == '/'
	}
	// not a quote that the text of a value holds, written \"
	return l.last != '\\' && strings.IndexByte(`/"?#`, next) >= 0
}

func (l *linkBody) pass(n int, instead []byte) {
	out := l.pending[:n]
	if instead != nil {
		out = instead
	}
	if len(out) > 0 {
		l.ready = append(l.ready, out...)
		l.last = out[len(out)-1]
	}
	l.pending, l.lowered = l.pending[n:], l.lowered[n:]
}

func (l *linkBody) Close() error {
	return l.source.Close()
}
