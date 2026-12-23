package signer

import (
	"bytes"
	"context"
	"crypto/x509"
	"errors"
	"fmt"
	"log"
	"net"
	"strings"
	"sync"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/agent"

	"github.com/thanostourik/foblet/internal/activity"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/peer"
)

type KeyStatus struct {
	Name        string
	From        string
	Type        string
	Fingerprint string
	PublicKey   string
	Error       string
}

type Signer struct {
	names  []string
	lookup entry.Lookup

	mu     sync.Mutex
	parsed map[string]parsedKey
}

type parsedKey struct {
	source entry.Entry
	signer ssh.Signer
	err    error
}

func New(names []string, lookup entry.Lookup) *Signer {
	return &Signer{names: names, lookup: lookup, parsed: map[string]parsedKey{}}
}

func (s *Signer) Serve(conn net.Conn, allowedUID int) {
	defer conn.Close()
	caller, err := peer.UnixCaller(conn)
	if err != nil {
		log.Printf("signer: refused a connection: %v", err)
		return
	}
	if caller.UID != allowedUID {
		log.Printf("signer: refused a connection from user id %d", caller.UID)
		return
	}
	agent.ServeAgent(connection{Signer: s, caller: caller}, conn)
}

type connection struct {
	*Signer
	caller peer.Caller
}

func (s *Signer) Status(ctx context.Context) []KeyStatus {
	statuses := make([]KeyStatus, 0, len(s.names))
	for _, name := range s.names {
		status := KeyStatus{Name: name}
		key, from, err := s.load(ctx, name)
		status.From = from
		if err != nil {
			status.Error = err.Error()
		} else {
			status.Type = key.PublicKey().Type()
			status.Fingerprint = ssh.FingerprintSHA256(key.PublicKey())
			status.PublicKey = strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key.PublicKey()))) + " " + name
		}
		statuses = append(statuses, status)
	}
	return statuses
}

func (s *Signer) load(ctx context.Context, name string) (ssh.Signer, string, error) {
	found, from, err := s.lookup(ctx, name)
	if err != nil {
		return nil, "", err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	cached, ok := s.parsed[name]
	if !ok || cached.source != found {
		cached = parsedKey{source: found}
		cached.signer, cached.err = parse(found)
		s.parsed[name] = cached
	}
	return cached.signer, from, cached.err
}

func parse(found entry.Entry) (ssh.Signer, error) {
	if strings.TrimSpace(found.Note) == "" {
		return nil, errors.New("the entry's note is empty: it must hold the private key text")
	}
	text := []byte(strings.TrimSpace(found.Note) + "\n")
	key, err := ssh.ParsePrivateKey(text)
	var locked *ssh.PassphraseMissingError
	if errors.As(err, &locked) {
		if found.Secret == "" {
			return nil, errors.New("the key has a passphrase, and the entry's secret, which must hold it, is empty")
		}
		key, err = ssh.ParsePrivateKeyWithPassphrase(text, []byte(found.Secret))
		if errors.Is(err, x509.IncorrectPasswordError) {
			return nil, errors.New("the entry's secret is not the key's passphrase")
		}
	}
	if err != nil {
		return nil, fmt.Errorf("the entry's note is not a private key that can be read: %w", err)
	}
	return key, nil
}

func (s *Signer) List() ([]*agent.Key, error) {
	var keys []*agent.Key
	for _, name := range s.names {
		key, _, err := s.load(context.Background(), name)
		if err != nil {
			log.Printf("signer: key %q: %v", name, err)
			continue
		}
		public := key.PublicKey()
		keys = append(keys, &agent.Key{Format: public.Type(), Blob: public.Marshal(), Comment: name})
	}
	return keys, nil
}

func (c connection) Sign(key ssh.PublicKey, data []byte) (*ssh.Signature, error) {
	return c.SignWithFlags(key, data, 0)
}

func (c connection) SignWithFlags(key ssh.PublicKey, data []byte, flags agent.SignatureFlags) (*ssh.Signature, error) {
	name, signature, err := c.sign(key, data, flags)
	if err != nil {
		return nil, err
	}
	activity.Used(append([]any{"program", c.caller.Program, "pid", c.caller.PID, "key", activity.EntryKey(name)}, purpose(data)...)...)
	return signature, nil
}

func (s *Signer) sign(key ssh.PublicKey, data []byte, flags agent.SignatureFlags) (string, *ssh.Signature, error) {
	wanted := key.Marshal()
	for _, name := range s.names {
		candidate, _, err := s.load(context.Background(), name)
		if err != nil || !bytes.Equal(candidate.PublicKey().Marshal(), wanted) {
			continue
		}
		algorithm := ""
		switch {
		case flags&agent.SignatureFlagRsaSha512 != 0:
			algorithm = ssh.KeyAlgoRSASHA512
		case flags&agent.SignatureFlagRsaSha256 != 0:
			algorithm = ssh.KeyAlgoRSASHA256
		}
		if algorithmSigner, ok := candidate.(ssh.AlgorithmSigner); ok && algorithm != "" {
			signature, err := algorithmSigner.SignWithAlgorithm(nil, data, algorithm)
			return name, signature, err
		}
		signature, err := candidate.Sign(nil, data)
		return name, signature, err
	}
	return "", nil, errors.New("foblet has no such key")
}

var errSignOnly = errors.New("foblet only lists its keys and signs with them")

func (s *Signer) Add(agent.AddedKey) error       { return errSignOnly }
func (s *Signer) Remove(ssh.PublicKey) error     { return errSignOnly }
func (s *Signer) RemoveAll() error               { return errSignOnly }
func (s *Signer) Lock([]byte) error              { return errSignOnly }
func (s *Signer) Unlock([]byte) error            { return errSignOnly }
func (s *Signer) Signers() ([]ssh.Signer, error) { return nil, errSignOnly }
func (s *Signer) Extension(string, []byte) ([]byte, error) {
	return nil, agent.ErrExtensionUnsupported
}
