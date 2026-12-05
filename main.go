package main

import (
	"os"

	"github.com/thanostourik/foblet/internal/cli"
)

func main() {
	os.Exit(cli.Main(os.Args[1:]))
}
