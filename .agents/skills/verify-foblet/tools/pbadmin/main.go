package main

import (
	"cmp"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base32"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/ProtonMail/gopenpgp/v3/crypto"
	"github.com/ProtonMail/gopenpgp/v3/profile"
	"github.com/passbolt/go-passbolt/api"
	"github.com/passbolt/go-passbolt/helper"
)

const (
	serverURL = "https://passbolt.example.com"
	accounts  = "/data/passbolt"
	usage     = `usage:
  pbadmin setup <email> <invite url> [rsa] finish the account's setup; saves its key and passphrase (rsa: an RSA-3072 key)
  pbadmin create <email> <item json>       {"type":"v4|v5|auto","name","username","uri","password","description"}; prints the id
  pbadmin create-raw <email> <item json>   a v4 password-and-description item whose secret is the "password" text as it is
                                           (valid OpenPGP for the account, but not the JSON the type expects); with
                                           "corrupt":true, that message with its last bytes changed, so it cannot be decrypted
  pbadmin update <email> <id> <item json>  the same fields, of an item not shared; an empty or missing one keeps its value
  pbadmin set-type <email> <id> <slug>     change only the resource type of a v4 item
  pbadmin repair <email> <id> <item json>  give a v4 item a new password and description without reading its old secret
  pbadmin share <email> <id> <to email>    let another account read the item
  pbadmin unshare <email> <id> <to email>
  pbadmin delete <email> <id>
  pbadmin list <email>                     every item the account can read, as JSON
  pbadmin delete-user <email>              as the admin account
  pbadmin require-totp <email>             the account must give a one-time code after each login from now on
  pbadmin add-metadata-key                 as the admin account: a second shared metadata key only the admin has; prints its id
                                           (Passbolt allows two active ones)
  pbadmin use-metadata-key <email> <item id> <key id>  encrypt a v5 item's metadata for that shared key
  pbadmin grant-metadata-key <email> <key id>          give the account that shared key
  pbadmin enable-v5                        as the admin account: allow v5 items, encrypted with personal keys`
)

type item struct {
	Type        string `json:"type"`
	Name        string `json:"name"`
	Username    string `json:"username"`
	URI         string `json:"uri"`
	Password    string `json:"password"`
	Description string `json:"description"`
	Corrupt     bool   `json:"corrupt"`
}

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "pbadmin:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) == 1 && args[0] == "enable-v5" {
		return enableV5(ctx)
	}
	if len(args) == 1 && args[0] == "add-metadata-key" {
		client, err := loginAdmin(ctx)
		if err != nil {
			return err
		}
		id, err := createMetadataKey(ctx, client)
		if err != nil {
			return err
		}
		fmt.Println(id)
		return nil
	}
	if len(args) < 2 {
		return errors.New(usage)
	}
	command, email := args[0], args[1]
	switch {
	case command == "setup" && len(args) == 3:
		return setup(ctx, email, args[2], false)
	case command == "setup" && len(args) == 4 && args[3] == "rsa":
		return setup(ctx, email, args[2], true)
	case command == "set-type" && len(args) == 4:
		return setType(ctx, email, args[2], args[3])
	case command == "repair" && len(args) == 4:
		var it item
		if err := json.Unmarshal([]byte(args[3]), &it); err != nil {
			return err
		}
		return repair(ctx, email, args[2], it)
	case command == "share" && len(args) == 4:
		return share(ctx, email, args[2], args[3], 1)
	case command == "unshare" && len(args) == 4:
		return share(ctx, email, args[2], args[3], -1)
	case command == "use-metadata-key" && len(args) == 4:
		return useMetadataKey(ctx, email, args[2], args[3])
	case command == "grant-metadata-key" && len(args) == 3:
		return grantMetadataKey(ctx, email, args[2])
	case command == "create" && len(args) == 3:
		var it item
		if err := json.Unmarshal([]byte(args[2]), &it); err != nil {
			return err
		}
		client, err := login(ctx, email)
		if err != nil {
			return err
		}
		id, err := create(ctx, client, it)
		if err != nil {
			return err
		}
		fmt.Println(id)
		return nil
	case command == "create-raw" && len(args) == 3:
		var it item
		if err := json.Unmarshal([]byte(args[2]), &it); err != nil {
			return err
		}
		client, err := login(ctx, email)
		if err != nil {
			return err
		}
		id, err := createRaw(ctx, client, it)
		if err != nil {
			return err
		}
		fmt.Println(id)
		return nil
	case command == "update" && len(args) == 4:
		var it item
		if err := json.Unmarshal([]byte(args[3]), &it); err != nil {
			return err
		}
		client, err := login(ctx, email)
		if err != nil {
			return err
		}
		return update(ctx, client, args[2], it)
	case command == "delete" && len(args) == 3:
		client, err := login(ctx, email)
		if err != nil {
			return err
		}
		return helper.DeleteResource(ctx, client, args[2])
	case command == "list" && len(args) == 2:
		client, err := login(ctx, email)
		if err != nil {
			return err
		}
		resources, err := client.GetResources(ctx, &api.GetResourcesOptions{})
		if err != nil {
			return err
		}
		var listed []map[string]string
		for _, r := range resources {
			listed = append(listed, map[string]string{"id": r.ID, "name": r.Name, "uri": r.URI, "type": r.ResourceTypeID})
		}
		return json.NewEncoder(os.Stdout).Encode(listed)
	case command == "require-totp" && len(args) == 2:
		return requireTOTP(ctx, email)
	case command == "delete-user" && len(args) == 2:
		client, err := loginAdmin(ctx)
		if err != nil {
			return err
		}
		id, err := accountID(email)
		if err != nil {
			return err
		}
		return helper.DeleteUser(ctx, client, id)
	}
	return errors.New(usage)
}

func newClient(key, passphrase string) (*api.Client, error) {
	return api.NewClient(&http.Client{Timeout: 30 * time.Second}, "verify-foblet", serverURL, key, passphrase)
}

func setup(ctx context.Context, email, invite string, rsa bool) error {
	userID, token, err := helper.ParseInviteURL(invite)
	if err != nil {
		return err
	}
	client, err := newClient("", "")
	if err != nil {
		return err
	}
	secret := make([]byte, 12)
	rand.Read(secret)
	passphrase := "verify-" + hex.EncodeToString(secret)
	account := helper.SetupAccount
	if rsa {
		account = setupRSAAccount
	}
	key, err := account(ctx, client, userID, token, passphrase)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(accounts, 0o755); err != nil {
		return err
	}
	for suffix, text := range map[string]string{".key": key, ".pass": passphrase, ".id": userID} {
		if err := os.WriteFile(filepath.Join(accounts, email+suffix), []byte(text), 0o644); err != nil {
			return err
		}
	}
	return nil
}

func setupRSAAccount(ctx context.Context, client *api.Client, userID, token, passphrase string) (string, error) {
	install, err := client.SetupInstall(ctx, userID, token)
	if err != nil {
		return "", err
	}
	pgp := crypto.PGPWithProfile(profile.RFC4880())
	key, err := pgp.KeyGeneration().AddUserId("Verify User", install.Username).New().GenerateKey()
	if err != nil {
		return "", err
	}
	public, err := key.GetArmoredPublicKey()
	if err != nil {
		return "", err
	}
	locked, err := pgp.LockKey(key, []byte(passphrase))
	if err != nil {
		return "", err
	}
	private, err := locked.Armor()
	if err != nil {
		return "", err
	}
	return private, client.SetupComplete(ctx, userID, api.SetupCompleteRequest{AuthenticationToken: api.AuthenticationToken{Token: token},
		User: api.User{Locale: api.UserLocaleENUK}, GPGKey: api.GPGKey{ArmoredKey: public}})
}

func login(ctx context.Context, email string) (*api.Client, error) {
	key, err := os.ReadFile(filepath.Join(accounts, email+".key"))
	if err != nil {
		return nil, fmt.Errorf("no account %s: create it with bin/passbolt user", email)
	}
	passphrase, err := os.ReadFile(filepath.Join(accounts, email+".pass"))
	if err != nil {
		return nil, err
	}
	client, err := newClient(string(key), string(passphrase))
	if err != nil {
		return nil, err
	}
	// Passbolt itself shares the metadata key with a new account, so the account did not sign it
	client.MetadataKeyUpdatedCallback = func(context.Context, bool, string, time.Time) error { return nil }
	return client, client.Login(ctx)
}

func accountID(email string) (string, error) {
	id, err := os.ReadFile(filepath.Join(accounts, email+".id"))
	if err != nil {
		return "", fmt.Errorf("no account %s", email)
	}
	return strings.TrimSpace(string(id)), nil
}

// not helper.UpdateResource: it encrypts again what the edit leaves alone, so a recipe could not tell which field was seen
func update(ctx context.Context, client *api.Client, id string, it item) error {
	old, err := client.GetResource(ctx, id)
	if err != nil {
		return err
	}
	next := api.Resource{ResourceTypeID: old.ResourceTypeID, Name: old.Name, Username: old.Username, URI: old.URI,
		Metadata: old.Metadata, MetadataKeyID: old.MetadataKeyID, MetadataKeyType: old.MetadataKeyType}
	switch {
	case it.Name == "" && it.Username == "" && it.URI == "":
	case old.Metadata == "":
		next.Name, next.Username, next.URI = cmp.Or(it.Name, old.Name), cmp.Or(it.Username, old.Username), cmp.Or(it.URI, old.URI)
	case old.MetadataKeyType != api.MetadataKeyTypeUserKey:
		return errors.New("update does not edit the metadata of a shared item")
	default:
		if next.Metadata, err = edited(client, old.Metadata, map[string]any{"name": it.Name, "username": it.Username, "uris": it.URI}); err != nil {
			return err
		}
	}
	if it.Password != "" || it.Description != "" {
		secret, err := client.GetSecret(ctx, id)
		if err != nil {
			return err
		}
		enc, err := edited(client, secret.Data, map[string]any{"password": it.Password, "description": it.Description})
		if err != nil {
			return err
		}
		next.Secrets = []api.Secret{{UserID: client.GetUserID(), Data: enc}}
	}
	_, err = client.UpdateResource(ctx, id, next)
	return err
}

func edited(client *api.Client, encrypted string, fields map[string]any) (string, error) {
	text, err := client.DecryptMessage(encrypted)
	if err != nil {
		return "", err
	}
	var all map[string]any
	if err := json.Unmarshal([]byte(text), &all); err != nil {
		return "", err
	}
	for field, value := range fields {
		switch {
		case value == "":
		case field == "uris":
			all[field] = []any{value}
		default:
			all[field] = value
		}
	}
	merged, err := json.Marshal(all)
	if err != nil {
		return "", err
	}
	return client.EncryptMessage(string(merged))
}

func setType(ctx context.Context, email, id, slug string) error {
	client, err := login(ctx, email)
	if err != nil {
		return err
	}
	resource, err := client.GetResource(ctx, id)
	if err != nil {
		return err
	}
	wanted, err := client.GetResourceTypeBySlugCached(ctx, slug)
	if err != nil {
		return err
	}
	_, err = client.UpdateResource(ctx, id, api.Resource{ResourceTypeID: wanted.ID, Name: resource.Name, Username: resource.Username, URI: resource.URI})
	return err
}

func repair(ctx context.Context, email, id string, it item) error {
	client, err := login(ctx, email)
	if err != nil {
		return err
	}
	resource, err := client.GetResource(ctx, id)
	if err != nil {
		return err
	}
	secret, err := json.Marshal(map[string]string{"password": it.Password, "description": it.Description})
	if err != nil {
		return err
	}
	enc, err := client.EncryptMessage(string(secret))
	if err != nil {
		return err
	}
	_, err = client.UpdateResource(ctx, id, api.Resource{ResourceTypeID: resource.ResourceTypeID, Name: resource.Name, Username: resource.Username,
		URI: resource.URI, Secrets: []api.Secret{{UserID: client.GetUserID(), Data: enc}}})
	return err
}

func share(ctx context.Context, email, id, with string, permission int) error {
	client, err := login(ctx, email)
	if err != nil {
		return err
	}
	other, err := accountID(with)
	if err != nil {
		return err
	}
	return helper.ShareResourceWithUsersAndGroups(ctx, client, id, []string{other}, nil, permission)
}

func metadataKey(ctx context.Context, client *api.Client, id string) (*api.MetadataKey, error) {
	keys, err := client.GetMetadataKeys(ctx, &api.GetMetadataKeysOptions{ContainMetadataPrivateKeys: true})
	if err != nil {
		return nil, err
	}
	for i := range keys {
		if keys[i].ID == id {
			return &keys[i], nil
		}
	}
	return nil, fmt.Errorf("no metadata key %s", id)
}

func useMetadataKey(ctx context.Context, email, itemID, keyID string) error {
	client, err := login(ctx, email)
	if err != nil {
		return err
	}
	resource, err := client.GetResource(ctx, itemID)
	if err != nil {
		return err
	}
	resourceType, err := client.GetResourceTypeCached(ctx, resource.ResourceTypeID)
	if err != nil {
		return err
	}
	metadata, err := helper.GetResourceMetadata(ctx, client, resource, resourceType)
	if err != nil {
		return err
	}
	key, err := metadataKey(ctx, client, keyID)
	if err != nil {
		return err
	}
	enc, err := client.EncryptMessageWithPublicKey(key.ArmoredKey, metadata)
	if err != nil {
		return err
	}
	_, err = client.UpdateResource(ctx, itemID, api.Resource{ResourceTypeID: resource.ResourceTypeID, Metadata: enc, MetadataKeyID: keyID,
		MetadataKeyType: api.MetadataKeyTypeSharedKey})
	return err
}

func grantMetadataKey(ctx context.Context, email, keyID string) error {
	admin, err := loginAdmin(ctx)
	if err != nil {
		return err
	}
	key, err := metadataKey(ctx, admin, keyID)
	if err != nil {
		return err
	}
	if len(key.MetadataPrivateKeys) == 0 {
		return fmt.Errorf("the admin does not have metadata key %s", keyID)
	}
	private, err := admin.DecryptMessage(key.MetadataPrivateKeys[0].Data)
	if err != nil {
		return err
	}
	account, err := login(ctx, email)
	if err != nil {
		return err
	}
	me, err := account.GetMe(ctx)
	if err != nil {
		return err
	}
	enc, err := admin.EncryptMessageWithPublicKey(me.GPGKey.ArmoredKey, private)
	if err != nil {
		return err
	}
	return adminPost(ctx, admin, "/metadata/keys/privates.json", []map[string]any{{"metadata_key_id": keyID, "user_id": me.ID, "data": enc}}, nil)
}

func adminPost(ctx context.Context, admin *api.Client, path string, body, into any) error {
	_, answer, err := admin.DoCustomRequestAndReturnRawResponseV5(ctx, "POST", path, body, nil)
	if err != nil {
		detail := ""
		if answer != nil {
			detail = string(answer.Body)
		}
		return fmt.Errorf("POST %s: %w: %s", path, err, detail)
	}
	if into == nil {
		return nil
	}
	return json.Unmarshal(answer.Body, into)
}

func create(ctx context.Context, client *api.Client, it item) (string, error) {
	switch it.Type {
	case "v4":
		return helper.CreateResourceV4(ctx, client, "", it.Name, it.Username, it.URI, it.Password, it.Description)
	case "v5":
		return helper.CreateResourceV5(ctx, client, "", it.Name, it.Username, it.URI, it.Password, it.Description)
	case "", "auto":
		return helper.CreateResource(ctx, client, "", it.Name, it.Username, it.URI, it.Password, it.Description)
	}
	return "", fmt.Errorf("unknown item type %q: v4, v5 or auto", it.Type)
}

func loginAdmin(ctx context.Context) (*api.Client, error) {
	admin, err := os.ReadFile(filepath.Join(accounts, "admin"))
	if err != nil {
		return nil, errors.New("no admin account: run bin/launch.sh")
	}
	return login(ctx, strings.TrimSpace(string(admin)))
}

func enableV5(ctx context.Context) error {
	client, err := loginAdmin(ctx)
	if err != nil {
		return err
	}
	existing, err := client.GetMetadataKeys(ctx, &api.GetMetadataKeysOptions{})
	if err != nil {
		return fmt.Errorf("metadata keys: %w", err)
	}
	if len(existing) == 0 {
		if _, err := createMetadataKey(ctx, client); err != nil {
			return err
		}
	}
	keys := api.MetadataKeySettings{AllowUsageOfPersonalKeys: true}
	if _, err := client.DoCustomRequestV5(ctx, "POST", "/metadata/keys/settings.json", keys, nil); err != nil {
		return fmt.Errorf("metadata key settings: %w", err)
	}
	types := api.MetadataTypeSettings{DefaultResourceType: api.PassboltAPIVersionTypeV4, DefaultFolderType: api.PassboltAPIVersionTypeV4,
		DefaultTagType: api.PassboltAPIVersionTypeV4, DefaultCommentType: api.PassboltAPIVersionTypeV4,
		AllowCreationOfV5Resources: true, AllowCreationOfV4Resources: true, AllowCreationOfV4Folders: true,
		AllowCreationOfV4Tags: true, AllowCreationOfV4Comments: true}
	if _, err := client.DoCustomRequestV5(ctx, "POST", "/metadata/types/settings.json", types, nil); err != nil {
		return fmt.Errorf("metadata type settings: %w", err)
	}
	return nil
}

func requireTOTP(ctx context.Context, email string) error {
	admin, err := loginAdmin(ctx)
	if err != nil {
		return err
	}
	// it asks only the accounts that set a provider up
	if _, err := admin.DoCustomRequestV5(ctx, "POST", "/mfa/settings.json", map[string]any{"providers": []string{"totp"}}, nil); err != nil {
		return fmt.Errorf("MFA settings of the organization: %w", err)
	}
	client, err := login(ctx, email)
	if err != nil {
		return err
	}
	secret := make([]byte, 20)
	rand.Read(secret)
	uri := "otpauth://totp/verify?secret=" + base32.StdEncoding.EncodeToString(secret) + "&issuer=verify-foblet"
	setup := map[string]string{"otpProvisioningUri": uri, "totp": oneTimeCode(secret, time.Now())}
	if _, err := client.DoCustomRequestV5(ctx, "POST", "/mfa/setup/totp.json", setup, nil); err != nil {
		return fmt.Errorf("MFA setup of %s: %w", email, err)
	}
	return nil
}

// oneTimeCode is the TOTP of RFC 6238 with its defaults: SHA-1, 30 seconds, 6 digits.
func oneTimeCode(secret []byte, at time.Time) string {
	mac := hmac.New(sha1.New, secret)
	binary.Write(mac, binary.BigEndian, at.Unix()/30)
	sum := mac.Sum(nil)
	start := sum[len(sum)-1] & 15
	return fmt.Sprintf("%06d", binary.BigEndian.Uint32(sum[start:start+4])&0x7fffffff%1000000)
}

func createMetadataKey(ctx context.Context, client *api.Client) (string, error) {
	key, err := crypto.PGPWithProfile(profile.RFC4880()).KeyGeneration().AddUserId("Passbolt Metadata Key", "no-reply@passbolt.example.com").New().GenerateKey()
	if err != nil {
		return "", err
	}
	public, err := key.GetArmoredPublicKey()
	if err != nil {
		return "", err
	}
	private, err := key.Armor()
	if err != nil {
		return "", err
	}
	data, err := json.Marshal(map[string]string{"object_type": "PASSBOLT_METADATA_PRIVATE_KEY", "domain": serverURL,
		"fingerprint": strings.ToUpper(key.GetFingerprint()), "armored_key": private, "passphrase": ""})
	if err != nil {
		return "", err
	}
	me, err := client.GetMe(ctx)
	if err != nil {
		return "", err
	}
	serverKey, _, err := client.GetPublicKey(ctx)
	if err != nil {
		return "", err
	}
	forAdmin, err := client.EncryptMessageWithPublicKey(me.GPGKey.ArmoredKey, string(data))
	if err != nil {
		return "", err
	}
	forServer, err := client.EncryptMessageWithPublicKey(serverKey, string(data))
	if err != nil {
		return "", err
	}
	body := map[string]any{"armored_key": public, "fingerprint": strings.ToUpper(key.GetFingerprint()), "metadata_private_keys": []map[string]any{
		{"user_id": me.ID, "data": forAdmin}, {"user_id": nil, "data": forServer}}}
	var created api.MetadataKey
	if err := adminPost(ctx, client, "/metadata/keys.json", body, &created); err != nil {
		return "", err
	}
	return created.ID, nil
}

func createRaw(ctx context.Context, client *api.Client, it item) (string, error) {
	types, err := client.GetResourceTypes(ctx, nil)
	if err != nil {
		return "", err
	}
	for _, t := range types {
		if t.Slug != "password-and-description" {
			continue
		}
		enc, err := client.EncryptMessage(it.Password)
		if err != nil {
			return "", err
		}
		if it.Corrupt {
			if enc, err = corrupted(enc); err != nil {
				return "", err
			}
		}
		resource, err := client.CreateResource(ctx, api.Resource{
			ResourceTypeID: t.ID,
			Name:           it.Name,
			Username:       it.Username,
			URI:            it.URI,
			Secrets:        []api.Secret{{Data: enc}},
		})
		if err != nil {
			return "", fmt.Errorf("creating resource: %w", err)
		}
		return resource.ID, nil
	}
	return "", errors.New("no resource type password-and-description")
}

func corrupted(armored string) (string, error) {
	message, err := crypto.NewPGPMessageFromArmored(armored)
	if err != nil {
		return "", err
	}
	raw := message.Bytes()
	for i := len(raw) - 4; i < len(raw); i++ {
		raw[i] ^= 0xff
	}
	return crypto.NewPGPMessage(raw).Armor()
}
