package main

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/crypto/argon2"
)

const (
	serverURL = "https://vault.example.com"
	accounts  = "/data/vaultwarden"
	usage     = `usage:
  vwadmin user <email> [pbkdf2|argon2]           register an account (master password random) and make its API key; writes
                                                 <email>.password, .client_id and .client_secret next to its state
  vwadmin org <owner> <org> <collection>         an organization of the owner with one collection
  vwadmin member <owner> <org> <member> <read-only|edit>
                                                 invite the member to the org's collection and confirm them
  vwadmin remove-member <owner> <org> <member>
  vwadmin create <email> <item json>             {"type":"login|note|ssh|card","name","username","password","uris":[],
                                                 "notes","private_key","item_key":true,"org":"<org of the account>",
                                                 "corrupt":true,"bad_checksum":true,"unsigned":true}; prints the id
  vwadmin update <email> <id> <item json>        the same fields
  vwadmin trash <email> <id>                     move the item to the trash
  vwadmin archive <email> <id>                   move the item to the archive
  vwadmin change-password <email>                a new master password, written to <email>.password
  vwadmin delete-user <email>                    with the organizations it owns`
)

type key struct{ enc, mac []byte }

type organization struct {
	ID         string `json:"id"`
	Key        []byte `json:"key"`
	Collection string `json:"collection"`
}

type account struct {
	Email      string                  `json:"email"`
	ID         string                  `json:"id"`
	Password   string                  `json:"password"`
	KDF        int                     `json:"kdf"`
	Iterations int                     `json:"iterations"`
	Memory     int                     `json:"memory"`
	Threads    int                     `json:"threads"`
	UserKey    []byte                  `json:"user_key"`
	Device     string                  `json:"device"`
	Orgs       map[string]organization `json:"orgs"`

	token  string
	master []byte
}

type item struct {
	Type        string   `json:"type"`
	Name        string   `json:"name"`
	Username    string   `json:"username"`
	Password    string   `json:"password"`
	URIs        []string `json:"uris"`
	Notes       string   `json:"notes"`
	PrivateKey  string   `json:"private_key"`
	ItemKey     bool     `json:"item_key"`
	Org         string   `json:"org"`
	Corrupt     bool     `json:"corrupt"`
	BadChecksum bool     `json:"bad_checksum"`
	Unsigned    bool     `json:"unsigned"`
}

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "vwadmin:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) < 2 {
		return errors.New(usage)
	}
	command, email := args[0], args[1]
	if command == "user" && len(args) <= 3 {
		kdf := "pbkdf2"
		if len(args) == 3 {
			kdf = args[2]
		}
		return register(ctx, email, kdf)
	}
	a, err := load(email)
	if err != nil {
		return err
	}
	if err := a.logIn(ctx); err != nil {
		return err
	}
	switch {
	case command == "org" && len(args) == 4:
		return a.createOrg(ctx, args[2], args[3])
	case command == "member" && len(args) == 5:
		return a.addMember(ctx, args[2], args[3], args[4] == "read-only")
	case command == "remove-member" && len(args) == 4:
		return a.removeMember(ctx, args[2], args[3])
	case command == "create" && len(args) == 3:
		var it item
		if err := json.Unmarshal([]byte(args[2]), &it); err != nil {
			return err
		}
		return a.saveItem(ctx, "", it)
	case command == "update" && len(args) == 4:
		var it item
		if err := json.Unmarshal([]byte(args[3]), &it); err != nil {
			return err
		}
		return a.saveItem(ctx, args[2], it)
	case command == "trash" && len(args) == 3:
		return a.call(ctx, http.MethodPut, "/api/ciphers/"+args[2]+"/delete", nil, nil)
	case command == "archive" && len(args) == 3:
		return a.call(ctx, http.MethodPut, "/api/ciphers/"+args[2]+"/archive", nil, nil)
	case command == "change-password" && len(args) == 2:
		return a.changePassword(ctx)
	case command == "delete-user" && len(args) == 2:
		password := map[string]string{"masterPasswordHash": a.passwordHash()}
		for _, org := range a.Orgs {
			if err := a.call(ctx, http.MethodDelete, "/api/organizations/"+org.ID, password, nil); err != nil {
				return err
			}
		}
		return a.call(ctx, http.MethodDelete, "/api/accounts", password, nil)
	}
	return errors.New(usage)
}

func path(email, suffix string) string { return filepath.Join(accounts, email+suffix) }

func load(email string) (*account, error) {
	data, err := os.ReadFile(path(email, ".json"))
	if err != nil {
		return nil, err
	}
	var a account
	return &a, json.Unmarshal(data, &a)
}

func (a *account) save() error {
	data, err := json.Marshal(a)
	if err != nil {
		return err
	}
	return os.WriteFile(path(a.Email, ".json"), data, 0o644)
}

func randomBytes(n int) []byte {
	b := make([]byte, n)
	rand.Read(b)
	return b
}

func uuid() string {
	b := randomBytes(16)
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}

func (a *account) masterKey() []byte {
	if a.master == nil {
		a.master = a.deriveMasterKey()
	}
	return a.master
}

func (a *account) deriveMasterKey() []byte {
	salt := strings.ToLower(strings.TrimSpace(a.Email))
	if a.KDF == 1 {
		hashed := sha256.Sum256([]byte(salt))
		return argon2.IDKey([]byte(a.Password), hashed[:], uint32(a.Iterations), uint32(a.Memory)*1024, uint8(a.Threads), 32)
	}
	derived, err := pbkdf2.Key(sha256.New, a.Password, []byte(salt), a.Iterations, 32)
	if err != nil {
		panic(err)
	}
	return derived
}

func (a *account) passwordHash() string {
	hash, err := pbkdf2.Key(sha256.New, string(a.masterKey()), []byte(a.Password), 1, 32)
	if err != nil {
		panic(err)
	}
	return base64.StdEncoding.EncodeToString(hash)
}

func split(raw []byte) key { return key{raw[:32], raw[32:]} }

func encrypt(plain []byte, with key) string {
	iv := randomBytes(16)
	padding := 16 - len(plain)%16
	padded := append(append([]byte{}, plain...), bytes.Repeat([]byte{byte(padding)}, padding)...)
	block, _ := aes.NewCipher(with.enc)
	text := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(text, padded)
	mac := hmac.New(sha256.New, with.mac)
	mac.Write(iv)
	mac.Write(text)
	b64 := base64.StdEncoding.EncodeToString
	return "2." + b64(iv) + "|" + b64(text) + "|" + b64(mac.Sum(nil))
}

func encryptText(plain string, with key) any {
	if plain == "" {
		return nil
	}
	return encrypt([]byte(plain), with)
}

func register(ctx context.Context, email, kdf string) error {
	a := &account{Email: email, Password: base64.RawURLEncoding.EncodeToString(randomBytes(18)), KDF: 0, Iterations: 600000,
		UserKey: randomBytes(64), Device: uuid(), Orgs: map[string]organization{}}
	if kdf == "argon2" {
		a.KDF, a.Iterations, a.Memory, a.Threads = 1, 3, 64, 4
	}
	master := a.masterKey()
	enc, _ := hkdf.Expand(sha256.New, master, "enc", 32)
	mac, _ := hkdf.Expand(sha256.New, master, "mac", 32)
	private, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return err
	}
	privateDER, _ := x509.MarshalPKCS8PrivateKey(private)
	publicDER, _ := x509.MarshalPKIXPublicKey(&private.PublicKey)
	var token string
	if err := a.call(ctx, http.MethodPost, "/identity/accounts/register/send-verification-email", map[string]string{"email": email, "name": "verify"}, &token); err != nil {
		return err
	}
	body := map[string]any{
		"email": email, "emailVerificationToken": token, "masterPasswordHash": a.passwordHash(), "key": encrypt(a.UserKey, key{enc, mac}),
		"kdf": a.KDF, "kdfIterations": a.Iterations, "kdfMemory": nilIfZero(a.Memory), "kdfParallelism": nilIfZero(a.Threads),
		"keys": map[string]string{"publicKey": base64.StdEncoding.EncodeToString(publicDER), "encryptedPrivateKey": encrypt(privateDER, split(a.UserKey))},
	}
	if err := a.call(ctx, http.MethodPost, "/identity/accounts/register/finish", body, nil); err != nil {
		return err
	}
	if err := a.logIn(ctx); err != nil {
		return err
	}
	if err := a.save(); err != nil {
		return err
	}
	if err := os.WriteFile(path(email, ".password"), []byte(a.Password+"\n"), 0o644); err != nil {
		return err
	}
	if err := os.WriteFile(path(email, ".client_id"), []byte("user."+a.ID+"\n"), 0o644); err != nil {
		return err
	}
	return a.apiKey(ctx, "/api/accounts/api-key")
}

func (a *account) changePassword(ctx context.Context) error {
	oldHash := a.passwordHash()
	a.Password = base64.RawURLEncoding.EncodeToString(randomBytes(18))
	a.master = nil
	master := a.masterKey()
	enc, _ := hkdf.Expand(sha256.New, master, "enc", 32)
	mac, _ := hkdf.Expand(sha256.New, master, "mac", 32)
	body := map[string]any{"masterPasswordHash": oldHash, "newMasterPasswordHash": a.passwordHash(), "key": encrypt(a.UserKey, key{enc, mac})}
	if err := a.call(ctx, http.MethodPost, "/api/accounts/password", body, nil); err != nil {
		return err
	}
	if err := a.save(); err != nil {
		return err
	}
	return os.WriteFile(path(a.Email, ".password"), []byte(a.Password+"\n"), 0o644)
}

func nilIfZero(n int) any {
	if n == 0 {
		return nil
	}
	return n
}

func (a *account) apiKey(ctx context.Context, route string) error {
	var answer struct{ APIKey string }
	if err := a.call(ctx, http.MethodPost, route, map[string]string{"masterPasswordHash": a.passwordHash()}, &answer); err != nil {
		return err
	}
	if answer.APIKey == "" {
		return errors.New("no API key in the answer")
	}
	return os.WriteFile(path(a.Email, ".client_secret"), []byte(answer.APIKey+"\n"), 0o644)
}

func (a *account) logIn(ctx context.Context) error {
	form := url.Values{"grant_type": {"password"}, "username": {a.Email}, "password": {a.passwordHash()}, "scope": {"api offline_access"},
		"client_id": {"web"}, "deviceType": {"9"}, "deviceIdentifier": {a.Device}, "deviceName": {"vwadmin"}}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, serverURL+"/identity/connect/token", strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	var answer struct {
		AccessToken string `json:"access_token"`
	}
	if err := do(request, &answer); err != nil {
		return fmt.Errorf("login of %s: %w", a.Email, err)
	}
	a.token = answer.AccessToken
	claims, err := base64.RawURLEncoding.DecodeString(strings.Split(a.token, ".")[1])
	if err != nil {
		return err
	}
	var subject struct{ Sub string }
	if err := json.Unmarshal(claims, &subject); err != nil {
		return err
	}
	a.ID = subject.Sub
	return nil
}

func (a *account) call(ctx context.Context, method, route string, body, into any) error {
	var reader io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return err
		}
		reader = bytes.NewReader(data)
	}
	request, err := http.NewRequestWithContext(ctx, method, serverURL+route, reader)
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json")
	if a.token != "" {
		request.Header.Set("Authorization", "Bearer "+a.token)
	}
	return do(request, into)
}

func do(request *http.Request, into any) error {
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	data, _ := io.ReadAll(response.Body)
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("%s %s: %d %s", request.Method, request.URL.Path, response.StatusCode, strings.TrimSpace(string(data)))
	}
	if into == nil || len(data) == 0 {
		return nil
	}
	return json.Unmarshal(data, into)
}

func (a *account) createOrg(ctx context.Context, name, collection string) error {
	orgKey := randomBytes(64)
	var public struct{ PublicKey string }
	if err := a.call(ctx, http.MethodGet, "/api/users/"+a.ID+"/public-key", nil, &public); err != nil {
		return err
	}
	wrapped, err := wrapForUser(orgKey, public.PublicKey)
	if err != nil {
		return err
	}
	var created struct{ ID string }
	body := map[string]any{"name": name, "billingEmail": a.Email, "collectionName": encrypt([]byte(collection), split(orgKey)), "key": wrapped, "planType": 0}
	if err := a.call(ctx, http.MethodPost, "/api/organizations", body, &created); err != nil {
		return err
	}
	var collections struct{ Data []struct{ ID string } }
	if err := a.call(ctx, http.MethodGet, "/api/organizations/"+created.ID+"/collections", nil, &collections); err != nil {
		return err
	}
	if len(collections.Data) != 1 {
		return fmt.Errorf("the new organization has %d collections", len(collections.Data))
	}
	a.Orgs[name] = organization{ID: created.ID, Key: orgKey, Collection: collections.Data[0].ID}
	return a.save()
}

func wrapForUser(orgKey []byte, publicKey string) (string, error) {
	der, err := base64.StdEncoding.DecodeString(publicKey)
	if err != nil {
		return "", err
	}
	parsed, err := x509.ParsePKIXPublicKey(der)
	if err != nil {
		return "", err
	}
	wrapped, err := rsa.EncryptOAEP(sha1.New(), rand.Reader, parsed.(*rsa.PublicKey), orgKey, nil)
	return "4." + base64.StdEncoding.EncodeToString(wrapped), err
}

func (a *account) member(ctx context.Context, org organization, email string) (string, string, error) {
	var members struct {
		Data []struct {
			ID     string
			UserID string
			Email  string
		}
	}
	if err := a.call(ctx, http.MethodGet, "/api/organizations/"+org.ID+"/users", nil, &members); err != nil {
		return "", "", err
	}
	for _, found := range members.Data {
		if strings.EqualFold(found.Email, email) {
			return found.ID, found.UserID, nil
		}
	}
	return "", "", fmt.Errorf("%s is not a member", email)
}

func (a *account) org(name string) (organization, error) {
	org, ok := a.Orgs[name]
	if !ok {
		return org, fmt.Errorf("%s owns no organization %q", a.Email, name)
	}
	return org, nil
}

func (a *account) addMember(ctx context.Context, orgName, email string, readOnly bool) error {
	org, err := a.org(orgName)
	if err != nil {
		return err
	}
	invite := map[string]any{"emails": []string{email}, "groups": []string{}, "type": 2,
		"collections": []map[string]any{{"id": org.Collection, "readOnly": readOnly, "hidePasswords": false, "manage": false}}}
	if err := a.call(ctx, http.MethodPost, "/api/organizations/"+org.ID+"/users/invite", invite, nil); err != nil {
		return err
	}
	memberID, userID, err := a.member(ctx, org, email)
	if err != nil {
		return err
	}
	var public struct{ PublicKey string }
	if err := a.call(ctx, http.MethodGet, "/api/users/"+userID+"/public-key", nil, &public); err != nil {
		return err
	}
	wrapped, err := wrapForUser(org.Key, public.PublicKey)
	if err != nil {
		return err
	}
	return a.call(ctx, http.MethodPost, "/api/organizations/"+org.ID+"/users/"+memberID+"/confirm", map[string]string{"key": wrapped}, nil)
}

func (a *account) removeMember(ctx context.Context, orgName, email string) error {
	org, err := a.org(orgName)
	if err != nil {
		return err
	}
	memberID, _, err := a.member(ctx, org, email)
	if err != nil {
		return err
	}
	return a.call(ctx, http.MethodDelete, "/api/organizations/"+org.ID+"/users/"+memberID, nil, nil)
}

func (a *account) saveItem(ctx context.Context, id string, it item) error {
	with := split(a.UserKey)
	var org organization
	if it.Org != "" {
		var err error
		if org, err = a.org(it.Org); err != nil {
			return err
		}
		with = split(org.Key)
	}
	cipherData := map[string]any{"encryptedFor": a.ID, "reprompt": 0, "favorite": false}
	if it.Org != "" {
		cipherData["organizationId"] = org.ID
	}
	if it.ItemKey {
		itemKey := randomBytes(64)
		cipherData["key"] = encrypt(itemKey, with)
		with = split(itemKey)
	}
	text := func(plain string) any {
		value := encryptText(plain, with)
		if it.Corrupt && value != nil {
			return value.(string)[:len(value.(string))-4] + "AAA="
		}
		if it.Unsigned && value != nil {
			parts := strings.Split(strings.TrimPrefix(value.(string), "2."), "|")
			return "0." + parts[0] + "|" + parts[1]
		}
		return value
	}
	cipherData["name"] = text(it.Name)
	cipherData["notes"] = text(it.Notes)
	switch it.Type {
	case "login":
		uris := []map[string]any{}
		for _, uri := range it.URIs {
			checked := uri
			if it.BadChecksum {
				checked += "/other"
			}
			sum := sha256.Sum256([]byte(checked))
			uris = append(uris, map[string]any{"uri": text(uri), "uriChecksum": text(base64.StdEncoding.EncodeToString(sum[:])), "match": nil})
		}
		cipherData["type"] = 1
		cipherData["login"] = map[string]any{"username": text(it.Username), "password": text(it.Password), "uris": uris}
	case "note":
		cipherData["type"] = 2
		cipherData["secureNote"] = map[string]any{"type": 0}
	case "card":
		cipherData["type"] = 3
		cipherData["card"] = map[string]any{"cardholderName": text(it.Username), "number": text(it.Password)}
	case "ssh":
		cipherData["type"] = 5
		cipherData["sshKey"] = map[string]any{"privateKey": text(it.PrivateKey), "publicKey": text("ssh-ed25519 AAAA verify"), "keyFingerprint": text("SHA256:verify")}
	default:
		return fmt.Errorf("unknown item type %q", it.Type)
	}
	var saved struct{ ID string }
	switch {
	case id != "":
		if err := a.call(ctx, http.MethodPut, "/api/ciphers/"+id, cipherData, &saved); err != nil {
			return err
		}
	case it.Org != "":
		body := map[string]any{"cipher": cipherData, "collectionIds": []string{org.Collection}}
		if err := a.call(ctx, http.MethodPost, "/api/ciphers/create", body, &saved); err != nil {
			return err
		}
	default:
		if err := a.call(ctx, http.MethodPost, "/api/ciphers", cipherData, &saved); err != nil {
			return err
		}
	}
	fmt.Println(saved.ID)
	return nil
}
