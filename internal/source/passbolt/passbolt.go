package passbolt

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"slices"
	"time"

	"github.com/passbolt/go-passbolt/api"
	"github.com/passbolt/go-passbolt/helper"

	"github.com/thanostourik/foblet/internal/entry"
)

type Connection struct {
	Type       string `json:"type"`
	URL        string `json:"url"`
	Key        string `json:"key"`
	Passphrase string `json:"passphrase"`
}

type Fetcher struct {
	connection Connection
	client     *api.Client
	kept       map[[sha256.Size]byte]entry.Item
}

func Open(saved []byte) (*Fetcher, string, error) {
	var connection Connection
	if err := json.Unmarshal(saved, &connection); err != nil {
		return nil, "", err
	}
	return &Fetcher{connection: connection}, connection.URL, nil
}

func (f *Fetcher) Fetch(ctx context.Context) ([]entry.Item, int, error) {
	items, unreadable, err := f.fetch(ctx)
	// a new client next time, in case this one's session or caches are what failed; a fetch cut short says nothing about it
	if err != nil && ctx.Err() == nil {
		f.client = nil
	}
	if errors.As(err, new(refusedError)) {
		f.kept = nil
	}
	return items, unreadable, err
}

func (f *Fetcher) fetch(ctx context.Context) ([]entry.Item, int, error) {
	if f.client != nil && f.client.CheckSession(ctx) {
		// the client would otherwise use the shared keys of its login until its session ends
		f.client.ClearMetadataKeysCache()
	} else {
		client, err := api.NewClient(&http.Client{Timeout: 30 * time.Second}, "foblet", f.connection.URL, f.connection.Key, f.connection.Passphrase)
		if err != nil {
			return nil, 0, fmt.Errorf("the saved Passbolt key or passphrase is not usable: %w", err)
		}
		if err := client.Login(ctx); err != nil {
			err = fmt.Errorf("Passbolt login at %s failed: %w", f.connection.URL, err)
			// 400 is what Passbolt 5.18 answers for the key of a deleted account
			if errors.Is(err, api.ErrEmptyAuthToken) || answered(err, http.StatusBadRequest, http.StatusUnauthorized, http.StatusForbidden, http.StatusNotFound) {
				err = refusedError{err}
			}
			return nil, 0, err
		}
		f.client = client
	}
	resources, err := f.client.GetResources(ctx, &api.GetResourcesOptions{ContainSecret: true})
	if err != nil {
		return nil, 0, f.failed(err)
	}
	unreadable := 0
	items := make([]entry.Item, 0, len(resources))
	kept := make(map[[sha256.Size]byte]entry.Item, len(resources))
	for _, resource := range resources {
		if len(resource.Secrets) == 0 {
			continue
		}
		received, err := json.Marshal(resource)
		if err != nil {
			return nil, 0, err
		}
		sum := sha256.Sum256(received)
		item, ok := f.kept[sum]
		if !ok {
			resourceType, err := f.client.GetResourceTypeCached(ctx, resource.ResourceTypeID)
			if err != nil {
				return nil, 0, f.failed(err)
			}
			if resource.MetadataKeyType == api.MetadataKeyTypeSharedKey {
				// not a failure when nothing was read yet: the items that need no shared key are better than none
				if _, err := f.client.GetMetadataKeysCached(ctx); err != nil && f.kept != nil {
					return nil, 0, f.failed(err)
				}
			}
			if item, err = read(f.client, resource, *resourceType); err != nil {
				log.Printf("passbolt: item %s is left out, it cannot be read: %v", resource.ID, err)
				unreadable++
				continue
			}
		}
		kept[sum] = item
		items = append(items, item)
	}
	f.kept = kept
	return items, unreadable, nil
}

func (f *Fetcher) failed(err error) error {
	err = fmt.Errorf("fetching from Passbolt at %s failed: %w", f.connection.URL, err)
	if answered(err, http.StatusUnauthorized, http.StatusForbidden) {
		return refusedError{err}
	}
	return err
}

func read(client *api.Client, resource api.Resource, resourceType api.ResourceType) (entry.Item, error) {
	_, metadata, secret, err := helper.GetResourceFieldMaps(client, resource, resource.Secrets[0], resourceType, true)
	if err != nil {
		return entry.Item{}, err
	}
	item := entry.Item{Name: helper.GetStringField(metadata, "name")}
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
	return item, nil
}

type refusedError struct{ error }

func (refusedError) Refused() bool { return true }

func answered(err error, codes ...int) bool {
	var answer *api.APIError
	return errors.As(err, &answer) && slices.Contains(codes, answer.StatusCode)
}
