package cli

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"strings"
	"time"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/source"
	"github.com/thanostourik/foblet/internal/source/passbolt"
	"github.com/thanostourik/foblet/internal/store"
)

const connectUsage = "usage: sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>]"

var connectKinds = map[string]func([]string) error{
	"passbolt": connectPassbolt,
}

func connect(args []string) error {
	if len(args) == 0 {
		return errors.New(connectUsage)
	}
	connectKind, ok := connectKinds[args[0]]
	if !ok {
		return errors.New(connectUsage)
	}
	return connectKind(args[1:])
}

func connectSource(settings any) error {
	saved, err := json.Marshal(settings)
	if err != nil {
		return err
	}
	probe, err := source.Open(saved)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	if err := probe.Refresh(ctx); err != nil {
		return fmt.Errorf("nothing was saved: %w", err)
	}
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	if err := opened.SetSource(saved); err != nil {
		return err
	}
	status := probe.Status()
	fmt.Printf("Connected to %s at %s: it has %s for this account.\n", probe.Name, status.Where, entries(status.Entries))
	return reloadService()
}

func connectPassbolt(args []string) error {
	flags := flag.NewFlagSet("connect", flag.ContinueOnError)
	address := flags.String("url", "", "address of the Passbolt server")
	keyFile := flags.String("key-file", "", "file that holds the account's private key")
	passphraseFile := flags.String("passphrase-file", "", "file that holds the key's passphrase")
	rest, err := parse(flags, args)
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return errors.New(connectUsage)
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
	return connectSource(passbolt.Connection{Type: "passbolt", URL: strings.TrimRight(*address, "/"), Key: key, Passphrase: passphrase})
}
