package cli

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/service"
	"github.com/thanostourik/foblet/internal/source"
	"github.com/thanostourik/foblet/internal/source/bitwarden"
	"github.com/thanostourik/foblet/internal/source/command"
	"github.com/thanostourik/foblet/internal/source/passbolt"
	"github.com/thanostourik/foblet/internal/store"
)

const (
	passboltUsage  = "usage: sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>] [--replace]"
	bitwardenUsage = "usage: sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>] [--replace]"
	commandUsage   = "usage: sudo foblet connect command [--program <path>] [--secret-file <file>] [--replace]"
)

var connectKinds = map[string]func([]string) error{
	"passbolt":  connectPassbolt,
	"bitwarden": connectBitwarden,
	"command":   connectCommand,
}

func connect(args []string) error {
	for at, arg := range args {
		if connectKind, ok := connectKinds[arg]; ok {
			return connectKind(append(args[:at:at], args[at+1:]...))
		}
	}
	return errors.New(passboltUsage + "\n" + strings.Replace(bitwardenUsage, "usage:", "      ", 1) + "\n" + strings.Replace(commandUsage, "usage:", "      ", 1))
}

func confirmReplace(replace bool, next string) error {
	current, err := connectedSource()
	if err != nil || current == "" || replace {
		return err
	}
	if !onTerminal() {
		return fmt.Errorf("foblet is connected to %s, and connecting to %s replaces it: give --replace to do that", current, next)
	}
	answer, err := ask(fmt.Sprintf("foblet is connected to %s. Connecting to %s replaces it. Replace it? [y/N] ", current, next))
	if err != nil {
		return err
	}
	if answer = strings.ToLower(answer); answer == "y" || answer == "yes" {
		return nil
	}
	return fmt.Errorf("nothing was saved: foblet stays connected to %s", current)
}

func connectedSource() (string, error) {
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return "", err
	}
	saved, err := opened.Source()
	if errors.Is(err, store.ErrLocked) {
		if has, err := opened.HasSource(); err != nil || !has {
			return "", err
		}
		return "a source that the sealed store hides", nil
	}
	if err != nil || saved == nil {
		return "", err
	}
	current, err := source.Open(saved)
	if err != nil {
		return "a source this version of foblet cannot read", nil
	}
	return current.Name + " at " + current.Status().Where, nil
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
	interrupted, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	ctx, cancel := context.WithTimeout(interrupted, time.Minute)
	err = probe.Refresh(ctx)
	// decryption does not watch the context, so a signal during it would otherwise go unnoticed
	if err == nil && interrupted.Err() != nil {
		err = errors.New("interrupted")
	}
	cancel()
	stop()
	if err != nil {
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
	reloaded := time.Now()
	if err := reloadService(); err != nil {
		return err
	}
	var now service.Status
	if err := call(http.MethodGet, "/status", nil, &now); err != nil {
		return err
	}
	switch {
	case now.Locked:
		fmt.Println(`foblet is locked: the service fetches from it after "sudo foblet unlock".`)
		return nil
	case now.Source == nil || now.Source.Error == "":
		return nil
	case now.Source.Tried.Before(reloaded):
		fmt.Println("The service is still fetching from it: foblet status shows how that went.")
		return nil
	}
	return fmt.Errorf("the service cannot use it, though: %s", now.Source.Error)
}

func connectPassbolt(args []string) error {
	flags := flag.NewFlagSet("connect", flag.ContinueOnError)
	address := flags.String("url", "", "address of the Passbolt server")
	keyFile := flags.String("key-file", "", "file that holds the account's private key")
	passphraseFile := flags.String("passphrase-file", "", "file that holds the key's passphrase")
	replace := flags.Bool("replace", false, "replace the connected source without asking")
	rest, err := parse(flags, args)
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return errors.New(passboltUsage)
	}
	if err := needRoot("connect"); err != nil {
		return err
	}
	if err := confirmReplace(*replace, "Passbolt"); err != nil {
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
	if !bitwarden.Encrypted(*address) {
		return fmt.Errorf("foblet logs in to %s, so it must be an https:// address (or http:// on this machine)", *address)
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

func connectBitwarden(args []string) error {
	flags := flag.NewFlagSet("connect", flag.ContinueOnError)
	address := flags.String("url", "", "address of the web vault: https://vault.bitwarden.com, https://vault.bitwarden.eu or your own server")
	clientID := flags.String("client-id", "", "client_id of the account's API key")
	clientSecretFile := flags.String("client-secret-file", "", "file that holds the client_secret of the account's API key")
	passwordFile := flags.String("password-file", "", "file that holds the account's master password")
	replace := flags.Bool("replace", false, "replace the connected source without asking")
	rest, err := parse(flags, args)
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return errors.New(bitwardenUsage)
	}
	if err := needRoot("connect"); err != nil {
		return err
	}
	if err := confirmReplace(*replace, "Bitwarden"); err != nil {
		return err
	}
	if *clientSecretFile == "-" && *passwordFile == "-" {
		return errStdinTwice
	}
	if *address == "" {
		if !onTerminal() {
			return errors.New("no terminal to ask on: give --url, --client-id, --client-secret-file and --password-file")
		}
		if *address, err = ask("Bitwarden address (https://vault.bitwarden.com, https://vault.bitwarden.eu or your own server): "); err != nil {
			return err
		}
	}
	vault := bitwarden.WebVault(*address)
	if !bitwarden.Encrypted(vault) {
		return fmt.Errorf("foblet sends the API key to %s, so it must be an https:// address (or http:// on this machine)", vault)
	}
	if *clientID == "" {
		if !onTerminal() {
			return errors.New("no terminal to ask on: give --client-id")
		}
		if *clientID, err = ask("client_id of the account's API key: "); err != nil {
			return err
		}
	}
	clientSecret, err := secret(*clientSecretFile, "client_secret of the account's API key: ", "--client-secret-file")
	if err != nil {
		return err
	}
	password, err := secret(*passwordFile, "Master password: ", "--password-file")
	if err != nil {
		return err
	}
	device, err := bitwardenDevice()
	if err != nil {
		return err
	}
	return connectSource(bitwarden.Settings{Type: "bitwarden", URL: vault, ClientID: strings.TrimSpace(*clientID),
		ClientSecret: clientSecret, Password: password, Device: device})
}

func connectCommand(args []string) error {
	flags := flag.NewFlagSet("connect", flag.ContinueOnError)
	program := flags.String("program", "", "full path of the program, which root installed and only root can change")
	secretFile := flags.String("secret-file", "", "file that holds a secret the program gets on standard input")
	replace := flags.Bool("replace", false, "replace the connected source without asking")
	rest, err := parse(flags, args)
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return errors.New(commandUsage)
	}
	if err := needRoot("connect"); err != nil {
		return err
	}
	if err := confirmReplace(*replace, "the source program"); err != nil {
		return err
	}
	if *program == "" {
		if !onTerminal() {
			return errors.New("no terminal to ask on: give --program")
		}
		if *program, err = ask("Full path of the source program: "); err != nil {
			return err
		}
	}
	if slices.Contains(strings.Split(*program, "/"), "..") {
		return fmt.Errorf("give the source program's path without \"..\", not %q", *program)
	}
	settings := command.Settings{Type: "command", Program: filepath.Clean(*program)}
	if _, err := command.CheckProgram(settings.Program); err != nil {
		return err
	}
	if *secretFile != "" {
		if settings.Secret, err = readSecretFile(*secretFile); err != nil {
			return err
		}
	}
	return connectSource(settings)
}

func secret(file, question, flagName string) (string, error) {
	switch {
	case file != "":
		return readSecretFile(file)
	case onTerminal():
		return askHidden(question)
	}
	return "", fmt.Errorf("no terminal to ask on: give %s", flagName)
}

func newDeviceID() string {
	id := make([]byte, 16)
	rand.Read(id)
	id[6] = id[6]&0x0f | 0x40
	id[8] = id[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", id[0:4], id[4:6], id[6:8], id[8:10], id[10:])
}

func bitwardenDevice() (string, error) {
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return "", err
	}
	saved, err := opened.Source()
	if errors.Is(err, store.ErrLocked) {
		return newDeviceID(), nil
	}
	if err != nil || saved == nil {
		return newDeviceID(), err
	}
	var previous bitwarden.Settings
	if json.Unmarshal(saved, &previous) == nil && previous.Type == "bitwarden" && previous.Device != "" {
		return previous.Device, nil
	}
	return newDeviceID(), nil
}
