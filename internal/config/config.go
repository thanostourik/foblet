package config

import (
	"fmt"
	"net/url"
	"os/exec"
	"os/user"
	"sort"
	"strconv"
	"strings"

	"github.com/BurntSushi/toml"
)

const (
	Path          = "/etc/foblet/foblet.toml"
	StoreDir      = "/var/lib/foblet"
	SSHSocket     = "/run/foblet/ssh.sock"
	ControlSocket = "/run/foblet/control.sock"
	APISocket     = "/run/foblet/api.sock"
	ModulesDir    = "/etc/foblet/modules"
	ServiceUser   = "foblet"
)

type Config struct {
	User      string             `toml:"user"`
	SSH       SSH                `toml:"ssh"`
	Addresses map[string]Address `toml:"address"`

	UID int `toml:"-"`
}

type SSH struct {
	Keys        []string `toml:"keys"`
	SignCommits bool     `toml:"sign_commits"`
}

type Address struct {
	Upstream string `toml:"upstream"`
	Port     int    `toml:"port"`
	Login    string `toml:"login"`
	Git      bool   `toml:"git"`
}

func Load() (*Config, error) {
	var cfg Config
	meta, err := toml.DecodeFile(Path, &cfg)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", Path, err)
	}
	if undecoded := meta.Undecoded(); len(undecoded) > 0 {
		return nil, fmt.Errorf("%s: unknown setting %q", Path, undecoded[0].String())
	}
	if err := cfg.validate(); err != nil {
		return nil, fmt.Errorf("%s: %w", Path, err)
	}
	return &cfg, nil
}

func (c *Config) validate() error {
	if c.User == "" {
		return fmt.Errorf(`"user" is missing`)
	}
	uid, err := UserID(c.User)
	if err != nil {
		return err
	}
	c.UID = uid
	if c.SSH.SignCommits && len(c.SSH.Keys) == 0 {
		return fmt.Errorf(`[ssh]: "sign_commits" needs a key in "keys"`)
	}
	ports := map[int]string{}
	for _, name := range c.AddressNames() {
		address := c.Addresses[name]
		where := "[address." + name + "]"
		upstream, err := url.Parse(address.Upstream)
		if err != nil || (upstream.Scheme != "http" && upstream.Scheme != "https") || upstream.Host == "" ||
			upstream.RawQuery != "" || upstream.Fragment != "" || upstream.User != nil {
			return fmt.Errorf(`%s: "upstream" must look like https://host or https://host/path, got %q`, where, address.Upstream)
		}
		if address.Port < 1 || address.Port > 65535 {
			return fmt.Errorf(`%s: "port" must be between 1 and 65535`, where)
		}
		if other, taken := ports[address.Port]; taken {
			return fmt.Errorf("%s: port %d is already used by [address.%s]", where, address.Port, other)
		}
		ports[address.Port] = name
		if address.Login != "basic" && address.Login != "bearer" {
			return fmt.Errorf(`%s: "login" must be "basic" or "bearer", got %q`, where, address.Login)
		}
		if !address.Git {
			return fmt.Errorf(`%s: local addresses are only for git: add git = true`, where)
		}
	}
	return nil
}

func (c *Config) AddressNames() []string {
	names := make([]string, 0, len(c.Addresses))
	for name := range c.Addresses {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

func (a Address) LoginKey() string {
	return strings.TrimRight(a.Upstream, "/")
}

func (a Address) Local() string {
	return "http://127.0.0.1:" + strconv.Itoa(a.Port)
}

func UserID(name string) (int, error) {
	if found, err := user.Lookup(name); err == nil {
		return strconv.Atoi(found.Uid)
	}
	// users from a directory service are not in /etc/passwd, which is all this program reads by itself
	out, err := exec.Command("id", "-u", name).Output()
	if err != nil {
		return 0, fmt.Errorf("user %q does not exist on this machine", name)
	}
	return strconv.Atoi(strings.TrimSpace(string(out)))
}
