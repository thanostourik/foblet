package store

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hpke"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"path"
	"strings"

	"golang.org/x/crypto/argon2"
)

var (
	ErrLocked        = errors.New(`the store is sealed and foblet is locked: run "sudo foblet unlock"`)
	ErrNotSealed     = errors.New("the store is not sealed")
	ErrWrongPassword = errors.New("wrong password")
)

var privateKeyLabel = []byte("foblet store private key")

type passwordSeal struct {
	PublicKey  []byte `json:"public_key"`
	PrivateKey []byte `json:"private_key"`
	Salt       []byte `json:"salt"`
	Time       uint32 `json:"time"`
	Memory     uint32 `json:"memory"`
	Threads    uint8  `json:"threads"`
}

type sealedFile struct {
	Sealed []byte `json:"sealed"`
}

func newPasswordSeal(private *ecdh.PrivateKey, password string) (*passwordSeal, error) {
	seal := &passwordSeal{PublicKey: private.PublicKey().Bytes(), Salt: make([]byte, 16), Time: 3, Memory: 64 * 1024, Threads: 4}
	rand.Read(seal.Salt)
	aead, err := seal.cipher(password)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	rand.Read(nonce)
	seal.PrivateKey = aead.Seal(nonce, nonce, private.Bytes(), privateKeyLabel)
	return seal, nil
}

func (seal *passwordSeal) cipher(password string) (cipher.AEAD, error) {
	key := argon2.IDKey([]byte(password), seal.Salt, seal.Time, seal.Memory, seal.Threads, 32)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

func (seal *passwordSeal) open(password string) (*ecdh.PrivateKey, error) {
	aead, err := seal.cipher(password)
	if err != nil {
		return nil, err
	}
	if len(seal.PrivateKey) < aead.NonceSize() {
		return nil, errors.New("the store's sealed key is damaged")
	}
	nonce, sealed := seal.PrivateKey[:aead.NonceSize()], seal.PrivateKey[aead.NonceSize():]
	opened, err := aead.Open(nil, nonce, sealed, privateKeyLabel)
	if err != nil {
		return nil, ErrWrongPassword
	}
	private, err := ecdh.X25519().NewPrivateKey(opened)
	if err != nil {
		return nil, err
	}
	if !bytes.Equal(private.PublicKey().Bytes(), seal.PublicKey) {
		return nil, errors.New("the store's sealed key does not match its public key")
	}
	return private, nil
}

func sealFile(public []byte, name string, plain []byte) ([]byte, error) {
	key, err := ecdh.X25519().NewPublicKey(public)
	if err != nil {
		return nil, err
	}
	recipient, err := hpke.NewDHKEMPublicKey(key)
	if err != nil {
		return nil, err
	}
	sealed, err := hpke.Seal(recipient, hpke.HKDFSHA256(), hpke.AES256GCM(), []byte(name), plain)
	if err != nil {
		return nil, err
	}
	return json.Marshal(sealedFile{Sealed: sealed})
}

// openFile passes a plain file through: a seal or unseal that stopped half way leaves some. A
// sealed file with no key is locked even when the format said the store was not sealed: seal may
// have written both since.
func openFile(private *ecdh.PrivateKey, name string, data []byte) ([]byte, error) {
	var file sealedFile
	if err := json.Unmarshal(data, &file); err != nil {
		return nil, err
	}
	if file.Sealed == nil {
		return data, nil
	}
	if private == nil {
		return nil, ErrLocked
	}
	key, err := hpke.NewDHKEMPrivateKey(private)
	if err != nil {
		return nil, err
	}
	return hpke.Open(key, hpke.HKDFSHA256(), hpke.AES256GCM(), []byte(name), file.Sealed)
}

func (s *Store) Unlock(password string) error {
	format, err := s.format()
	if err != nil {
		return err
	}
	if format.Sealing != sealingPassword {
		return ErrNotSealed
	}
	private, err := format.Password.open(password)
	if err != nil {
		return err
	}
	s.unlocked.Store(private)
	return nil
}

// Seal writes the format first and Unseal writes it last: a sealed store reads plain files too, so
// a store left half way by either works, and running the same command again finishes it.
func (s *Store) Seal(password string) error {
	return s.exclusive(func() error { return s.seal(password) })
}

func (s *Store) seal(password string) error {
	format, err := s.format()
	if err != nil {
		return err
	}
	if format.Sealing == sealingPassword {
		if err := s.Unlock(password); err != nil {
			return err
		}
	} else {
		private, err := ecdh.X25519().GenerateKey(rand.Reader)
		if err != nil {
			return err
		}
		seal, err := newPasswordSeal(private, password)
		if err != nil {
			return err
		}
		format = Format{Version: 1, Sealing: sealingPassword, Password: seal}
		if err := s.writeFormat(format); err != nil {
			return err
		}
		s.unlocked.Store(private)
	}
	if err := s.rewrite(format.Password.PublicKey); err != nil {
		return fmt.Errorf(`the store is only partly sealed, run "sudo foblet seal" again: %w`, err)
	}
	return nil
}

func (s *Store) Unseal(password string) error {
	return s.exclusive(func() error {
		if err := s.Unlock(password); err != nil {
			return err
		}
		err := s.rewrite(nil)
		if err == nil {
			err = s.writeFormat(Format{Version: 1, Sealing: sealingNone})
		}
		if err != nil {
			return fmt.Errorf(`the store is only partly unsealed, run "sudo foblet unseal" again: %w`, err)
		}
		return nil
	})
}

func (s *Store) rewrite(public []byte) error {
	if err := s.removeUnfinished(); err != nil {
		return err
	}
	names, err := s.files()
	if err != nil {
		return err
	}
	for _, name := range names {
		var plain json.RawMessage
		found, err := s.read(name, &plain)
		if err != nil {
			return err
		}
		if !found {
			continue
		}
		data := []byte(plain)
		if public != nil {
			if data, err = sealFile(public, name, data); err != nil {
				return err
			}
		}
		if err := s.writeFile(name, data); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) removeUnfinished() error {
	for _, folder := range []string{".", entriesDir} {
		opened, err := s.root.Open(folder)
		if err != nil {
			return err
		}
		files, err := opened.ReadDir(-1)
		opened.Close()
		if err != nil {
			return err
		}
		for _, file := range files {
			if strings.Contains(file.Name(), ".new-") {
				if err := s.root.Remove(path.Join(folder, file.Name())); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

func (s *Store) files() ([]string, error) {
	names, err := s.entryFiles()
	if err != nil {
		return nil, err
	}
	if _, err := s.root.Lstat(sourceFile); err == nil {
		names = append(names, sourceFile)
	} else if !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	return names, nil
}

func (s *Store) CheckSealed() error {
	names, err := s.files()
	if err != nil {
		return err
	}
	plain := 0
	for _, name := range names {
		data, err := s.root.ReadFile(name)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		var file sealedFile
		if err := json.Unmarshal(data, &file); err != nil {
			return fmt.Errorf("%s in the store: %w", name, err)
		}
		if file.Sealed == nil {
			plain++
		}
	}
	if plain > 0 {
		return fmt.Errorf(`the store has files that are not sealed (%d): run "sudo foblet seal" again`, plain)
	}
	return nil
}
