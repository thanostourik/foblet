package cli

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/passbolt"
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

func connect(args []string) error {
	flags := flag.NewFlagSet("connect", flag.ContinueOnError)
	address := flags.String("url", "", "address of the Passbolt server")
	keyFile := flags.String("key-file", "", "file that holds the account's private key")
	passphraseFile := flags.String("passphrase-file", "", "file that holds the key's passphrase")
	kinds, err := parse(flags, args)
	if err != nil {
		return err
	}
	if len(kinds) != 1 || kinds[0] != "passbolt" {
		return errors.New("usage: sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>]")
	}
	if err := needRoot("connect"); err != nil {
		return err
	}
	if *keyFile == "-" && *passphraseFile == "-" {
		return errStdinTwice
	}
	if *address == "" {
		if !onTerminal() {
			return errors.New("no terminal to ask on: give --url, --key-file and --passphrase-file")
		}
		if *address, err = ask("Passbolt address (https://...): "); err != nil {
			return err
		}
	}
	if *keyFile == "" {
		if !onTerminal() {
			return errors.New("no terminal to ask on: give --key-file")
		}
		if *keyFile, err = ask("File with the account's private key: "); err != nil {
			return err
		}
	}
	key, err := readFile(*keyFile)
	if err != nil {
		return err
	}
	var passphrase string
	switch {
	case *passphraseFile != "":
		if passphrase, err = readSecretFile(*passphraseFile); err != nil {
			return err
		}
	case onTerminal():
		if passphrase, err = askHidden("Passphrase of that key: "); err != nil {
			return err
		}
	default:
		return errors.New("no terminal to ask on: give --passphrase-file")
	}

	connection := passbolt.Connection{URL: strings.TrimRight(*address, "/"), Key: key, Passphrase: passphrase}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	probe := passbolt.New(connection)
	if err := probe.Refresh(ctx); err != nil {
		return fmt.Errorf("nothing was saved: %w", err)
	}
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	if err := opened.SetSource(store.Source{Type: "passbolt", URL: connection.URL, Key: key, Passphrase: passphrase}); err != nil {
		return err
	}
	fmt.Printf("Connected to Passbolt at %s: it has %s for this account.\n", connection.URL, entries(probe.Status().Entries))
	return reloadService()
}

func list(args []string) error {
	var listed []service.Listed
	if err := call(http.MethodGet, "/list", &listed); err != nil {
		return err
	}
	for _, item := range listed {
		fmt.Println(strings.TrimRight(fmt.Sprintf("%-9s %s  %s", item.From, item.Name, strings.Join(item.URIs, " ")), " "))
	}
	return nil
}
