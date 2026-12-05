package cli

import (
	"errors"
	"fmt"
	"net/http"
	"time"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/service"
)

func status(args []string) error {
	var now service.Status
	err := call(http.MethodGet, "/status", &now)
	if errors.Is(err, errNotRunning) {
		if _, configErr := config.Load(); configErr != nil {
			return fmt.Errorf("%w\n        and the config file has an error: %v", err, configErr)
		}
	}
	if err != nil {
		return err
	}
	problems := 0
	problem := func(text string) string {
		problems++
		return "PROBLEM: " + text
	}

	fmt.Printf("user       %s\n", now.User)
	if now.StoreError != "" {
		fmt.Printf("store      %s\n", problem(now.StoreError))
	} else {
		fmt.Printf("store      %s\n", entries(now.Store))
	}
	switch {
	case now.Passbolt == nil:
		fmt.Println("passbolt   not connected")
	case now.Passbolt.Refreshed.IsZero():
		fmt.Printf("passbolt   %s\n           %s\n", now.Passbolt.URL, problem(now.Passbolt.Error))
	case now.Passbolt.Error != "":
		fmt.Printf("passbolt   %s, %s, fetched %s ago\n           %s\n", now.Passbolt.URL, entries(now.Passbolt.Entries),
			time.Since(now.Passbolt.Refreshed).Round(time.Second), problem("the last fetch failed: "+now.Passbolt.Error))
	default:
		fmt.Printf("passbolt   %s, %s, fetched %s ago\n", now.Passbolt.URL, entries(now.Passbolt.Entries),
			time.Since(now.Passbolt.Refreshed).Round(time.Second))
	}

	if now.Passbolt != nil && now.Passbolt.Unreadable > 0 {
		fmt.Printf("           items that could not be read and are left out: %d, see \"journalctl -u foblet\"\n", now.Passbolt.Unreadable)
	}

	fmt.Println("\nssh keys   signer at", config.SSHSocket)
	if len(now.Keys) == 0 {
		fmt.Println("  none configured")
	}
	for _, key := range now.Keys {
		if key.Error != "" {
			fmt.Printf("  %-12s %s\n", key.Name, problem(key.Error))
			continue
		}
		fmt.Printf("  %-12s loaded from %s, %s %s\n", key.Name, key.From, key.Type, key.Fingerprint)
	}

	fmt.Println("\naddresses")
	if len(now.Addresses) == 0 {
		fmt.Println("  none configured")
	}
	for _, address := range now.Addresses {
		login := address.Login
		if address.Gate != "" {
			login += " behind a " + address.Gate + " login"
		}
		if address.Git {
			login += ", used by git"
		}
		fmt.Printf("  %-12s %s -> %s (%s)\n", address.Name, address.Local, address.Upstream, login)
		if address.Error != "" {
			fmt.Printf("  %-12s %s\n", "", problem("not listening: "+address.Error))
		}
		for _, used := range address.Entries {
			if used.Error != "" {
				fmt.Printf("  %-12s %s entry: %s\n", "", used.Role, problem(used.Error))
				continue
			}
			fmt.Printf("  %-12s %s entry %s: loaded from %s\n", "", used.Role, used.Key, used.From)
		}
		if address.SessionError != "" {
			fmt.Printf("  %-12s session: %s\n", "", problem(address.SessionError))
		} else if address.Session != "" {
			fmt.Printf("  %-12s session: %s\n", "", address.Session)
		}
	}
	if problems > 0 {
		fmt.Printf("\n%d problem(s).\n", problems)
		return errReported
	}
	return nil
}

func entries(count int) string {
	if count == 1 {
		return "1 entry"
	}
	return fmt.Sprintf("%d entries", count)
}
