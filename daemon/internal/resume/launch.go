package resume

import (
	"path/filepath"
	"strings"
)

// Launch returns the argv that starts the pane's shell so that it runs the
// record's command first, and becomes the normal login shell once that
// command exits. shellCmd is the pane's saved command, such as
// ["/bin/zsh", "-l"]. ok is false when shellCmd isn't a shell tex knows how to
// do this with; the pane then just starts shellCmd.
//
// The shell runs interactively (-i) so that its rc files set up PATH as they
// do when the user types the command.
func Launch(shellCmd []string, rec *Record) (argv []string, ok bool) {
	if len(shellCmd) == 0 || rec == nil || len(rec.Command) == 0 {
		return nil, false
	}
	shell := shellCmd[0]
	// Only a plain interactive shell ("zsh", "zsh -l"): `bash -c cmd` runs
	// something else, which a restart must not replace.
	for _, a := range shellCmd[1:] {
		if !strings.HasPrefix(a, "-") || strings.ContainsRune(a, 'c') && !strings.HasPrefix(a, "--") {
			return nil, false
		}
	}
	cmd := rec.Command
	if len(rec.Env) > 0 {
		cmd = append(append([]string{"/usr/bin/env"}, rec.Env...), cmd...)
	}
	switch filepath.Base(shell) {
	case "zsh", "bash":
		// "$@" holds the command verbatim, so nothing is quoted by hand; the
		// first word after the script is $0.
		return append([]string{shell, "-l", "-i", "-c", `"$@"; exec "$0" -l`, shell}, cmd...), true
	case "fish":
		words := make([]string, len(cmd))
		for i, w := range cmd {
			words[i] = fishQuote(w)
		}
		return []string{shell, "-l", "-i", "-c", strings.Join(words, " ") + "; exec " + fishQuote(shell) + " -l"}, true
	}
	return nil, false
}

// fishQuote quotes s as one fish word.
func fishQuote(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `'`, `\'`)
	return "'" + s + "'"
}
