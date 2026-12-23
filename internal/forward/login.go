package forward

import (
	"net/http"
	"net/url"
	"strings"

	"github.com/thanostourik/foblet/internal/entry"
)

type Send func(*http.Request) (*http.Response, error)

// A Login adds a service's own login to the requests for one address. Each address gets one Login
// for as long as the service runs, so a Login can keep a session. send adds the front login, if
// the host has one, and sends the request without changing it: a Login that logs in first sends its
// login with it too. The secrets it returns are blanked out of the answer.
type Login interface {
	RoundTrip(r *http.Request, send Send) (response *http.Response, secrets []string, err error)
}

// A Kind is one way of logging in. A front login takes the Authorization header, so a Kind that
// needs that header for an address cannot be used there behind one.
type Kind struct {
	New               func(address string, lookup entry.Lookup) Login
	UsesAuthorization func(address *url.URL) bool
}

var (
	Basic = Kind{UsesAuthorization: always, New: func(address string, lookup entry.Lookup) Login {
		return &tokenLogin{address: address, lookup: lookup}
	}}
	Bearer = Kind{UsesAuthorization: always, New: func(address string, lookup entry.Lookup) Login {
		return &tokenLogin{address: address, lookup: lookup, bearer: true}
	}}
)

func always(*url.URL) bool { return true }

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
		// a header value is sent without the spaces around it, and only what was sent can be blanked
		token := strings.TrimSpace(found.Secret)
		secrets = []string{token}
		r.Header.Set("Authorization", "Bearer "+token)
	} else {
		r.SetBasicAuth(found.Username, found.Secret)
		secrets = append(secrets, BasicValue(found.Username, found.Secret))
	}
	response, err := send(r)
	return response, secrets, err
}
