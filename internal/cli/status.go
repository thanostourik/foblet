package cli

import (
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/module"
	"github.com/thanostourik/foblet/internal/service"
)

func status(args []string) error {
	var now service.Status
	err := call(http.MethodGet, "/status", nil, &now)
	if errors.Is(err, errNotRunning) {
		if _, configErr := config.Load(); configErr != nil {
			return fmt.Errorf("%w\n        and the config file has an error: %v", err, configErr)
		}
		if _, moduleErr := module.Load(config.ModulesDir); moduleErr != nil {
			return fmt.Errorf("%w\n        and a module file has an error: %v", err, moduleErr)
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
	switch {
	case now.StoreError != "":
		fmt.Printf("store      %s\n", problem(now.StoreError))
	case now.Sealed:
		fmt.Printf("store      %s, sealed\n", entries(now.Store))
	default:
		fmt.Printf("store      %s\n", entries(now.Store))
	}
	switch connected := now.Source; {
	case now.Locked:
		fmt.Println("source     unknown while foblet is locked")
	case connected == nil:
		fmt.Println("source     not connected")
	case connected.Refreshed.IsZero():
		fmt.Printf("%-11s%s\n           %s\n", connected.Kind, connected.Where, problem(connected.Error))
	case connected.Error != "":
		fmt.Printf("%-11s%s, %s, fetched %s ago\n           %s\n", connected.Kind, connected.Where, entries(connected.Entries),
			time.Since(connected.Refreshed).Round(time.Second), problem("the last fetch failed: "+connected.Error))
	default:
		fmt.Printf("%-11s%s, %s, fetched %s ago\n", connected.Kind, connected.Where, entries(connected.Entries),
			time.Since(connected.Refreshed).Round(time.Second))
	}

	if now.Source != nil && now.Source.Unreadable > 0 {
		fmt.Printf("           items that could not be read and are left out: %d, see \"journalctl -u foblet\"\n", now.Source.Unreadable)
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

	fmt.Println("\nmodules    requests at", config.APISocket)
	if len(now.Modules) == 0 {
		fmt.Println("  no custom modules")
	}
	for _, found := range now.Modules {
		fmt.Printf("  %-12s front login for %s\n", found.Name, strings.Join(found.Hosts, ", "))
		if found.EntryError != "" {
			fmt.Printf("  %-12s login entry: %s\n", "", problem(found.EntryError))
			continue
		}
		fmt.Printf("  %-12s login entry %s: loaded from %s\n", "", found.Login, found.EntryFrom)
	}

	fmt.Println("\naddresses")
	if len(now.Addresses) == 0 {
		fmt.Println("  none configured")
	}
	for _, address := range now.Addresses {
		fmt.Printf("  %-12s %s -> %s (%s)\n", address.Name, address.Local, address.Upstream, address.Login)
		if address.Error != "" {
			fmt.Printf("  %-12s %s\n", "", problem("not listening: "+address.Error))
		}
		if address.EntryError != "" {
			fmt.Printf("  %-12s login entry: %s\n", "", problem(address.EntryError))
			continue
		}
		fmt.Printf("  %-12s login entry %s: loaded from %s\n", "", address.Entry, address.EntryFrom)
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
