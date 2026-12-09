package cli

import (
	"errors"
	"flag"
	"fmt"
	"net/http"

	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/service"
	"github.com/thanostourik/foblet/internal/store"
)

func seal(args []string) error {
	password, err := storePassword("seal", args, true)
	if err != nil {
		return err
	}
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	if err := opened.Seal(password); err != nil {
		return err
	}
	if err := reloadService(); err != nil {
		return fmt.Errorf("the store is sealed, but the service could not reload: %w", err)
	}
	var now service.Status
	if err := call(http.MethodGet, "/status", nil, &now); err != nil {
		return err
	}
	if now.Locked {
		fmt.Println(`The store is sealed. Run "sudo foblet unlock" now and after each boot.`)
	} else {
		fmt.Println(`The store is sealed. Run "sudo foblet unlock" after each boot.`)
	}
	return nil
}

func unlock(args []string) error {
	password, err := storePassword("unlock", args, false)
	if err != nil {
		return err
	}
	var unlocked struct{}
	if err := call(http.MethodPost, "/unlock", struct{ Password []byte }{[]byte(password)}, &unlocked); err != nil {
		return err
	}
	fmt.Println("Unlocked: foblet uses the sealed store until the service stops.")
	return nil
}

func unseal(args []string) error {
	password, err := storePassword("unseal", args, false)
	if err != nil {
		return err
	}
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	if err := opened.Unseal(password); err != nil {
		return err
	}
	if err := reloadService(); err != nil {
		return fmt.Errorf("the store is no longer sealed, but the service could not reload: %w", err)
	}
	fmt.Println("The store is no longer sealed: foblet works after a boot with nobody typing.")
	return nil
}

func storePassword(command string, args []string, twice bool) (string, error) {
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	passwordFile := flags.String("password-file", "", "file that holds the store's password")
	rest, err := parse(flags, args)
	if err != nil {
		return "", err
	}
	if len(rest) != 0 {
		return "", fmt.Errorf("usage: sudo foblet %s [--password-file <file>]", command)
	}
	if err := needRoot(command); err != nil {
		return "", err
	}
	password, err := secret(*passwordFile, "Password: ", "--password-file")
	if err != nil {
		return "", err
	}
	if !twice {
		return password, nil
	}
	if password == "" {
		return "", errors.New("the password is empty: nothing was changed")
	}
	if *passwordFile == "" {
		again, err := askHidden("Password again: ")
		if err != nil {
			return "", err
		}
		if again != password {
			return "", errors.New("the two passwords differ: nothing was changed")
		}
	}
	return password, nil
}
