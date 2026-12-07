package forward

import (
	"context"
	"errors"
	"io"
	"log"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
)

var hopByHop = []string{"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade"}

func Outgoing(r *http.Request, target *url.URL) *http.Request {
	body := r.Body
	// the transport closes the body when it cannot reach the service, and closing the caller's
	// body waits for the data a caller holds back until it is told 100 Continue
	if body != nil && body != http.NoBody {
		kept := &keptOpen{source: body}
		// the transport's writer can outlive the handler, and must not read the body after it
		context.AfterFunc(r.Context(), func() { kept.done.Store(true) })
		body = kept
	}
	return (&http.Request{Method: r.Method, URL: target, Header: outgoingHeader(r.Header), Body: body,
		ContentLength: r.ContentLength, ProtoMajor: r.ProtoMajor, ProtoMinor: r.ProtoMinor}).WithContext(r.Context())
}

type keptOpen struct {
	source io.Reader
	done   atomic.Bool
}

func (k *keptOpen) Read(into []byte) (int, error) {
	if k.done.Load() {
		return 0, http.ErrBodyReadAfterClose
	}
	return k.source.Read(into)
}

func (*keptOpen) Close() error { return nil }

func outgoingHeader(in http.Header) http.Header {
	out := in.Clone()
	dropHopByHop(out)
	for name := range out {
		if strings.HasPrefix(name, "Foblet-") {
			delete(out, name)
		}
	}
	for _, name := range []string{"Authorization", "Cookie", "Forwarded", "X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto"} {
		out.Del(name)
	}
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

// Relay passes the answer on as it arrives. Its trailers and the 1xx answers before it are not
// passed on: nothing blanks the login out of them.
func Relay(w http.ResponseWriter, response *http.Response) {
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
	flusher.Flush()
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
			log.Printf("the answer of %s was cut short: %v", response.Request.URL.Host, err)
			// the status is already sent: an answer cut short must not look complete to the caller
			panic(http.ErrAbortHandler)
		}
	}
}
