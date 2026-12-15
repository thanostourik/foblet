package cli

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"

	"golang.org/x/term"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/service"
)

const usage = `foblet lets programs use credentials without being able to read them.

  sudo foblet install [--user <name>]   create the foblet user, the folders and the service
  sudo foblet set <address or name> [--username <name>] [--secret-file <file>] [--note-file <file>]
                                        save an entry in the store
  sudo foblet rm <address or name>      remove an entry from the store
  sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>] [--replace]
                                        fetch entries from a Passbolt account
  sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>] [--replace]
                                        fetch entries from a Bitwarden or Vaultwarden account
  sudo foblet connect command [--program <path>] [--secret-file <file>] [--replace]
                                        fetch entries from a program of your own that prints them
  sudo foblet seal [--password-file <file>]
                                        seal the store with a password, typed after each boot
  sudo foblet unlock [--password-file <file>]
                                        give the service the password of the sealed store
  sudo foblet unseal [--password-file <file>]
                                        turn a sealed store back into one that needs no password
  sudo foblet apply                     read /etc/foblet/foblet.toml and wire ssh, git and the service
  sudo foblet module add <file>         install a custom module file, such as a front login
  sudo foblet module rm <name>          remove a custom module
  foblet module list                    the official and custom modules
  foblet jira --url <address> <command> use a Jira: search, view, create, edit, comment, transition,
                                        assign, link, attachments, any API call ("foblet jira" lists them)
  foblet list                           addresses and names of all entries, never a secret
  foblet status                         what is loaded, what is missing, and why
  sudo foblet update                    install the latest release if it is newer, after checking
                                        its signature
  foblet version                        the version of this foblet

A secret is typed at a prompt or read from a file ("-" reads it from standard input). It is
never given as an argument.
`

func Main(args []string) int {
	if len(args) == 0 || args[0] == "help" || args[0] == "--help" || args[0] == "-h" {
		fmt.Print(usage)
		return 0
	}
	commands := map[string]func([]string) error{
		"serve":   func([]string) error { return service.Run() },
		"install": install,
		"set":     set,
		"rm":      remove,
		"connect": connect,
		"seal":    seal,
		"unlock":  unlock,
		"unseal":  unseal,
		"apply":   apply,
		"module":  modules,
		"jira":    jiraCommand,
		"list":    list,
		"status":  status,
		"update":  update,
		"version": showVersion,
	}
	command, ok := commands[args[0]]
	if !ok {
		fmt.Fprintf(os.Stderr, "foblet: unknown command %q\n\n%s", args[0], usage)
		return 2
	}
	if err := command(args[1:]); err != nil {
		if !errors.Is(err, errReported) {
			fmt.Fprintln(os.Stderr, "foblet:", err)
		}
		return 1
	}
	return 0
}

var errReported = errors.New("already reported")

func needRoot(command string) error {
	if os.Geteuid() != 0 {
		return fmt.Errorf("\"foblet %s\" changes the machine: run it with sudo", command)
	}
	return nil
}

func ask(question string) (string, error) {
	fmt.Fprint(os.Stderr, question)
	answer, err := bufio.NewReader(os.Stdin).ReadString('\n')
	if err != nil && err != io.EOF {
		return "", err
	}
	return strings.TrimSpace(answer), nil
}

func askHidden(question string) (string, error) {
	fmt.Fprint(os.Stderr, question)
	answer, err := term.ReadPassword(int(os.Stdin.Fd()))
	fmt.Fprintln(os.Stderr)
	return string(answer), err
}

func onTerminal() bool {
	return term.IsTerminal(int(os.Stdin.Fd()))
}

func readFile(path string) (string, error) {
	if path == "-" {
		data, err := io.ReadAll(os.Stdin)
		return string(data), err
	}
	data, err := os.ReadFile(path)
	return string(data), err
}

func readSecretFile(path string) (string, error) {
	text, err := readFile(path)
	return strings.TrimRight(text, "\r\n"), err
}

func controlClient() *http.Client {
	return &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var dialer net.Dialer
			return dialer.DialContext(ctx, "unix", config.ControlSocket)
		},
	}}
}

func call(method, path string, body, into any) error {
	var sent io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return err
		}
		sent = bytes.NewReader(data)
	}
	request, err := http.NewRequest(method, "http://foblet"+path, sent)
	if err != nil {
		return err
	}
	response, err := controlClient().Do(request)
	if err != nil {
		return errNotRunning
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		text, _ := io.ReadAll(response.Body)
		return errors.New(strings.TrimSpace(string(text)))
	}
	return json.NewDecoder(response.Body).Decode(into)
}

var errNotRunning = errors.New("the foblet service is not running: see \"systemctl status foblet\"")
