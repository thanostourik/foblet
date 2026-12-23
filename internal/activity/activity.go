package activity

import (
	"log/slog"
	"net/http"
	"net/url"
	"regexp"
	"strings"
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
			attributes[i] = text[:longestValue] + "..."
		}
	}
	// slog quotes a value with a space, a line break or a control character in it
	slog.Info("used", attributes...)
}

func Request(sent *http.Request, response *http.Response, err error, attributes ...any) {
	var status any = "failed"
	if err == nil {
		status = response.StatusCode
	}
	Used(append(attributes, "method", sent.Method, "url", withoutSecrets(sent.URL), "status", status)...)
}

func withoutSecrets(address *url.URL) string {
	path := escapeOrLongRun.ReplaceAllStringFunc(address.EscapedPath(), func(run string) string {
		if len(run) < shortestToken || !strings.ContainsAny(run, "0123456789") {
			return run
		}
		return run[:tokenStart] + "..."
	})
	return address.Scheme + "://" + address.Host + path
}
