// Command tex is the tex daemon (`tex daemon`) and CLI (`tex ls`, `tex attach`, …).
package main

import (
	"os"

	"tex/internal/cli"
)

func main() { os.Exit(cli.Execute()) }
