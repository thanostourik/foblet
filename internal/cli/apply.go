package cli

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/service"
)

const (
	sshConfigPath     = "/etc/ssh/ssh_config.d/50-foblet.conf"
	sshMainConfigPath = "/etc/ssh/ssh_config"
	gitConfigPath     = "/etc/foblet/gitconfig"
	gitMainConfigPath = "/etc/gitconfig"
	signingKeyPath    = "/etc/foblet/signing-key.pub"
	sshKeygenPath     = "/usr/local/lib/foblet/ssh-keygen"
	userUnitDropIns   = "/etc/systemd/system/user@*.service.d/foblet.conf"
)

func apply(args []string) error {
	if len(args) != 0 {
		return errors.New("usage: sudo foblet apply")
	}
	if err := needRoot("apply"); err != nil {
		return err
	}
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	signs := len(cfg.SSH.Keys) > 0

	sshConfig := fmt.Sprintf("Match localuser %s\n    IdentityAgent %s\n", cfg.User, config.SSHSocket)
	if err := keep(signs, sshConfigPath, sshConfig, 0o644); err != nil {
		return err
	}
	// git signs with ssh-keygen, which finds a signer only through SSH_AUTH_SOCK: this sets
	// the variable for that one process, and only for the user
	sshKeygen := fmt.Sprintf("#!/bin/sh\n[ \"$(id -u)\" = \"%d\" ] && export SSH_AUTH_SOCK=%s\nexec ssh-keygen \"$@\"\n", cfg.UID, config.SSHSocket)
	if err := keep(signs, sshKeygenPath, sshKeygen, 0o755); err != nil {
		return err
	}
	if err := startUserServicesAfterFoblet(cfg.UID); err != nil {
		return err
	}
	if err := reloadService(); err != nil {
		return err
	}

	signingKeyErr := writeSigningKey(cfg)
	_, statErr := os.Stat(signingKeyPath)
	if err := writeGitConfig(cfg, statErr == nil); err != nil {
		return err
	}
	if signs && !sshReadsFolder() {
		return fmt.Errorf("%s does not read /etc/ssh/ssh_config.d/: add \"Include /etc/ssh/ssh_config.d/*.conf\" as its first line", sshMainConfigPath)
	}
	return signingKeyErr
}

func keep(wanted bool, path, text string, mode fs.FileMode) error {
	if !wanted {
		_, err := removeFile(path)
		return err
	}
	_, err := writeFile(path, text, mode)
	return err
}

func startUserServicesAfterFoblet(uid int) error {
	wanted := fmt.Sprintf("/etc/systemd/system/user@%d.service.d/foblet.conf", uid)
	changed, err := writeFile(wanted, "[Unit]\nAfter=foblet.service\n", 0o644)
	if err != nil {
		return err
	}
	others, err := filepath.Glob(userUnitDropIns)
	if err != nil {
		return err
	}
	for _, path := range others {
		if path == wanted {
			continue
		}
		if _, err := removeFile(path); err != nil {
			return err
		}
		changed = true
	}
	if !changed {
		return nil
	}
	return run("systemctl", "daemon-reload")
}

func reloadService() error {
	var reloaded struct{}
	err := call(http.MethodPost, "/reload", &reloaded)
	if errors.Is(err, errNotRunning) {
		if err := run("systemctl", "restart", "foblet.service"); err != nil {
			return err
		}
		// the service has just read everything: this call only waits for Passbolt's first answer
		err = call(http.MethodPost, "/reload", &reloaded)
	}
	return err
}

func writeSigningKey(cfg *config.Config) error {
	if len(cfg.SSH.Keys) == 0 {
		_, err := removeFile(signingKeyPath)
		return err
	}
	var now service.Status
	if err := call(http.MethodGet, "/status", &now); err != nil {
		return err
	}
	for _, key := range now.Keys {
		if key.Name != cfg.SSH.Keys[0] {
			continue
		}
		if key.Error != "" {
			// The file of the same key from an earlier run stays: signing should not stop because
			// Passbolt was away during apply. The file ends with the key's name.
			if saved, _ := os.ReadFile(signingKeyPath); !strings.HasSuffix(strings.TrimSpace(string(saved)), " "+key.Name) {
				if _, err := removeFile(signingKeyPath); err != nil {
					return err
				}
			}
			return fmt.Errorf("git is not set up to sign yet, because the key %q is not loaded: %s\n        Run \"sudo foblet apply\" again when \"foblet status\" shows the key", key.Name, key.Error)
		}
		_, err := writeFile(signingKeyPath, key.PublicKey+"\n", 0o644)
		return err
	}
	return fmt.Errorf("the service does not know the key %q", cfg.SSH.Keys[0])
}

func writeGitConfig(cfg *config.Config, hasSigningKey bool) error {
	var text strings.Builder
	if len(cfg.SSH.Keys) > 0 {
		fmt.Fprintf(&text, "[gpg \"ssh\"]\n\tprogram = %s\n", sshKeygenPath)
	}
	if hasSigningKey {
		fmt.Fprintf(&text, "[gpg]\n\tformat = ssh\n[user]\n\tsigningkey = %s\n", signingKeyPath)
		if cfg.SSH.SignCommits {
			text.WriteString("[commit]\n\tgpgsign = true\n")
		}
	}
	for _, name := range cfg.AddressNames() {
		address := cfg.Addresses[name]
		if address.Git {
			fmt.Fprintf(&text, "[url \"%s/\"]\n\tinsteadOf = %s/\n", address.Local(), address.LoginKey())
		}
	}
	if _, err := writeFile(gitConfigPath, text.String(), 0o644); err != nil {
		return err
	}
	main, err := os.ReadFile(gitMainConfigPath)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if bytes.Contains(main, []byte(gitConfigPath)) {
		return nil
	}
	if len(main) > 0 && !bytes.HasSuffix(main, []byte("\n")) {
		main = append(main, '\n')
	}
	main = append(main, "[include]\n\tpath = "+gitConfigPath+"\n"...)
	_, err = writeFile(gitMainConfigPath, string(main), 0o644)
	return err
}

func sshReadsFolder() bool {
	main, err := os.ReadFile(sshMainConfigPath)
	if err != nil {
		return true
	}
	for _, line := range strings.Split(string(main), "\n") {
		line = strings.ToLower(strings.TrimSpace(line))
		if strings.HasPrefix(line, "include") && strings.Contains(line, "ssh_config.d/") {
			return true
		}
	}
	return false
}
