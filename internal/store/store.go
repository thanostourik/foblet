package store

import (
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
	"syscall"

	"github.com/thanostourik/foblet/internal/entry"
)

const (
	formatFile  = "format.json"
	entriesDir  = "entries"
	sourceFile  = "source.json"
	sealingNone = "none"
)

type Format struct {
	Version int    `json:"version"`
	Sealing string `json:"sealing"`
}

type Source struct {
	Type       string `json:"type"`
	URL        string `json:"url"`
	Key        string `json:"key"`
	Passphrase string `json:"passphrase"`
}

type record struct {
	Key string `json:"key"`
	entry.Entry
}

// Store reaches its files through an os.Root. Root runs the commands that write here, inside a
// folder that the foblet user owns, and a link planted in that folder must not lead it outside.
type Store struct {
	root *os.Root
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
	s := &Store{root: root}
	if _, err := root.Lstat(formatFile); errors.Is(err, fs.ErrNotExist) {
		return s.write(formatFile, Format{Version: 1, Sealing: sealingNone})
	}
	return nil
}

func Open(dir string) (*Store, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	s := &Store{root: root}
	var format Format
	if _, err := s.read(formatFile, &format); err != nil {
		return nil, err
	}
	if format.Version != 1 || format.Sealing != sealingNone {
		return nil, fmt.Errorf("the store in %s has format %d with sealing %q, which this version of foblet cannot read",
			dir, format.Version, format.Sealing)
	}
	return s, nil
}

func (s *Store) Get(key string) (entry.Entry, bool, error) {
	var found record
	ok, err := s.read(entryFile(key), &found)
	return found.Entry, ok, err
}

func (s *Store) Set(key string, value entry.Entry) error {
	return s.write(entryFile(key), record{Key: key, Entry: value})
}

func (s *Store) Remove(key string) (bool, error) {
	err := s.root.Remove(entryFile(key))
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	return err == nil, err
}

func (s *Store) Keys() ([]string, error) {
	folder, err := s.root.Open(entriesDir)
	if err != nil {
		return nil, err
	}
	defer folder.Close()
	files, err := folder.ReadDir(-1)
	if err != nil {
		return nil, err
	}
	var keys []string
	for _, file := range files {
		if !strings.HasSuffix(file.Name(), ".json") {
			continue
		}
		var found record
		if _, err := s.read(path.Join(entriesDir, file.Name()), &found); err != nil {
			return nil, err
		}
		keys = append(keys, found.Key)
	}
	sort.Strings(keys)
	return keys, nil
}

func (s *Store) Source() (*Source, error) {
	var source Source
	ok, err := s.read(sourceFile, &source)
	if !ok {
		return nil, err
	}
	return &source, nil
}

func (s *Store) SetSource(source Source) error {
	return s.write(sourceFile, source)
}

func entryFile(key string) string {
	sum := sha256.Sum256([]byte(entry.Normalize(key)))
	return path.Join(entriesDir, hex.EncodeToString(sum[:])+".json")
}

func (s *Store) read(name string, into any) (bool, error) {
	data, err := s.root.ReadFile(name)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if err := json.Unmarshal(data, into); err != nil {
		return false, fmt.Errorf("%s in the store: %w", name, err)
	}
	return true, nil
}

func (s *Store) write(name string, value any) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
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
	if err := file.Close(); err != nil {
		return err
	}
	return s.root.Rename(temporary, name)
}
