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
	checked, err := CheckProgram(program)
	if err != nil {
		return nil, 0, err
	}
	ctx, cancel := context.WithTimeout(ctx, runFor)
	defer cancel()
	run := exec.CommandContext(ctx, checked, "list")
	run.Dir = "/"
	run.Env = []string{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"}
	run.Stdin = strings.NewReader(f.settings.Secret)
	stdout := &headBuffer{limit: maxOutput}
	stderr := &tailBuffer{limit: maxErrorOutput}
	run.Stdout, run.Stderr = stdout, stderr
	run.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if os.Geteuid() == 0 {
		credential, err := serviceUser()
		if err != nil {
			return nil, 0, err
		}
		run.SysProcAttr.Credential = credential
	}
	run.Cancel = func() error { return syscall.Kill(-run.Process.Pid, syscall.SIGKILL) }
	run.WaitDelay = time.Second
	if err := run.Start(); err != nil {
		return nil, 0, fmt.Errorf("the source program %s cannot be started: %w", program, err)
	}
	err = run.Wait()
	_ = syscall.Kill(-run.Process.Pid, syscall.SIGKILL)
	lastLine := ""
	for _, line := range strings.Split(stderr.kept.String(), "\n") {
		if line = strings.TrimSpace(line); line != "" {
			log.Printf("command: %s", line)
			lastLine = line
		}
	}
	var exited *exec.ExitError
	switch {
	case ctx.Err() == context.DeadlineExceeded && (run.ProcessState == nil || !run.ProcessState.Success()):
		return nil, 0, fmt.Errorf("the source program %s did not finish within 30 seconds", program)
	case errors.As(err, &exited) && exited.ExitCode() == refusedStatus:
		return nil, 0, refusedError{fmt.Errorf("the source program %s refused: %s", program, orStatus(lastLine, err))}
	// after a successful exit, Wait can still report a child holding the output or the time limit
	case err != nil && (run.ProcessState == nil || !run.ProcessState.Success()):
		return nil, 0, fmt.Errorf("the source program %s failed: %s", program, orStatus(lastLine, err))
	case stdout.cut:
		return nil, 0, fmt.Errorf("the source program %s printed more than 16 MB", program)
	}
	var parsed output
	decoder := json.NewDecoder(bytes.NewReader(stdout.data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&parsed); err != nil {
		return nil, 0, fmt.Errorf("the source program %s printed something other than its items as JSON: %w", program, err)
	}
	if _, err := decoder.Token(); err != io.EOF {
		return nil, 0, fmt.Errorf("the source program %s printed something after its items", program)
	}
	if parsed.Items == nil {
		return nil, 0, fmt.Errorf("the source program %s printed no \"items\" list", program)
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
	names, err := found.GroupIds()
	if err != nil {
		return nil, err
	}
	groups := []uint32{}
	for _, name := range names {
		group, err := strconv.ParseUint(name, 10, 32)
		if err != nil {
			return nil, err
		}
		groups = append(groups, uint32(group))
	}
	return &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid), Groups: groups}, nil
}

func orStatus(line string, err error) string {
	if line == "" {
		return err.Error()
	}
	return line
}

type headBuffer struct {
	data  []byte
	limit int
	cut   bool
}

func (b *headBuffer) Write(data []byte) (int, error) {
	kept := data
	if room := b.limit - len(b.data); len(kept) > room {
		kept, b.cut = kept[:room], true
	}
	b.data = append(b.data, kept...)
	return len(data), nil
}

type tailBuffer struct {
	kept  bytes.Buffer
	limit int
}

func (b *tailBuffer) Write(data []byte) (int, error) {
	b.kept.Write(data)
	if over := b.kept.Len() - b.limit; over > 0 {
		b.kept.Next(over)
	}
	return len(data), nil
}

func CheckProgram(program string) (string, error) {
	if !filepath.IsAbs(program) {
		return "", fmt.Errorf("the source program must be given by its full path, not %q", program)
	}
	info, err := os.Lstat("/")
	if err != nil {
		return "", err
	}
	if err := onlyRootChanges("/", info); err != nil {
		return "", err
	}
	resolved, rest, links := "/", strings.Split(program, "/"), 0
	for len(rest) > 0 {
		name := rest[0]
		rest = rest[1:]
		if name == "" || name == "." {
			continue
		}
		at := filepath.Join(resolved, name)
		info, err := os.Lstat(at)
		if err != nil {
			return "", err
		}
		if err := onlyRootChanges(at, info); err != nil {
			return "", err
		}
		if info.Mode()&os.ModeSymlink == 0 {
			resolved = at
			continue
		}
		if links++; links > 40 {
			return "", fmt.Errorf("the source program %s goes through too many symbolic links", program)
		}
		target, err := os.Readlink(at)
		if err != nil {
			return "", err
		}
		if filepath.IsAbs(target) {
			resolved = "/"
		}
		rest = append(strings.Split(target, "/"), rest...)
	}
	info, err = os.Stat(resolved)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0o111 == 0 {
		return "", fmt.Errorf("the source program %s is not an executable file", program)
	}
	return resolved, nil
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
