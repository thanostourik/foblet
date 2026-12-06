package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"

	"github.com/andygrunwald/go-jira"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/forward"
)

const (
	redirectLimit = 10
	// the service may log in to Jira first, which it gives 30 seconds
	answerTimeout = 2 * time.Minute
)

func jiraHTTPClient(address *url.URL) *http.Client {
	socket := &http.Transport{
		ResponseHeaderTimeout: answerTimeout,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var dialer net.Dialer
			conn, err := dialer.DialContext(ctx, "unix", config.APISocket)
			if err != nil {
				return nil, fmt.Errorf("could not reach the foblet service: %w", err)
			}
			return conn, nil
		},
	}
	direct := http.DefaultTransport.(*http.Transport).Clone()
	direct.ResponseHeaderTimeout = answerTimeout
	transport := roundTripper(func(r *http.Request) (*http.Response, error) {
		if r.URL.Scheme != "https" {
			return nil, fmt.Errorf("foblet sends Jira requests only over https, not to %s", r.URL.Redacted())
		}
		send := direct.RoundTrip
		if forward.Covers(address, r.URL.Host, r.URL.EscapedPath()) {
			r = r.Clone(r.Context())
			r.URL.Scheme = "http"
			r.Header.Set("Foblet-Login", "jira")
			r.Header.Set("Foblet-Address", address.String())
			send = socket.RoundTrip
		}
		response, err := send(r)
		if err != nil || (response.StatusCode >= 200 && response.StatusCode <= 299) {
			return response, err
		}
		defer response.Body.Close()
		data, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
		if err != nil {
			return nil, err
		}
		response.Body = &keptBody{Reader: bytes.NewReader(data), data: data}
		return response, nil
	})
	return &http.Client{
		Transport: transport,
		CheckRedirect: func(next *http.Request, via []*http.Request) error {
			if via[0].Method != http.MethodGet || (via[0].Body != nil && via[0].Body != http.NoBody) {
				return http.ErrUseLastResponse
			}
			if len(via) >= redirectLimit {
				return fmt.Errorf("stopped after %d redirects", redirectLimit)
			}
			if next.URL.Scheme != "https" {
				return fmt.Errorf("refused a redirect from https to %s", next.URL.Redacted())
			}
			return nil
		},
	}
}

type roundTripper func(*http.Request) (*http.Response, error)

func (f roundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

// keptBody keeps an error answer readable after go-jira has read it, so that one place can explain
// every failure.
type keptBody struct {
	*bytes.Reader
	data []byte
}

func (*keptBody) Close() error { return nil }

func jiraFailure(response *jira.Response, err error) error {
	if response != nil {
		if kept, ok := response.Body.(*keptBody); ok {
			return answerError(response.Status, kept.data)
		}
		if err == nil {
			return fmt.Errorf("Jira answered %s", response.Status)
		}
	}
	var urlErr *url.Error
	if errors.As(err, &urlErr) {
		return urlErr.Err
	}
	return err
}

func answerError(status string, body []byte) error {
	text := strings.TrimSpace(string(body))
	if own, ok := strings.CutPrefix(text, "foblet: "); ok {
		return errors.New(own)
	}
	var answer struct {
		ErrorMessages []string          `json:"errorMessages"`
		Errors        map[string]string `json:"errors"`
	}
	var parts []string
	if json.Unmarshal(body, &answer) == nil {
		parts = append(parts, answer.ErrorMessages...)
		for _, field := range slices.Sorted(maps.Keys(answer.Errors)) {
			parts = append(parts, field+": "+answer.Errors[field])
		}
	}
	if len(parts) == 0 {
		return fmt.Errorf("Jira answered %s", status)
	}
	return fmt.Errorf("Jira answered %s: %s", status, strings.Join(parts, "; "))
}
