package source

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"sync"
	"time"

	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/source/bitwarden"
	"github.com/thanostourik/foblet/internal/source/command"
	"github.com/thanostourik/foblet/internal/source/passbolt"
)

const (
	refreshEvery    = time.Minute
	retryEvery      = 5 * time.Second
	firstAnswerWait = 30 * time.Second
)

type Fetcher interface {
	Fetch(ctx context.Context) (items []entry.Item, unreadable int, err error)
}

type kind struct {
	name string
	open func(saved []byte) (fetcher Fetcher, where string, err error)
}

var kinds = map[string]kind{
	"passbolt":  {name: "Passbolt", open: func(saved []byte) (Fetcher, string, error) { return passbolt.Open(saved) }},
	"bitwarden": {name: "Bitwarden", open: func(saved []byte) (Fetcher, string, error) { return bitwarden.Open(saved) }},
	"command":   {name: "the source program", open: func(saved []byte) (Fetcher, string, error) { return command.Open(saved) }},
}

type Status struct {
	Kind       string
	Where      string
	Entries    int
	Unreadable int
	Refreshed  time.Time
	Error      string
	Tried      time.Time
}

type Source struct {
	Kind  string
	Name  string
	where string

	fetcher Fetcher

	started time.Time
	ready   chan struct{}

	refreshing   chan struct{}
	attempted    chan struct{}
	firstAttempt sync.Once

	mu         sync.RWMutex
	items      []entry.Item
	unreadable int
	refreshed  time.Time
	tried      time.Time
	err        error
}

func Open(saved []byte) (*Source, error) {
	var head struct {
		Type string `json:"type"`
	}
	if err := json.Unmarshal(saved, &head); err != nil {
		return nil, fmt.Errorf("the source saved in the store: %w", err)
	}
	found, ok := kinds[head.Type]
	if !ok {
		return nil, fmt.Errorf("the store has a source of type %q, which this version of foblet does not know", head.Type)
	}
	fetcher, where, err := found.open(saved)
	if err != nil {
		return nil, fmt.Errorf("the source saved in the store (%s): %w", found.name, err)
	}
	return &Source{Kind: head.Type, Name: found.name, where: where, fetcher: fetcher, started: time.Now(),
		ready: make(chan struct{}), refreshing: make(chan struct{}, 1), attempted: make(chan struct{})}, nil
}

func (s *Source) Run(ctx context.Context) {
	for {
		wait := refreshEvery
		if err := s.Refresh(ctx); err != nil && !refused(err) && s.Status().Refreshed.IsZero() && time.Since(s.started) < refreshEvery {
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
	items, unreadable, err := s.fetcher.Fetch(ctx)
	// a caller that gave up says nothing about the source
	if err != nil && caller.Err() != nil {
		return err
	}
	sort.Slice(items, func(a, b int) bool { return items[a].Name < items[b].Name })

	s.mu.Lock()
	defer s.mu.Unlock()
	// runs before the unlock above: whoever waits for the first attempt then finds its result
	defer s.firstAttempt.Do(func() { close(s.attempted) })
	s.err = err
	s.tried = time.Now()
	// The source answered and refused the account: what was fetched with it goes too. When the
	// source cannot be reached, it stays.
	if refused(err) {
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

func refused(err error) bool {
	var refusal interface{ Refused() bool }
	return errors.As(err, &refusal) && refusal.Refused()
}

func (s *Source) notYet() error {
	return fmt.Errorf("%s has not answered yet", s.Name)
}

func (s *Source) Find(ctx context.Context, key string) (entry.Entry, bool, error) {
	// at boot the first program that needs a credential can come before the source's first answer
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
		return entry.Entry{}, false, s.notYet()
	}
	want := entry.Normalize(key)
	var found []entry.Item
	for _, item := range s.items {
		if matches(item, want, entry.IsAddress(key)) {
			found = append(found, item)
		}
	}
	switch len(found) {
	case 0:
		return entry.Entry{}, false, nil
	case 1:
		return found[0].Entry, true, nil
	}
	return entry.Entry{}, false, fmt.Errorf("%s has %d items for %q: keep one, or save the one to use with \"foblet set\"", s.Name, len(found), key)
}

func matches(item entry.Item, want string, address bool) bool {
	if !address {
		return entry.Normalize(item.Name) == want
	}
	for _, uri := range item.URIs {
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
	status := Status{Kind: s.Kind, Where: s.where, Entries: len(s.items), Unreadable: s.unreadable, Refreshed: s.refreshed, Tried: s.tried}
	switch {
	case s.err != nil:
		status.Error = s.err.Error()
	case s.refreshed.IsZero():
		status.Error = s.notYet().Error()
	}
	return status
}
