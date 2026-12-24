package activity

import (
	"log/slog"
	"net/http"
	"net/url"
	"regexp"
	"strings"

	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/forward"
)

// the journal splits a line at 48 KB, and a caller could write what the next line starts with
const longestValue = 1000

const (
	shortestToken = 20
	tokenStart    = 7
)

// a percent escape is matched on its own, so that its digits do not count as part of a token
var escapeOrLongRun = regexp.MustCompile(`%[0-9A-Fa-f]{2}|[A-Za-z0-9]{20,}`)

func Used(attributes ...any) {
	for i, attribute := range attributes {
		if text, ok := attribute.(string); ok && len(text) > longestValue {
			attributes[i] = text[:longestValue/2] + "..." + text[len(text)-longestValue/2:]
		}
	}
	// slog quotes a value with a space, a line break or a control character in it
	slog.Info("used", attributes...)
}

func Exchange(out *http.Request, send forward.Send, exchange func(forward.Send) (*http.Response, error), attributes ...any) (*http.Response, error) {
	used := false
	response, err := exchange(func(r *http.Request) (*http.Response, error) {
		used = true
		return send(r)
	})
	if !used {
		return response, err
	}
	attributes = append(attributes, "method", out.Method, "url", withoutSecrets(out.URL))
	if err != nil {
		Used(append(attributes, "status", "failed", "error", shortenTokens(err.Error()))...)
		return response, err
	}
	Used(append(attributes, "status", response.StatusCode)...)
	return response, nil
}

func EntryKey(key string) string {
	key = entry.Normalize(key)
	if !entry.IsAddress(key) {
		return key
	}
	address, err := url.Parse(key)
	if err != nil {
		return "an address that cannot be read"
	}
	return withoutSecrets(address)
}

func withoutSecrets(address *url.URL) string {
	return address.Scheme + "://" + strings.ToLower(address.Host) + shortenTokens(address.EscapedPath())
}

func shortenTokens(text string) string {
	return escapeOrLongRun.ReplaceAllStringFunc(text, func(run string) string {
		if len(run) < shortestToken || !strings.ContainsAny(run, "0123456789") {
			return run
		}
		return run[:tokenStart] + "..."
	})
}
