package api

import (
	"net/http"
	"strings"

	"github.com/thanostourik/foblet/internal/entry"
)

type Send func(*http.Request) (*http.Response, error)

// A Login adds a service's own login to the requests for one address. Each address gets one Login
// for as long as the service runs, so a Login can keep a session. send adds the front login, if
// the host has one, and sends the request: a Login that logs in first sends its login with it too.
// The secrets it returns are blanked out of the answer.
type Login interface {
	RoundTrip(r *http.Request, send Send) (response *http.Response, secrets []string, err error)
}

type NewLogin func(address string, lookup entry.Lookup) Login

func Basic(address string, lookup entry.Lookup) Login {
	return &tokenLogin{address: address, lookup: lookup}
}

func Bearer(address string, lookup entry.Lookup) Login {
	return &tokenLogin{address: address, lookup: lookup, bearer: true}
}

type tokenLogin struct {
	address string
	lookup  entry.Lookup
	bearer  bool
}

func (l *tokenLogin) RoundTrip(r *http.Request, send Send) (*http.Response, []string, error) {
	found, _, err := l.lookup(r.Context(), l.address)
	if err != nil {
		return nil, nil, err
	}
	secrets := []string{found.Secret}
	if l.bearer {
		r.Header.Set("Authorization", "Bearer "+found.Secret)
	} else {
		r.SetBasicAuth(found.Username, found.Secret)
		secrets = append(secrets, BasicValue(found.Username, found.Secret))
	}
	response, err := send(r)
	return response, secrets, err
}

// PathSegments reads a path the way the most forgiving servers do: Tomcat drops what follows a ";"
// in a segment and ignores empty segments, and some take "\" as "/".
func PathSegments(path string) []string {
	var segments []string
	for _, segment := range strings.Split(strings.ReplaceAll(path, "\\", "/"), "/") {
		segment, _, _ = strings.Cut(segment, ";")
		if segment != "" && segment != "." {
			segments = append(segments, segment)
		}
	}
	return segments
}
