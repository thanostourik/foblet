package forward

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
)

var hopByHop = []string{"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade"}

func Sender() Send {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	return func(r *http.Request) (*http.Response, error) {
		response, err := transport.RoundTrip(r)
		if err != nil {
			return nil, fmt.Errorf("could not reach %s: %w", r.URL.Host, err)
		}
		return response, nil
	}
}

func Exchange(out *http.Request, login Login, send Send, secrets ...string) (*http.Response, error) {
	// checked for every kind of login: Jira takes the basic one too
	if changesJira(out, "pat", "tokens") {
		return nil, errNewToken
	}
	var response *http.Response
	var err error
	if login == nil {
		response, err = send(out)
	} else {
		var own []string
		response, own, err = login.RoundTrip(out, send)
		secrets = append(secrets, own...)
	}
	if err != nil {
		return nil, HideInError(err, secrets...)
	}
	// a switched protocol would hand the caller the connection itself, where nothing blanks the login
	if response.StatusCode == http.StatusSwitchingProtocols {
		response.Body.Close()
		return nil, errors.New("the service switched protocols, which is not forwarded")
	}
	if response.StatusCode == http.StatusPartialContent {
		response.Body.Close()
		return nil, errors.New("the service got the request, but sent only a part of its answer, and foblet cannot blank the login out of a part")
	}
	encoding := strings.Join(response.Header.Values("Content-Encoding"), ",")
	if encoding != "" && !strings.EqualFold(encoding, "identity") {
		response.Body.Close()
		return nil, errors.New("the service got the request, but compressed its answer, and foblet cannot blank the login out of that")
	}
	HideSecrets(response, secrets...)
	return response, nil
}

func Forward(w http.ResponseWriter, r *http.Request, target *url.URL, exchange Send) {
	response, err := exchange(outgoing(r, target))
	if err != nil {
		http.Error(w, "foblet: "+err.Error(), http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	relay(w, response)
}

func outgoing(r *http.Request, target *url.URL) *http.Request {
	body := r.Body
	// the transport closes the body when it cannot reach the service, and closing the caller's
	// body waits for the data a caller holds back until it is told 100 Continue
	if body != nil && body != http.NoBody {
		kept := &keptOpen{source: body}
		// the transport's writer can outlive the handler, and must not read the body after it
		context.AfterFunc(r.Context(), func() { kept.done.Store(true) })
		body = kept
	}
	// the transport waits for the service's 100 Continue only on a request of HTTP/1.1 or later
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
	// whole answers: a login cut in two by a range is in neither part, so it would not be blanked.
	// Apache also takes a range from Request-Range
	for _, name := range []string{"Range", "Request-Range", "If-Range"} {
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

// relay passes the answer on as it arrives. Its trailers and the 1xx answers before it are not
// passed on: nothing blanks the login out of them.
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
