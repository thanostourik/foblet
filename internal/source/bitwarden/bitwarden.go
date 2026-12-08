package bitwarden

import (
	"context"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/thanostourik/foblet/internal/entry"
)

const (
	linuxCLI = "25"
	// the server leaves SSH key items out of the sync for clients older than 2024.12.0
	clientVersion = "2025.1.0"
)

type Settings struct {
	Type         string `json:"type"`
	URL          string `json:"url"`
	ClientID     string `json:"client_id"`
	ClientSecret string `json:"client_secret"`
	Password     string `json:"password"`
	Device       string `json:"device"`
}

type Fetcher struct {
	settings Settings
	identity string
	api      string
	client   *http.Client

	token   string
	expires time.Time
	kdf     kdf
	salt    string
	master  []byte
}

func Open(saved []byte) (*Fetcher, string, error) {
	var settings Settings
	if err := json.Unmarshal(saved, &settings); err != nil {
		return nil, "", err
	}
	identity, api := endpoints(settings.URL)
	client := &http.Client{Timeout: 30 * time.Second, CheckRedirect: keepEncrypted}
	return &Fetcher{settings: settings, identity: identity, api: api, client: client}, settings.URL, nil
}

func Encrypted(address string) bool {
	parsed, err := url.Parse(address)
	if err != nil {
		return false
	}
	switch parsed.Scheme {
	case "https":
		return parsed.Host != ""
	case "http":
		host := parsed.Hostname()
		return host == "localhost" || net.ParseIP(host).IsLoopback()
	}
	return false
}

func WebVault(address string) string {
	if parsed, err := url.Parse(address); err == nil {
		parsed.RawQuery, parsed.Fragment, parsed.RawFragment = "", "", ""
		address = parsed.String()
	}
	return strings.TrimRight(address, "/")
}

func keepEncrypted(next *http.Request, via []*http.Request) error {
	if next.URL.Scheme != via[0].URL.Scheme || !Encrypted(next.URL.String()) {
		return fmt.Errorf("the server redirected to %s, which would send the API key over %s", next.URL.Redacted(), next.URL.Scheme)
	}
	if len(via) >= 10 {
		return errors.New("stopped after 10 redirects")
	}
	return nil
}

func endpoints(address string) (identity, api string) {
	switch strings.ToLower(address) {
	case "https://vault.bitwarden.com":
		return "https://identity.bitwarden.com", "https://api.bitwarden.com"
	case "https://vault.bitwarden.eu":
		return "https://identity.bitwarden.eu", "https://api.bitwarden.eu"
	}
	return address + "/identity", address + "/api"
}

type answerError struct {
	status  int
	message string
}

func (e answerError) Error() string {
	if e.message == "" {
		return fmt.Sprintf("the server answered %d", e.status)
	}
	return fmt.Sprintf("the server answered %d: %s", e.status, e.message)
}

type refusedError struct{ error }

func (refusedError) Refused() bool { return true }

func (e refusedError) Unwrap() error { return e.error }

func (f *Fetcher) Fetch(ctx context.Context) ([]entry.Item, int, error) {
	loggedIn := false
	if f.token == "" || time.Until(f.expires) < time.Minute {
		if err := f.logIn(ctx); err != nil {
			return nil, 0, err
		}
		loggedIn = true
	}
	vault, err := f.sync(ctx)
	if unauthorized(err) && !loggedIn {
		if err := f.logIn(ctx); err != nil {
			return nil, 0, err
		}
		vault, err = f.sync(ctx)
	}
	if err != nil {
		err = fmt.Errorf("fetching from Bitwarden at %s failed: %w", f.settings.URL, err)
		if unauthorized(err) {
			return nil, 0, refusedError{err}
		}
		return nil, 0, err
	}
	return f.read(vault)
}

func unauthorized(err error) bool {
	var answer answerError
	return errors.As(err, &answer) && (answer.status == http.StatusUnauthorized || answer.status == http.StatusForbidden)
}

type tokenAnswer struct {
	AccessToken           string `json:"access_token"`
	ExpiresIn             int    `json:"expires_in"`
	Kdf                   int
	KdfIterations         int
	KdfMemory             *int
	KdfParallelism        *int
	UserDecryptionOptions *struct {
		MasterPasswordUnlock *struct {
			Kdf struct {
				KdfType     int
				Iterations  int
				Memory      *int
				Parallelism *int
			}
			Salt string
		}
	}
}

func (f *Fetcher) logIn(ctx context.Context) error {
	f.token, f.master = "", nil
	form := url.Values{
		"grant_type":       {"client_credentials"},
		"scope":            {"api"},
		"client_id":        {f.settings.ClientID},
		"client_secret":    {f.settings.ClientSecret},
		"deviceIdentifier": {f.settings.Device},
		"deviceName":       {"foblet"},
		"deviceType":       {linuxCLI},
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, f.identity+"/connect/token", strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	var answer tokenAnswer
	if err := f.send(request, &answer); err != nil {
		err = fmt.Errorf("Bitwarden login at %s failed: %w", f.settings.URL, err)
		var refusal answerError
		if errors.As(err, &refusal) && (refusal.status == http.StatusBadRequest || refusal.status == http.StatusUnauthorized) {
			return refusedError{err}
		}
		return err
	}
	if answer.AccessToken == "" {
		return fmt.Errorf("Bitwarden login at %s failed: the answer has no access token", f.settings.URL)
	}
	f.kdf = kdf{Type: answer.Kdf, Iterations: answer.KdfIterations, Memory: orZero(answer.KdfMemory), Parallelism: orZero(answer.KdfParallelism)}
	f.salt = ""
	if options := answer.UserDecryptionOptions; options != nil && options.MasterPasswordUnlock != nil {
		unlock := options.MasterPasswordUnlock
		f.kdf = kdf{Type: unlock.Kdf.KdfType, Iterations: unlock.Kdf.Iterations, Memory: orZero(unlock.Kdf.Memory), Parallelism: orZero(unlock.Kdf.Parallelism)}
		f.salt = unlock.Salt
	}
	f.token = answer.AccessToken
	f.expires = time.Now().Add(time.Duration(answer.ExpiresIn) * time.Second)
	return nil
}

func orZero(number *int) int {
	if number == nil {
		return 0
	}
	return *number
}

type vault struct {
	Profile struct {
		Email         string
		Key           string
		PrivateKey    string
		Organizations []struct {
			ID  string
			Key string
		}
	}
	Ciphers []item
}

type item struct {
	ID             string
	Type           int
	OrganizationID string
	Name           string
	Notes          string
	Key            string
	DeletedDate    string
	ArchivedDate   string
	Login          *struct {
		Username string
		Password string
		URIs     []struct {
			URI         string
			URIChecksum string
		}
	}
	SSHKey *struct{ PrivateKey string }
}

const (
	loginItem  = 1
	noteItem   = 2
	sshKeyItem = 5
)

func (f *Fetcher) sync(ctx context.Context) (*vault, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, f.api+"/sync?excludeDomains=true", nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("Authorization", "Bearer "+f.token)
	var answer vault
	return &answer, f.send(request, &answer)
}

func (f *Fetcher) send(request *http.Request, into any) error {
	request.Header.Set("Accept", "application/json")
	request.Header.Set("Device-Type", linuxCLI)
	request.Header.Set("Bitwarden-Client-Version", clientVersion)
	response, err := f.client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 64<<20))
	if err != nil {
		return err
	}
	if response.StatusCode != http.StatusOK {
		return answerError{status: response.StatusCode, message: errorMessage(body)}
	}
	if err := json.Unmarshal(body, into); err != nil {
		return fmt.Errorf("the answer is not what a Bitwarden server sends: %w", err)
	}
	return nil
}

func errorMessage(body []byte) string {
	var answer struct {
		Message     string
		Description string `json:"error_description"`
		ErrorModel  *struct{ Message string }
	}
	if json.Unmarshal(body, &answer) != nil {
		return ""
	}
	switch {
	case answer.ErrorModel != nil && answer.ErrorModel.Message != "":
		return answer.ErrorModel.Message
	case answer.Description != "":
		return answer.Description
	}
	return answer.Message
}

func (f *Fetcher) read(found *vault) ([]entry.Item, int, error) {
	if f.master == nil {
		salt := f.salt
		if salt == "" {
			salt = strings.ToLower(strings.TrimSpace(found.Profile.Email))
		}
		master, err := masterKey(f.settings.Password, salt, f.kdf)
		if err != nil {
			return nil, 0, err
		}
		f.master = master
	}
	unlock := key{encryption: f.master}
	if number, _, _ := encryptionType(found.Profile.Key); number != 0 {
		stretched, err := stretch(f.master)
		if err != nil {
			return nil, 0, err
		}
		unlock = stretched
	}
	raw, err := decrypt(found.Profile.Key, unlock)
	if errors.Is(err, errWrongKey) {
		return nil, 0, fmt.Errorf("the master password does not unlock the Bitwarden account at %s", f.settings.URL)
	}
	if err != nil {
		return nil, 0, fmt.Errorf("the Bitwarden account key cannot be read: %w", err)
	}
	account, err := symmetricKey(raw)
	if err != nil {
		return nil, 0, fmt.Errorf("the Bitwarden account key cannot be read: %w", err)
	}
	organizations := map[string]key{}
	if len(found.Profile.Organizations) > 0 {
		private, err := privateKey(found.Profile.PrivateKey, account)
		if err != nil {
			return nil, 0, fmt.Errorf("the Bitwarden account's private key cannot be read: %w", err)
		}
		for _, organization := range found.Profile.Organizations {
			if organizations[organization.ID], err = organizationKey(organization.Key, private); err != nil {
				log.Printf("bitwarden: the key of organization %s cannot be read, its items are left out: %v", organization.ID, err)
				delete(organizations, organization.ID)
			}
		}
	}

	items := []entry.Item{}
	unreadable := 0
	for _, found := range found.Ciphers {
		if found.DeletedDate != "" || found.ArchivedDate != "" || (found.Type != loginItem && found.Type != noteItem && found.Type != sshKeyItem) {
			continue
		}
		with := account
		if found.OrganizationID != "" {
			var ok bool
			if with, ok = organizations[found.OrganizationID]; !ok {
				log.Printf("bitwarden: item %s is left out, the key of its organization is missing", found.ID)
				unreadable++
				continue
			}
		}
		item, err := readItem(found, with)
		if err != nil {
			log.Printf("bitwarden: item %s is left out, it cannot be read: %v", found.ID, err)
			unreadable++
			continue
		}
		items = append(items, item)
	}
	return items, unreadable, nil
}

func uriChecksum(address string) string {
	sum := sha256.Sum256([]byte(address))
	return base64.StdEncoding.EncodeToString(sum[:])
}

func organizationKey(text string, with *rsa.PrivateKey) (key, error) {
	raw, err := decryptRSA(text, with)
	if err != nil {
		return key{}, err
	}
	return symmetricKey(raw)
}

func readItem(found item, with key) (entry.Item, error) {
	if found.Key != "" {
		raw, err := decrypt(found.Key, with)
		if err != nil {
			return entry.Item{}, fmt.Errorf("its key: %w", err)
		}
		if with, err = symmetricKey(raw); err != nil {
			return entry.Item{}, fmt.Errorf("its key: %w", err)
		}
	}
	var failed error
	text := func(encrypted string) string {
		if encrypted == "" || failed != nil {
			return ""
		}
		plain, err := decrypt(encrypted, with)
		failed = err
		return string(plain)
	}
	result := entry.Item{Name: text(found.Name)}
	result.Note = text(found.Notes)
	switch {
	case found.Type == loginItem && found.Login != nil:
		result.Username = text(found.Login.Username)
		result.Secret = text(found.Login.Password)
		for _, uri := range found.Login.URIs {
			address := text(uri.URI)
			if address == "" {
				continue
			}
			if checksum := text(uri.URIChecksum); checksum != "" && checksum != uriChecksum(address) {
				log.Printf("bitwarden: an address of item %s is left out, it does not match its checksum", found.ID)
				continue
			}
			result.URIs = append(result.URIs, address)
		}
	case found.Type == sshKeyItem && found.SSHKey != nil:
		result.Note = text(found.SSHKey.PrivateKey)
	}
	return result, failed
}
