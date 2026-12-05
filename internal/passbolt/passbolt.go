package passbolt

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"slices"
	"sort"
	"sync"
	"time"

	"github.com/passbolt/go-passbolt/api"
	"github.com/passbolt/go-passbolt/helper"

	"github.com/thanostourik/foblet/internal/entry"
)

const (
	refreshEvery    = time.Minute
	retryEvery      = 5 * time.Second
	firstAnswerWait = 30 * time.Second
)

var notYet = errors.New("Passbolt has not answered yet")

type Connection struct {
	URL        string
	Key        string
	Passphrase string
}

type Item struct {
	Name string
	URIs []string
	entry.Entry
}

type Status struct {
	URL        string
	Entries    int
	Unreadable int
	Refreshed  time.Time
	Error      string
}

type Source struct {
	Connection Connection

	started time.Time
	ready   chan struct{}

	refreshing   chan struct{}
	attempted    chan struct{}
	firstAttempt sync.Once

	mu         sync.RWMutex
	client     *api.Client
	items      []Item
	unreadable int
	refreshed  time.Time
	err        error
}

func New(connection Connection) *Source {
	return &Source{Connection: connection, started: time.Now(), ready: make(chan struct{}), refreshing: make(chan struct{}, 1), attempted: make(chan struct{})}
}

func (s *Source) Run(ctx context.Context) {
	for {
		wait := refreshEvery
		if err := s.Refresh(ctx); err != nil && s.Status().Refreshed.IsZero() {
			wait = retryEvery
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
	}
}

func (s *Source) Attempted() bool {
	select {
	case <-s.attempted:
		return true
	default:
		return false
	}
}

func (s *Source) WaitFirstAttempt(ctx context.Context, atMost time.Duration) {
	select {
	case <-s.attempted:
	case <-ctx.Done():
	case <-time.After(atMost):
	}
}

func (s *Source) Refresh(caller context.Context) error {
	select {
	case s.refreshing <- struct{}{}:
		defer func() { <-s.refreshing }()
	case <-caller.Done():
		return caller.Err()
	}
	ctx, cancel := context.WithTimeout(caller, time.Minute)
	defer cancel()
	s.mu.RLock()
	client := s.client
	s.mu.RUnlock()
	client, items, unreadable, err := fetch(ctx, client, s.Connection)
	// a caller that gave up says nothing about Passbolt
	if err != nil && caller.Err() != nil {
		return err
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	// runs before the unlock above: whoever waits for the first attempt then finds its result
	defer s.firstAttempt.Do(func() { close(s.attempted) })
	s.client = client
	s.err = err
	// Passbolt answered and refused the account: what was fetched with it goes too. When
	// Passbolt cannot be reached, it stays.
	if errors.As(err, new(refusedError)) {
		s.items, s.unreadable = nil, 0
	}
	if err != nil {
		return err
	}
	if s.refreshed.IsZero() {
		close(s.ready)
	}
	s.items = items
	s.unreadable = unreadable
	s.refreshed = time.Now()
	return nil
}

func fetch(ctx context.Context, client *api.Client, connection Connection) (*api.Client, []Item, int, error) {
	if client == nil || !client.CheckSession(ctx) {
		var err error
		client, err = api.NewClient(&http.Client{Timeout: 30 * time.Second}, "foblet", connection.URL, connection.Key, connection.Passphrase)
		if err != nil {
			return nil, nil, 0, fmt.Errorf("the saved Passbolt key or passphrase is not usable: %w", err)
		}
		if err := client.Login(ctx); err != nil {
			err = fmt.Errorf("Passbolt login at %s failed: %w", connection.URL, err)
			// 400 is what Passbolt 5.18 answers for the key of a deleted account
			if errors.Is(err, api.ErrEmptyAuthToken) || answered(err, http.StatusBadRequest, http.StatusUnauthorized, http.StatusForbidden, http.StatusNotFound) {
				err = refusedError{err}
			}
			return nil, nil, 0, err
		}
	}
	resources, err := client.GetResources(ctx, &api.GetResourcesOptions{ContainSecret: true})
	if err != nil {
		err = fmt.Errorf("fetching from Passbolt at %s failed: %w", connection.URL, err)
		if answered(err, http.StatusUnauthorized, http.StatusForbidden) {
			err = refusedError{err}
		}
		// a new client next time, in case this one's session or caches are what failed
		return nil, nil, 0, err
	}
	unreadable := 0
	items := make([]Item, 0, len(resources))
	for _, resource := range resources {
		if len(resource.Secrets) == 0 {
			continue
		}
		resourceType, err := client.GetResourceTypeCached(ctx, resource.ResourceTypeID)
		if err != nil {
			return nil, nil, 0, fmt.Errorf("fetching from Passbolt at %s failed: %w", connection.URL, err)
		}
		_, metadata, secret, err := helper.GetResourceFieldMaps(client, resource, resource.Secrets[0], *resourceType, true)
		if err != nil {
			log.Printf("passbolt: item %s is left out, it cannot be read: %v", resource.ID, err)
			unreadable++
			continue
		}
		item := Item{Name: helper.GetStringField(metadata, "name")}
		item.Username = helper.GetStringField(metadata, "username")
		item.Secret = helper.GetStringField(secret, "password")
		item.Note = helper.GetStringField(secret, "description")
		if uris, ok := metadata["uris"].([]any); ok {
			for _, uri := range uris {
				if text, ok := uri.(string); ok && text != "" {
					item.URIs = append(item.URIs, text)
				}
			}
		} else if uri := helper.GetStringField(metadata, "uri"); uri != "" {
			item.URIs = []string{uri}
		}
		items = append(items, item)
	}
	sort.Slice(items, func(a, b int) bool { return items[a].Name < items[b].Name })
	return client, items, unreadable, nil
}

type refusedError struct{ error }

func answered(err error, codes ...int) bool {
	var answer *api.APIError
	return errors.As(err, &answer) && slices.Contains(codes, answer.StatusCode)
}

func (s *Source) Find(ctx context.Context, key string) (entry.Entry, bool, error) {
	// at boot the first program that needs a credential can come before Passbolt's first answer
	select {
	case <-s.ready:
	case <-ctx.Done():
	case <-time.After(time.Until(s.started.Add(firstAnswerWait))):
	}
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.refreshed.IsZero() {
		if s.err != nil {
			return entry.Entry{}, false, s.err
		}
		return entry.Entry{}, false, notYet
	}
	want := entry.Normalize(key)
	var matches []Item
	for _, item := range s.items {
		if item.matches(want, entry.IsAddress(key)) {
			matches = append(matches, item)
		}
	}
	switch len(matches) {
	case 0:
		return entry.Entry{}, false, nil
	case 1:
		return matches[0].Entry, true, nil
	}
	return entry.Entry{}, false, fmt.Errorf("Passbolt has %d items for %q: keep one, or save the one to use with \"foblet set\"", len(matches), key)
}

func (i Item) matches(want string, address bool) bool {
	if !address {
		return entry.Normalize(i.Name) == want
	}
	for _, uri := range i.URIs {
		if entry.Normalize(uri) == want {
			return true
		}
	}
	return false
}

type Listing struct {
	Name string
	URIs []string
}

func (s *Source) List() []Listing {
	s.mu.RLock()
	defer s.mu.RUnlock()
	listings := make([]Listing, 0, len(s.items))
	for _, item := range s.items {
		listings = append(listings, Listing{Name: item.Name, URIs: item.URIs})
	}
	return listings
}

func (s *Source) Status() Status {
	s.mu.RLock()
	defer s.mu.RUnlock()
	status := Status{URL: s.Connection.URL, Entries: len(s.items), Unreadable: s.unreadable, Refreshed: s.refreshed}
	switch {
	case s.err != nil:
		status.Error = s.err.Error()
	case s.refreshed.IsZero():
		status.Error = notYet.Error()
	}
	return status
}
