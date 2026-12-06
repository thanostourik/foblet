package module

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/BurntSushi/toml"
)

const extension = ".toml"

type Module struct {
	Name  string `toml:"-"`
	Front Front  `toml:"front"`
}

type Front struct {
	Hosts []string `toml:"hosts"`
	Login string   `toml:"login"`
	Type  string   `toml:"type"`
}

var validName = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]*$`)

func NameOf(path string) (string, error) {
	base := filepath.Base(path)
	name, isTOML := strings.CutSuffix(base, extension)
	if !isTOML || !ValidName(name) {
		return "", fmt.Errorf("a module file is named <name>.toml, with lower case letters, digits, - and _ in the name, got %q", base)
	}
	return name, nil
}

func ValidName(name string) bool {
	return validName.MatchString(name)
}

func Path(dir, name string) string {
	return filepath.Join(dir, name+extension)
}

func Parse(name string, data []byte) (Module, error) {
	module := Module{Name: name}
	meta, err := toml.NewDecoder(bytes.NewReader(data)).Decode(&module)
	if err != nil {
		return module, fmt.Errorf("module %q: %w", name, err)
	}
	if undecoded := meta.Undecoded(); len(undecoded) > 0 {
		return module, fmt.Errorf("module %q: unknown setting %q", name, undecoded[0].String())
	}
	if !meta.IsDefined("front") {
		return module, fmt.Errorf("module %q: a module file needs a [front] section", name)
	}
	front := &module.Front
	if len(front.Hosts) == 0 {
		return module, fmt.Errorf(`module %q: [front] "hosts" needs at least one host name`, name)
	}
	for i, host := range front.Hosts {
		if !ValidHost(host) {
			return module, fmt.Errorf(`module %q: [front] "hosts" takes host names such as "jira.example.com", got %q`, name, host)
		}
		front.Hosts[i] = HostKey(host)
	}
	if strings.TrimSpace(front.Login) == "" {
		return module, fmt.Errorf(`module %q: [front] "login" must name the entry of the front login`, name)
	}
	if front.Type != "basic" {
		return module, fmt.Errorf(`module %q: [front] "type" can only be "basic", got %q`, name, front.Type)
	}
	return module, nil
}

func ValidHost(host string) bool {
	parsed, err := url.Parse("https://" + host)
	if err != nil || parsed.Host != host || parsed.Hostname() == "" || strings.HasSuffix(host, ":") {
		return false
	}
	if port := parsed.Port(); port != "" {
		number, err := strconv.Atoi(port)
		return err == nil && number >= 1 && number <= 65535 && strconv.Itoa(number) == port
	}
	return true
}

// HostKey writes a host the way module files and requests are compared: lower case, without the
// port that https uses anyway.
func HostKey(host string) string {
	return strings.TrimSuffix(strings.ToLower(host), ":443")
}

func Load(dir string) ([]Module, error) {
	return LoadExcept(dir, "")
}

func LoadExcept(dir, except string) ([]Module, error) {
	files, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var modules []Module
	for _, file := range files {
		if file.IsDir() || !strings.HasSuffix(file.Name(), extension) {
			continue
		}
		name, err := NameOf(file.Name())
		if err != nil {
			return nil, fmt.Errorf("%s: %w", dir, err)
		}
		if name == except {
			continue
		}
		data, err := os.ReadFile(filepath.Join(dir, file.Name()))
		if err != nil {
			return nil, err
		}
		module, err := Parse(name, data)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", dir, err)
		}
		modules = append(modules, module)
	}
	return modules, Check(modules)
}

func Check(modules []Module) error {
	sort.Slice(modules, func(i, j int) bool { return modules[i].Name < modules[j].Name })
	claimed := map[string]string{}
	for _, module := range modules {
		for _, host := range module.Front.Hosts {
			other, taken := claimed[host]
			if taken && other == module.Name {
				return fmt.Errorf("module %q lists %s twice", other, host)
			}
			if taken {
				return fmt.Errorf("the modules %q and %q both put a front login on %s", other, module.Name, host)
			}
			claimed[host] = module.Name
		}
	}
	return nil
}
