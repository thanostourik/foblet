package store

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"sort"
	"strings"
	"sync/atomic"
	"syscall"

	"github.com/thanostourik/foblet/internal/entry"
)

const (
	formatFile      = "format.json"
	entriesDir      = "entries"
	sourceFile      = "source.json"
	sealingNone     = "none"
	sealingPassword = "password"
)

type Format struct {
	Version  int           `json:"version"`
	Sealing  string        `json:"sealing"`
	Password *passwordSeal `json:"password,omitempty"`
}

type record struct {
	Key string `json:"key"`
	entry.Entry
}

// Store reaches its files through an os.Root. Root runs the commands that write here, inside a
// folder that the foblet user owns, and a link planted in that folder must not lead it outside.
type Store struct {
	root     *os.Root
	dir      string
	unlocked atomic.Pointer[ecdh.PrivateKey]
}

func Init(dir string, uid, gid int) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := root.Mkdir(entriesDir, 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return err
	}
	for _, folder := range []string{".", entriesDir} {
		opened, err := root.OpenFile(folder, os.O_RDONLY|syscall.O_DIRECTORY, 0)
		if err != nil {
			return err
		}
		err = errors.Join(opened.Chmod(0o700), opened.Chown(uid, gid), opened.Close())
		if err != nil {
			return err
		}
	}
	s := &Store{root: root, dir: dir}
	if _, err := root.Lstat(formatFile); errors.Is(err, fs.ErrNotExist) {
		return s.writeFormat(Format{Version: 1, Sealing: sealingNone})
	}
	return nil
}

func Open(dir string) (*Store, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	s := &Store{root: root, dir: dir}
	if _, err := s.format(); err != nil {
		return nil, err
	}
	return s, nil
}

func (s *Store) format() (Format, error) {
	var format Format
	data, err := s.root.ReadFile(formatFile)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return format, err
	}
	if err == nil {
		if err := json.Unmarshal(data, &format); err != nil {
			return format, fmt.Errorf("%s in the store: %w", formatFile, err)
		}
	}
	known := format.Sealing == sealingNone || format.Sealing == sealingPassword && format.Password != nil
	if format.Version != 1 || !known {
		return format, fmt.Errorf("the store in %s has format %d with sealing %q, which this version of foblet cannot read",
			s.dir, format.Version, format.Sealing)
	}
	return format, nil
}

func (s *Store) writeFormat(format Format) error {
	data, err := json.Marshal(format)
	if err != nil {
		return err
	}
	return s.writeFile(formatFile, data)
}

func (s *Store) Sealed() (bool, error) {
	format, err := s.format()
	return format.Sealing == sealingPassword, err
}

func (s *Store) opener() (*ecdh.PrivateKey, error) {
	format, err := s.format()
	if err != nil {
		return nil, err
	}
	if format.Sealing != sealingPassword {
		return nil, nil
	}
	private := s.unlocked.Load()
	if private == nil || !bytes.Equal(private.PublicKey().Bytes(), format.Password.PublicKey) {
		return nil, ErrLocked
	}
	return private, nil
}

func (s *Store) Get(key string) (entry.Entry, bool, error) {
	var found record
	ok, err := s.read(entryFile(key), &found)
	return found.Entry, ok, err
}

func (s *Store) Set(key string, value entry.Entry) error {
	return s.exclusive(func() error { return s.write(entryFile(key), record{Key: key, Entry: value}) })
}

func (s *Store) Remove(key string) (bool, error) {
	removed := false
	err := s.exclusive(func() error {
		err := s.root.Remove(entryFile(key))
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		removed = true
		folder, err := s.root.Open(entriesDir)
		if err != nil {
			return err
		}
		defer folder.Close()
		return folder.Sync()
	})
	return removed, err
}

func (s *Store) exclusive(change func() error) error {
	folder, err := s.root.Open(".")
	if err != nil {
		return err
	}
	defer folder.Close()
	if err := syscall.Flock(int(folder.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	return change()
}

func (s *Store) Keys() ([]string, error) {
	if _, err := s.opener(); err != nil {
		return nil, err
	}
	names, err := s.entryFiles()
	if err != nil {
		return nil, err
	}
	var keys []string
	for _, name := range names {
		var found record
		ok, err := s.read(name, &found)
		if err != nil {
			return nil, err
		}
		if ok {
			keys = append(keys, found.Key)
		}
	}
	sort.Strings(keys)
	return keys, nil
}

func (s *Store) entryFiles() ([]string, error) {
	folder, err := s.root.Open(entriesDir)
	if err != nil {
		return nil, err
	}
	defer folder.Close()
	files, err := folder.ReadDir(-1)
	if err != nil {
		return nil, err
	}
	var names []string
	for _, file := range files {
		if strings.HasSuffix(file.Name(), ".json") {
			names = append(names, path.Join(entriesDir, file.Name()))
		}
	}
	return names, nil
}

func (s *Store) Source() ([]byte, error) {
	var saved json.RawMessage
	ok, err := s.read(sourceFile, &saved)
	if !ok {
		return nil, err
	}
	return saved, nil
}

func (s *Store) HasSource() (bool, error) {
	_, err := s.root.Stat(sourceFile)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	return err == nil, err
}

func (s *Store) SetSource(saved []byte) error {
	return s.exclusive(func() error { return s.write(sourceFile, json.RawMessage(saved)) })
}

func entryFile(key string) string {
	sum := sha256.Sum256([]byte(entry.Normalize(key)))
	return path.Join(entriesDir, hex.EncodeToString(sum[:])+".json")
}

func (s *Store) read(name string, into any) (bool, error) {
	private, err := s.opener()
	if err != nil {
		return false, err
	}
	data, err := s.root.ReadFile(name)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if data, err = openFile(private, name, data); errors.Is(err, ErrLocked) {
		return false, err
	} else if err != nil {
		return false, fmt.Errorf("%s in the store: %w", name, err)
	}
	if err := json.Unmarshal(data, into); err != nil {
		return false, fmt.Errorf("%s in the store: %w", name, err)
	}
	return true, nil
}

func (s *Store) write(name string, value any) error {
	format, err := s.format()
	if err != nil {
		return err
	}
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	if format.Sealing == sealingPassword {
		if data, err = sealFile(format.Password.PublicKey, name, data); err != nil {
			return err
		}
	}
	return s.writeFile(name, data)
}

func (s *Store) writeFile(name string, data []byte) error {
	suffix := make([]byte, 8)
	rand.Read(suffix)
	temporary := name + ".new-" + hex.EncodeToString(suffix)
	file, err := s.root.OpenFile(temporary, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	defer s.root.Remove(temporary)
	defer file.Close()
	if _, err := file.Write(data); err != nil {
		return err
	}
	// root writes these files, and the service reads them as the folder's owner
	folder, err := s.root.Stat(".")
	if err != nil {
		return err
	}
	owner := folder.Sys().(*syscall.Stat_t)
	if err := file.Chown(int(owner.Uid), int(owner.Gid)); err != nil {
		return err
	}
	if err := file.Sync(); err != nil {
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	if err := s.root.Rename(temporary, name); err != nil {
		return err
	}
	parent, err := s.root.Open(path.Dir(name))
	if err != nil {
		return err
	}
	defer parent.Close()
	return parent.Sync()
}
