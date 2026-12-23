package cli

import (
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/module"
	"github.com/thanostourik/foblet/internal/store"
)

const (
	binaryPath = "/usr/local/bin/foblet"
	unitPath   = "/etc/systemd/system/foblet.service"
)

const unit = `[Unit]
Description=foblet: credentials that programs can use but not read
Documentation=https://github.com/thanostourik/foblet
After=network.target

[Service]
Type=notify
User=foblet
Group=foblet
ExecStart=/usr/local/bin/foblet serve
RuntimeDirectory=foblet
RuntimeDirectoryMode=0755
Restart=on-failure
RestartSec=2
UMask=0077
LimitCORE=0
MemorySwapMax=0
LimitNOFILE=65536
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
ProtectKernelLogs=yes
ProtectClock=yes
ProtectHostname=yes
CapabilityBoundingSet=
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
RestrictSUIDSGID=yes
RestrictNamespaces=yes
RestrictRealtime=yes
RemoveIPC=yes
LockPersonality=yes
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM

[Install]
WantedBy=multi-user.target
`

func install(args []string) error {
	flags := flag.NewFlagSet("install", flag.ContinueOnError)
	devUser := flags.String("user", os.Getenv("SUDO_USER"), "the user who may use the credentials")
	if rest, err := parse(flags, args); err != nil || len(rest) != 0 {
		return errors.New("usage: sudo foblet install [--user <name>]")
	}
	if err := needRoot("install"); err != nil {
		return err
	}
	// before the program is replaced: a running service whose config this version refuses would not start again
	if _, err := os.Stat(config.Path); !errors.Is(err, fs.ErrNotExist) {
		if _, err := config.Load(); err != nil {
			return err
		}
	}
	if _, err := module.Load(config.ModulesDir); err != nil {
		return err
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	program, err := os.ReadFile(self)
	if err != nil {
		return err
	}
	serviceUser, err := user.Lookup(config.ServiceUser)
	if err != nil {
		if err := run("useradd", "--system", "--user-group", "--home-dir", config.StoreDir, "--no-create-home",
			"--shell", "/usr/sbin/nologin", config.ServiceUser); err != nil {
			return err
		}
		if serviceUser, err = user.Lookup(config.ServiceUser); err != nil {
			return err
		}
	}
	uid, _ := strconv.Atoi(serviceUser.Uid)
	gid, _ := strconv.Atoi(serviceUser.Gid)
	if err := store.Init(config.StoreDir, uid, gid); err != nil {
		return err
	}
	if _, err := os.Stat(config.Path); errors.Is(err, fs.ErrNotExist) {
		if *devUser == "" || *devUser == "root" {
			return errors.New("which user may use the credentials? Say it with --user <name>")
		}
		if _, err := config.UserID(*devUser); err != nil {
			return err
		}
		if _, err := writeFile(config.Path, fmt.Sprintf("user = %q\n\n[ssh]\nkeys = []\n", *devUser), 0o644); err != nil {
			return err
		}
	}
	if _, err := config.Load(); err != nil {
		return err
	}
	programChanged, err := writeFile(binaryPath, string(program), 0o755)
	if err != nil {
		return err
	}
	unitChanged, err := writeFile(unitPath, unit, 0o644)
	if err != nil {
		return err
	}
	if unitChanged {
		if err := run("systemctl", "daemon-reload"); err != nil {
			return err
		}
	}
	if err := run("systemctl", "enable", "--quiet", "foblet.service"); err != nil {
		return err
	}
	return startService(programChanged || unitChanged)
}

func startService(restart bool) error {
	running := exec.Command("systemctl", "is-active", "--quiet", "foblet.service").Run() == nil
	switch {
	case !running:
		return run("systemctl", "start", "foblet.service")
	case restart:
		return run("systemctl", "restart", "foblet.service")
	}
	return nil
}

func writeFile(path, text string, mode fs.FileMode) (bool, error) {
	if current, err := os.ReadFile(path); err == nil && string(current) == text {
		return false, os.Chmod(path, mode)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return false, err
	}
	// written beside and renamed over: a program file may be running
	temporary, err := os.CreateTemp(filepath.Dir(path), "."+filepath.Base(path)+"-")
	if err != nil {
		return false, err
	}
	defer os.Remove(temporary.Name())
	_, err = temporary.WriteString(text)
	if err == nil {
		err = temporary.Chmod(mode)
	}
	if closeErr := temporary.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(temporary.Name(), path)
	}
	return err == nil, err
}

func removeFile(path string) (bool, error) {
	err := os.Remove(path)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	return err == nil, err
}

func run(name string, args ...string) error {
	command := exec.Command(name, args...)
	command.Stdout = os.Stdout
	command.Stderr = os.Stderr
	if err := command.Run(); err != nil {
		return fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
	}
	return nil
}
