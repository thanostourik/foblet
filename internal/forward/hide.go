package forward

import (
	"bytes"
	"encoding/base64"
	"errors"
	"io"
	"net/http"
)

// a shorter secret could also be ordinary data, such as a few bytes of a git pack
const shortestHidden = 8

func hidden(secrets []string) [][]byte {
	var hidden [][]byte
	for _, secret := range secrets {
		if len(secret) >= shortestHidden {
			hidden = append(hidden, []byte(secret))
		}
	}
	return hidden
}

// HideInError blanks the logins out of an error, which can quote what the service sent.
func HideInError(err error, secrets ...string) error {
	return hiddenError{err: err, secrets: hidden(secrets)}
}

type hiddenError struct {
	err     error
	secrets [][]byte
}

func (h hiddenError) Error() string { return string(blank([]byte(h.err.Error()), h.secrets)) }

func (h hiddenError) Unwrap() error { return h.err }

func HideSecrets(response *http.Response, secrets ...string) error {
	// a switched protocol would hand the caller the connection itself, where nothing blanks the login
	if response.StatusCode == http.StatusSwitchingProtocols {
		response.Body.Close()
		return errors.New("the service switched protocols, which is not forwarded")
	}
	hidden := hidden(secrets)
	if len(hidden) == 0 {
		return nil
	}
	for _, values := range response.Header {
		for i, value := range values {
			values[i] = string(blank([]byte(value), hidden))
		}
	}
	response.Body = &hidingBody{source: response.Body, secrets: hidden}
	return nil
}

func BasicValue(username, secret string) string {
	return base64.StdEncoding.EncodeToString([]byte(username + ":" + secret))
}

func blank(data []byte, secrets [][]byte) []byte {
	for _, secret := range secrets {
		for at := 0; ; {
			found := bytes.Index(data[at:], secret)
			if found < 0 {
				break
			}
			// the same length, so the answer's Content-Length stays right
			for i := range secret {
				data[at+found+i] = 'x'
			}
			at += found + len(secret)
		}
	}
	return data
}

type hidingBody struct {
	source  io.ReadCloser
	secrets [][]byte
	pending []byte
	err     error
}

func (h *hidingBody) Read(into []byte) (int, error) {
	for h.ready() == 0 && h.err == nil {
		chunk := make([]byte, 32<<10)
		var n int
		n, h.err = h.source.Read(chunk)
		h.pending = blank(append(h.pending, chunk[:n]...), h.secrets)
	}
	n := copy(into, h.pending[:h.ready()])
	h.pending = h.pending[n:]
	if n > 0 {
		return n, nil
	}
	// a read error can quote what the service sent, such as a broken trailer line
	if h.err != io.EOF {
		return 0, hiddenError{err: h.err, secrets: h.secrets}
	}
	return 0, h.err
}

func (h *hidingBody) ready() int {
	if h.err != nil {
		return len(h.pending)
	}
	// an end that may be the start of a secret stays back until the rest of it has arrived
	held := 0
	for _, secret := range h.secrets {
		for size := min(len(secret)-1, len(h.pending)); size > held; size-- {
			if bytes.HasSuffix(h.pending, secret[:size]) {
				held = size
				break
			}
		}
	}
	return len(h.pending) - held
}

func (h *hidingBody) Close() error {
	return h.source.Close()
}
