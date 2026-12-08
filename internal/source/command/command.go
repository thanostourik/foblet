package command

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/entry"
)

const (
	runFor         = 30 * time.Second
	maxOutput      = 16 << 20
	maxErrorOutput = 64 << 10
	refusedStatus  = 77
)

type Settings struct {
	Type    string `json:"type"`
	Program string `json:"program"`
	Secret  string `json:"secret,omitempty"`
}

type Fetcher struct {
	settings Settings
}

func Open(saved []byte) (*Fetcher, string, error) {
	var settings Settings
	if err := json.Unmarshal(saved, &settings); err != nil {
		return nil, "", err
	}
	return &Fetcher{settings: settings}, settings.Program, nil
}

type refusedError struct{ error }

func (refusedError) Refused() bool { return true }

type output struct {
	Items []struct {
		Name     string   `json:"name"`
		URIs     []string `json:"uris"`
		Username string   `json:"username"`
		Secret   string   `json:"secret"`
		Note     string   `json:"note"`
	} `json:"items"`
}

func (f *Fetcher) Fetch(ctx context.Context) ([]entry.Item, int, error) {
	program := f.settings.Program
	if err := CheckProgram(program); err != nil {
		return nil, 0, err
	}
	ctx, cancel := context.WithTimeout(ctx, runFor)
	defer cancel()
	run := exec.CommandContext(ctx, program, "list")
	run.Dir = "/"
	run.Env = []string{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"}
	run.Stdin = strings.NewReader(f.settings.Secret)
	stderr := &cappedBuffer{limit: maxErrorOutput}
	run.Stderr = stderr
	run.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if os.Geteuid() == 0 {
		credential, err := serviceUser()
		if err != nil {
			return nil, 0, err
		}
		run.SysProcAttr.Credential = credential
	}
	run.Cancel = func() error { return syscall.Kill(-run.Process.Pid, syscall.SIGKILL) }
	run.WaitDelay = time.Second
	stdout, err := run.StdoutPipe()
	if err != nil {
		return nil, 0, err
	}
	if err := run.Start(); err != nil {
		return nil, 0, fmt.Errorf("the source program %s cannot be started: %w", program, err)
	}
	printed, readErr := io.ReadAll(io.LimitReader(stdout, maxOutput+1))
	err = run.Wait()
	lastLine := ""
	for _, line := range strings.Split(stderr.String(), "\n") {
		if line = strings.TrimSpace(line); line != "" {
			log.Printf("command: %s", line)
			lastLine = line
		}
	}
	var exited *exec.ExitError
	switch {
	case ctx.Err() == context.DeadlineExceeded:
		return nil, 0, fmt.Errorf("the source program %s did not finish within 30 seconds", program)
	case errors.As(err, &exited) && exited.ExitCode() == refusedStatus:
		return nil, 0, refusedError{fmt.Errorf("the source program %s refused: %s", program, orStatus(lastLine, err))}
	case err != nil:
		return nil, 0, fmt.Errorf("the source program %s failed: %s", program, orStatus(lastLine, err))
	case readErr != nil:
		return nil, 0, fmt.Errorf("the output of the source program %s cannot be read: %w", program, readErr)
	case len(printed) > maxOutput:
		return nil, 0, fmt.Errorf("the source program %s printed more than 16 MB", program)
	}
	var parsed output
	decoder := json.NewDecoder(bytes.NewReader(printed))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&parsed); err != nil {
		return nil, 0, fmt.Errorf("the source program %s printed something other than its items as JSON: %w", program, err)
	}
	items := []entry.Item{}
	unreadable := 0
	for number, found := range parsed.Items {
		if found.Name == "" && len(found.URIs) == 0 {
			log.Printf("command: item %d is left out, it has neither a name nor a URI", number+1)
			unreadable++
			continue
		}
		item := entry.Item{Name: found.Name, URIs: found.URIs}
		item.Username, item.Secret, item.Note = found.Username, found.Secret, found.Note
		items = append(items, item)
	}
	return items, unreadable, nil
}

func serviceUser() (*syscall.Credential, error) {
	found, err := user.Lookup(config.ServiceUser)
	if err != nil {
		return nil, fmt.Errorf("the source program runs as the user %q: %w", config.ServiceUser, err)
	}
	uid, err := strconv.ParseUint(found.Uid, 10, 32)
	if err != nil {
		return nil, err
	}
	gid, err := strconv.ParseUint(found.Gid, 10, 32)
	if err != nil {
		return nil, err
	}
	return &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid), Groups: []uint32{}}, nil
}

func orStatus(line string, err error) string {
	if line == "" {
		return err.Error()
	}
	return line
}

type cappedBuffer struct {
	bytes.Buffer
	limit int
}

func (b *cappedBuffer) Write(data []byte) (int, error) {
	if room := b.limit - b.Len(); room > 0 {
		b.Buffer.Write(data[:min(room, len(data))])
	}
	return len(data), nil
}

func CheckProgram(program string) error {
	if !filepath.IsAbs(program) {
		return fmt.Errorf("the source program must be given by its full path, not %q", program)
	}
	given := filepath.Clean(program)
	for at := given; ; at = filepath.Dir(at) {
		info, err := os.Lstat(at)
		if err != nil {
			return err
		}
		if err := onlyRootChanges(at, info); err != nil {
			return err
		}
		if at == "/" {
			break
		}
	}
	resolved, err := filepath.EvalSymlinks(given)
	if err != nil {
		return err
	}
	for at := resolved; ; at = filepath.Dir(at) {
		info, err := os.Stat(at)
		if err != nil {
			return err
		}
		if err := onlyRootChanges(at, info); err != nil {
			return err
		}
		if at == "/" {
			break
		}
	}
	info, err := os.Stat(resolved)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0o111 == 0 {
		return fmt.Errorf("the source program %s is not an executable file", program)
	}
	return nil
}

func onlyRootChanges(at string, info os.FileInfo) error {
	if owner := info.Sys().(*syscall.Stat_t).Uid; owner != 0 {
		return fmt.Errorf("foblet runs only a source program that only root can change, and %s belongs to uid %d", at, owner)
	}
	if info.Mode()&os.ModeSymlink == 0 && info.Mode().Perm()&0o022 != 0 {
		return fmt.Errorf("foblet runs only a source program that only root can change, and users other than root can write to %s", at)
	}
	return nil
}
