package cli

import (
	"errors"
	"fmt"
	"os"
	"strings"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/module"
)

const moduleUsage = `usage: sudo foblet module add <file>
       sudo foblet module rm <name>
       foblet module list`

func modules(args []string) error {
	if len(args) == 0 {
		return errors.New(moduleUsage)
	}
	switch {
	case args[0] == "add" && len(args) == 2:
		return addModule(args[1])
	case args[0] == "rm" && len(args) == 2:
		return removeModule(args[1])
	case args[0] == "list" && len(args) == 1:
		return listModules()
	}
	return errors.New(moduleUsage)
}

func addModule(path string) error {
	if err := needRoot("module add"); err != nil {
		return err
	}
	name, err := module.NameOf(path)
	if err != nil {
		return err
	}
	if module.IsOfficial(name) {
		return fmt.Errorf("%q is the name of an official module, built into foblet: give the file another name", name)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	added, err := module.Parse(name, data)
	if err != nil {
		return err
	}
	if _, err := module.Load(config.ModulesDir, added); err != nil {
		return err
	}
	if err := os.MkdirAll(config.ModulesDir, 0o755); err != nil {
		return err
	}
	// the service reads this folder as its own user, whatever umask root has
	if err := os.Chmod(config.ModulesDir, 0o755); err != nil {
		return err
	}
	if _, err := writeFile(module.Path(config.ModulesDir, name), string(data), 0o644); err != nil {
		return err
	}
	return reloadService()
}

func removeModule(name string) error {
	if err := needRoot("module rm"); err != nil {
		return err
	}
	if !module.ValidName(name) {
		return fmt.Errorf("no custom module %q", name)
	}
	removed, err := removeFile(module.Path(config.ModulesDir, name))
	if err != nil {
		return err
	}
	if !removed {
		return fmt.Errorf("no custom module %q", name)
	}
	return reloadService()
}

func listModules() error {
	installed, err := module.Load(config.ModulesDir)
	if err != nil {
		return err
	}
	for _, official := range module.Officials {
		fmt.Printf("%-12s official, %s\n", official.Name, official.Summary)
	}
	for _, found := range installed {
		fmt.Printf("%-12s %s front login for %s, with the entry %s\n", found.Name, found.Front.Type,
			strings.Join(found.Front.Hosts, ", "), found.Front.Login)
	}
	return nil
}
