package bitwarden

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rsa"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"strconv"
	"strings"

	"golang.org/x/crypto/argon2"
)

type kdf struct {
	Type        int
	Iterations  int
	Memory      int
	Parallelism int
}

type key struct {
	encryption     []byte
	authentication []byte
}

var errWrongKey = errors.New("its check failed, so the key is wrong or the text was changed")

func masterKey(password, salt string, settings kdf) ([]byte, error) {
	switch {
	case settings.Type == 0 && settings.Iterations >= 5000 && settings.Iterations <= 2000000:
		return pbkdf2.Key(sha256.New, password, []byte(salt), settings.Iterations, 32)
	case settings.Type == 1 && settings.Iterations >= 2 && settings.Iterations <= 10 &&
		settings.Memory >= 16 && settings.Memory <= 1024 && settings.Parallelism >= 1 && settings.Parallelism <= 16:
		hashedSalt := sha256.Sum256([]byte(salt))
		return argon2.IDKey([]byte(password), hashedSalt[:], uint32(settings.Iterations), uint32(settings.Memory)*1024, uint8(settings.Parallelism), 32), nil
	case settings.Type == 0 || settings.Type == 1:
		return nil, fmt.Errorf("the Bitwarden key derivation settings %+v are outside what Bitwarden allows", settings)
	}
	return nil, fmt.Errorf("Bitwarden key derivation %d is not supported", settings.Type)
}

func stretch(master []byte) (key, error) {
	encryption, err := hkdf.Expand(sha256.New, master, "enc", 32)
	if err != nil {
		return key{}, err
	}
	authentication, err := hkdf.Expand(sha256.New, master, "mac", 32)
	return key{encryption, authentication}, err
}

func symmetricKey(raw []byte) (key, error) {
	if len(raw) != 64 {
		return key{}, fmt.Errorf("a key of %d bytes, not 64", len(raw))
	}
	return key{raw[:32], raw[32:]}, nil
}

func encryptionType(text string) (int, string, error) {
	kind, rest, found := strings.Cut(text, ".")
	if !found {
		if strings.Count(text, "|") == 2 {
			return 2, text, nil
		}
		return 0, text, nil
	}
	number, err := strconv.Atoi(kind)
	if err != nil {
		return 0, "", errors.New("not an encrypted Bitwarden text")
	}
	return number, rest, nil
}

func decrypt(text string, with key) ([]byte, error) {
	number, rest, err := encryptionType(text)
	if err != nil {
		return nil, err
	}
	parts := strings.Split(rest, "|")
	switch {
	case number == 0 && len(parts) == 2 && with.authentication == nil:
		return decryptCBC(parts[0], parts[1], "", with)
	case number == 2 && len(parts) == 3 && with.authentication != nil:
		return decryptCBC(parts[0], parts[1], parts[2], with)
	case number == 0 && with.authentication != nil, number == 2 && with.authentication == nil:
		return nil, fmt.Errorf("Bitwarden encryption type %d does not fit its key", number)
	case number == 0 || number == 2:
		return nil, fmt.Errorf("Bitwarden encryption type %d with %d parts", number, len(parts))
	}
	return nil, fmt.Errorf("Bitwarden encryption type %d is not supported", number)
}

func decryptCBC(encodedIV, encodedText, encodedMAC string, with key) ([]byte, error) {
	iv, err := base64.StdEncoding.DecodeString(encodedIV)
	if err != nil {
		return nil, err
	}
	text, err := base64.StdEncoding.DecodeString(encodedText)
	if err != nil {
		return nil, err
	}
	if with.authentication != nil {
		mac, err := base64.StdEncoding.DecodeString(encodedMAC)
		if err != nil {
			return nil, err
		}
		check := hmac.New(sha256.New, with.authentication)
		check.Write(iv)
		check.Write(text)
		if !hmac.Equal(check.Sum(nil), mac) {
			return nil, errWrongKey
		}
	}
	block, err := aes.NewCipher(with.encryption)
	if err != nil {
		return nil, err
	}
	if len(iv) != aes.BlockSize || len(text) == 0 || len(text)%aes.BlockSize != 0 {
		return nil, errors.New("an encrypted text of the wrong length")
	}
	plain := make([]byte, len(text))
	cipher.NewCBCDecrypter(block, iv).CryptBlocks(plain, text)
	padding := int(plain[len(plain)-1])
	if padding == 0 || padding > aes.BlockSize {
		return nil, errWrongKey
	}
	return plain[:len(plain)-padding], nil
}

func decryptRSA(text string, with *rsa.PrivateKey) ([]byte, error) {
	number, rest, err := encryptionType(text)
	if err != nil {
		return nil, err
	}
	encrypted, err := base64.StdEncoding.DecodeString(strings.Split(rest, "|")[0])
	if err != nil {
		return nil, err
	}
	switch number {
	case 3:
		return rsa.DecryptOAEP(sha256.New(), nil, with, encrypted, nil)
	case 4:
		return rsa.DecryptOAEP(sha1.New(), nil, with, encrypted, nil)
	}
	return nil, fmt.Errorf("Bitwarden encryption type %d is not supported for an organization key", number)
}

func privateKey(text string, with key) (*rsa.PrivateKey, error) {
	der, err := decrypt(text, with)
	if err != nil {
		return nil, err
	}
	parsed, err := x509.ParsePKCS8PrivateKey(der)
	if err != nil {
		return nil, err
	}
	found, ok := parsed.(*rsa.PrivateKey)
	if !ok {
		return nil, errors.New("the account's private key is not an RSA key")
	}
	return found, nil
}
