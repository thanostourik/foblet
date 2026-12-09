package cli

import (
	"errors"
	"flag"
	"fmt"
	"net/http"
	"os"
	"strings"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/service"
	"github.com/thanostourik/foblet/internal/store"
)

func parse(flags *flag.FlagSet, args []string) ([]string, error) {
	flags.SetOutput(os.Stderr)
	var positional []string
	for {
		if err := flags.Parse(args); err != nil {
			return nil, errReported
		}
		rest := flags.Args()
		if stoppedAtSeparator(flags, args[:len(args)-len(rest)]) {
			return append(positional, rest...), nil
		}
		if len(rest) == 0 {
			return positional, nil
		}
		positional = append(positional, rest[0])
		args = rest[1:]
	}
}

func stoppedAtSeparator(flags *flag.FlagSet, consumed []string) bool {
	for i := 0; i < len(consumed); i++ {
		if consumed[i] == "--" {
			return true
		}
		name, _, withValue := strings.Cut(strings.TrimLeft(consumed[i], "-"), "=")
		if boolean, ok := flags.Lookup(name).Value.(interface{ IsBoolFlag() bool }); !withValue && !(ok && boolean.IsBoolFlag()) {
			i++
		}
	}
	return false
}

var errStdinTwice = errors.New("only one file can be \"-\": standard input can be read once")

func set(args []string) error {
	flags := flag.NewFlagSet("set", flag.ContinueOnError)
	username := flags.String("username", "", "the entry's username")
	secretFile := flags.String("secret-file", "", "file that holds the secret")
	noteFile := flags.String("note-file", "", "file that holds the note, such as a private key")
	keys, err := parse(flags, args)
	if err != nil {
		return err
	}
	if len(keys) != 1 {
		return errors.New("usage: sudo foblet set <address or name> [--username <name>] [--secret-file <file>] [--note-file <file>]")
	}
	if err := needRoot("set"); err != nil {
		return err
	}
	given := map[string]bool{}
	flags.Visit(func(f *flag.Flag) { given[f.Name] = true })
	if *secretFile == "-" && *noteFile == "-" {
		return errStdinTwice
	}
	value := entry.Entry{Username: *username}
	if given["note-file"] {
		if value.Note, err = readFile(*noteFile); err != nil {
			return err
		}
	}
	switch {
	case given["secret-file"]:
		if value.Secret, err = readSecretFile(*secretFile); err != nil {
			return err
		}
	case onTerminal():
		if !given["username"] {
			if value.Username, err = ask("Username (optional): "); err != nil {
				return err
			}
		}
		if value.Secret, err = askHidden("Secret: "); err != nil {
			return err
		}
	}
	if value.Secret == "" && value.Note == "" {
		return errors.New("nothing to save: give the secret at the prompt, or with --secret-file or --note-file")
	}
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	if err := opened.Set(keys[0], value); err != nil {
		return err
	}
	fmt.Printf("Saved the entry %q in the store.\n", strings.TrimSpace(keys[0]))
	return nil
}

func remove(args []string) error {
	if len(args) != 1 {
		return errors.New("usage: sudo foblet rm <address or name>")
	}
	if err := needRoot("rm"); err != nil {
		return err
	}
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	removed, err := opened.Remove(args[0])
	if err != nil {
		return err
	}
	if !removed {
		return fmt.Errorf("the store has no entry %q", args[0])
	}
	fmt.Printf("Removed the entry %q from the store.\n", args[0])
	return nil
}

func list(args []string) error {
	var listed []service.Listed
	if err := call(http.MethodGet, "/list", nil, &listed); err != nil {
		return err
	}
	for _, item := range listed {
		fmt.Println(strings.TrimRight(fmt.Sprintf("%-9s %s  %s", item.From, item.Name, strings.Join(item.URIs, " ")), " "))
	}
	return nil
}
