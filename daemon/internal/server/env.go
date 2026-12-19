package server

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

const envMarker = "__TEX_ENV_BEGIN__"

// CaptureLoginEnv runs `$SHELL -l -c env` so panes get the PATH etc. the user
// sees in Terminal, even when the daemon was started from launchd or an app.
// Falls back to os.Environ() on any failure.
func CaptureLoginEnv(timeout time.Duration) []string {
	shell := os.Getenv("SHELL")
	if shell == "" {
		shell = "/bin/zsh"
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, shell, "-l", "-c", "printf '%s\\0' "+envMarker+"; /usr/bin/env -0")
	cmd.Stdin = nil
	cmd.Stderr = nil
	cmd.Env = os.Environ()
	if home, err := os.UserHomeDir(); err == nil {
		cmd.Dir = home
	}
	out, err := cmd.Output()
	if err != nil {
		return os.Environ()
	}
	env := ParseEnv0(out)
	if len(env) == 0 {
		return os.Environ()
	}
	return env
}

// ParseEnv0 parses NUL-separated KEY=VALUE pairs that follow envMarker,
// ignoring anything the shell's profile printed before it.
func ParseEnv0(out []byte) []string {
	if i := bytes.Index(out, []byte(envMarker+"\x00")); i >= 0 {
		out = out[i+len(envMarker)+1:]
	}
	var env []string
	for _, kv := range bytes.Split(out, []byte{0}) {
		s := string(kv)
		if i := strings.IndexByte(s, '='); i > 0 {
			env = append(env, s)
		}
	}
	return env
}

// dropFromBase are variables that describe the daemon's own process or the
// terminal it was started from, not something a pane should inherit.
var dropFromBase = map[string]bool{
	"PWD": true, "OLDPWD": true, "SHLVL": true, "_": true,
	"TERM_SESSION_ID": true, "TERM_PROGRAM_VERSION": true,
	"TMUX": true, "TMUX_PANE": true, "STY": true, "WINDOWID": true,
	"ITERM_SESSION_ID": true, "ITERM_PROFILE": true,
	"GHOSTTY_RESOURCES_DIR": true, "GHOSTTY_BIN_DIR": true, "GHOSTTY_SHELL_FEATURES": true,
	"KITTY_WINDOW_ID": true, "ALACRITTY_WINDOW_ID": true, "VSCODE_INJECTION": true,
	"LINES": true, "COLUMNS": true,
	"TEX_CLI": true,
}

// paneEnv is PaneEnv for this server, plus TEX_CLI.
func (s *Server) paneEnv(paneID, sessionID, cwd string) []string {
	env := PaneEnv(s.cfg.Env, s.cfg.SocketPath, paneID, sessionID, cwd)
	if s.cfg.CLIPath != "" {
		env = append(env, "TEX_CLI="+s.cfg.CLIPath)
	}
	return env
}

// PaneEnv builds a pane's environment: base minus terminal-specific vars,
// plus the tex variables from PROTOCOL.md.
func PaneEnv(base []string, socket, paneID, sessionID, cwd string) []string {
	set := map[string]string{
		"TERM":         "xterm-256color",
		"COLORTERM":    "truecolor",
		"TERM_PROGRAM": "tex",
		"TEX_SOCKET":   socket,
		"TEX_PANE":     paneID,
		"TEX_SESSION":  sessionID,
	}
	if cwd != "" {
		set["PWD"] = cwd
	}
	out := make([]string, 0, len(base)+len(set))
	for _, kv := range base {
		k, _, _ := strings.Cut(kv, "=")
		if dropFromBase[k] {
			continue
		}
		if _, override := set[k]; override {
			continue
		}
		out = append(out, kv)
	}
	for k, v := range set {
		out = append(out, k+"="+v)
	}
	return out
}

// lookupEnv finds key in a KEY=VALUE list.
func lookupEnv(env []string, key string) string {
	for i := len(env) - 1; i >= 0; i-- {
		if k, v, ok := strings.Cut(env[i], "="); ok && k == key {
			return v
		}
	}
	return ""
}

// UniqueName returns base, or base-2, base-3… whichever is not taken.
func UniqueName(base string, taken func(string) bool) string {
	if base == "" || base == "/" || base == "." {
		base = "tex"
	}
	if !taken(base) {
		return base
	}
	for i := 2; ; i++ {
		n := base + "-" + strconv.Itoa(i)
		if !taken(n) {
			return n
		}
	}
}
