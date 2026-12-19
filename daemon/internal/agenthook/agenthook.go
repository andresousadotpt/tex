// Package agenthook adds tex's SessionStart hook to a coding agent's hook
// settings, and removes it. In tex panes the hook runs
// `tex __internal agent-report <agent>`, so the daemon can resume the session
// after a restart (PROTOCOL.md "Saving and restoring").
//
// Claude Code and Codex use the same hook format ({"hooks": {"SessionStart":
// [{"hooks": [{"type": "command", …}]}]}}), in settings.json and hooks.json.
// Edits keep the file's key order and indentation, and follow a symlinked
// file to the file it points at.
package agenthook

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Target is one agent's hook file.
type Target struct {
	// Agent is the name used in agent_report ("claude").
	Agent string
	// Name is what people call it ("Claude Code").
	Name string
	// Path returns the file that holds the agent's hooks.
	Path func() (string, error)
	// Note is shown after installing, if set.
	Note string
	// Plugin, when set, is the whole content of a file tex owns at Path
	// (opencode's TUI plugin), instead of an entry in a shared hook file.
	Plugin string
}

// Targets are the agents tex can install a hook for.
var Targets = map[string]Target{
	"claude": {Agent: "claude", Name: "Claude Code", Path: func() (string, error) {
		return inConfigDir("CLAUDE_CONFIG_DIR", ".claude", "settings.json")
	}},
	"codex": {Agent: "codex", Name: "Codex", Path: func() (string, error) {
		return inConfigDir("CODEX_HOME", ".codex", "hooks.json")
	}, Note: "Codex asks you to trust new hooks: run /hooks in Codex once to allow it."},
	"opencode": {Agent: "opencode", Name: "opencode", Path: func() (string, error) {
		if d := os.Getenv("OPENCODE_CONFIG_DIR"); d != "" {
			return filepath.Join(d, "plugins", "tex", "tui.ts"), nil
		}
		dir := os.Getenv("XDG_CONFIG_HOME")
		if dir == "" {
			home, err := os.UserHomeDir()
			if err != nil {
				return "", err
			}
			dir = filepath.Join(home, ".config")
		}
		return filepath.Join(dir, "opencode", "plugins", "tex", "tui.ts"), nil
	}, Plugin: opencodePlugin},
}

// opencodePlugin is an opencode 2 TUI plugin. It runs inside the opencode
// process in the pane, so the report comes from a descendant of the pane, and
// it reports the session the TUI shows whenever that changes (new session,
// /new, switching tabs). It does nothing outside tex panes.
const opencodePlugin = `// Installed by tex (` + "`tex integrations install opencode`" + `; remove with uninstall).
// Tells the tex daemon which opencode session this tab shows, so a restart can
// resume it: ` + "`$TEX_CLI __internal agent-report opencode`" + `.
import { Plugin } from "@opencode/plugin/tui"
import { spawn } from "node:child_process"

export default Plugin.define({
  id: "tex.agent-report",
  setup(context) {
    const cli = process.env.TEX_CLI
    if (!cli || !process.env.TEX_PANE) return
    let last
    const tick = () => {
      let route
      try { route = context.ui.router.current() } catch { return }
      if (!route || route.type !== "session" || !route.sessionID || route.sessionID === last) return
      last = route.sessionID
      try {
        const child = spawn(cli, ["__internal", "agent-report", "opencode"], { stdio: ["pipe", "ignore", "ignore"] })
        child.on("error", () => {})
        child.stdin.on("error", () => {})
        child.stdin.end(JSON.stringify({ session_id: last, cwd: process.cwd() }))
      } catch {}
    }
    const timer = setInterval(tick, 1000)
    tick()
    return () => clearInterval(timer)
  },
})
`

// Names lists the targets' agent names, sorted.
func Names() []string {
	var out []string
	for k := range Targets {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func inConfigDir(env, dir, file string) (string, error) {
	if d := os.Getenv(env); d != "" {
		return filepath.Join(d, file), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, dir, file), nil
}

// Marker identifies tex's hook for agent in a hook file.
func Marker(agent string) string { return "__internal agent-report " + agent }

// Command is the hook command for agent. It does nothing outside tex panes,
// and never fails or prints, because agents add a SessionStart hook's output
// to the conversation.
func Command(agent string) string {
	return `/bin/sh -c '[ -n "$TEX_PANE" ] && [ -x "$TEX_CLI" ] && "$TEX_CLI" ` + Marker(agent) + ` >/dev/null 2>&1; exit 0'`
}

// Installed reports whether the hook file at path has tex's hook for agent.
func Installed(agent, path string) (bool, error) {
	if Targets[agent].Plugin != "" {
		b, err := os.ReadFile(path)
		if errors.Is(err, os.ErrNotExist) {
			return false, nil
		}
		return err == nil && string(b) == Targets[agent].Plugin, err
	}
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return bytes.Contains(b, []byte(Marker(agent))), nil
}

// Install adds agent's hook to the file at path, creating it if needed. It
// reports whether it changed anything.
func Install(agent, path string) (bool, error) {
	if p := Targets[agent].Plugin; p != "" {
		if ok, _ := Installed(agent, path); ok {
			return false, nil
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			return false, err
		}
		return true, writeFile(path, []byte(p), 0o644)
	}
	marker := []byte(Marker(agent))
	return edit(path, func(doc *object) (bool, error) {
		hooks, err := doc.object("hooks")
		if err != nil {
			return false, err
		}
		groups, err := hooks.array("SessionStart")
		if err != nil {
			return false, err
		}
		for _, g := range groups.items {
			if g.raw != nil && bytes.Contains(g.raw, marker) {
				return false, nil
			}
		}
		entry, _ := json.Marshal(map[string]any{
			"hooks": []map[string]any{{"type": "command", "command": Command(agent), "timeout": 5}},
		})
		groups.items = append(groups.items, value{raw: entry})
		return true, nil
	})
}

// Uninstall removes agent's hook from the file at path. It reports whether it
// changed anything.
func Uninstall(agent, path string) (bool, error) {
	if Targets[agent].Plugin != "" {
		b, err := os.ReadFile(path)
		if errors.Is(err, os.ErrNotExist) {
			return false, nil
		}
		if err != nil {
			return false, err
		}
		// Only remove a file tex wrote (an edited copy still names the marker).
		if !bytes.Contains(b, []byte(Marker(agent))) {
			return false, fmt.Errorf("%s was not written by tex; not removing it", path)
		}
		if err := os.Remove(path); err != nil {
			return false, err
		}
		_ = os.Remove(filepath.Dir(path)) // the plugin's own directory, if now empty
		return true, nil
	}
	marker := []byte(Marker(agent))
	if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	return edit(path, func(doc *object) (bool, error) {
		hooks := doc.get("hooks")
		if hooks == nil || hooks.expand() != nil || hooks.obj == nil {
			return false, nil
		}
		groups := hooks.obj.get("SessionStart")
		if groups == nil || groups.expand() != nil || groups.arr == nil {
			return false, nil
		}
		kept := groups.arr.items[:0]
		changed := false
		for _, g := range groups.arr.items {
			if g.raw != nil && bytes.Contains(g.raw, marker) {
				changed = true
				continue
			}
			kept = append(kept, g)
		}
		groups.arr.items = kept
		if len(kept) == 0 {
			hooks.obj.remove("SessionStart")
			if len(hooks.obj.members) == 0 {
				doc.remove("hooks")
			}
		}
		return changed, nil
	})
}

func edit(path string, f func(*object) (bool, error)) (bool, error) {
	if real, err := filepath.EvalSymlinks(path); err == nil {
		path = real
	}
	mode := os.FileMode(0o600)
	b, err := os.ReadFile(path)
	switch {
	case errors.Is(err, os.ErrNotExist):
		b = []byte("{}")
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			return false, err
		}
	case err != nil:
		return false, err
	default:
		if fi, err := os.Stat(path); err == nil {
			mode = fi.Mode().Perm()
		}
	}
	if len(bytes.TrimSpace(b)) == 0 {
		b = []byte("{}")
	}
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.UseNumber()
	v, err := decodeValue(dec, true)
	if err != nil {
		return false, fmt.Errorf("%s: %w", path, err)
	}
	if _, err := dec.Token(); err != io.EOF {
		return false, fmt.Errorf("%s: extra data after the JSON object", path)
	}
	if v.obj == nil {
		return false, fmt.Errorf("%s: not a JSON object", path)
	}
	changed, err := f(v.obj)
	if err != nil || !changed {
		return false, err
	}
	var compact bytes.Buffer
	if err := v.encode(&compact); err != nil {
		return false, err
	}
	var out bytes.Buffer
	if err := json.Indent(&out, compact.Bytes(), "", indentOf(b)); err != nil {
		return false, err
	}
	out.WriteByte('\n')
	return true, writeFile(path, out.Bytes(), mode)
}

// indentOf guesses the file's indent from its first indented line.
func indentOf(b []byte) string {
	for _, line := range strings.Split(string(b), "\n")[1:] {
		trimmed := strings.TrimLeft(line, " \t")
		if trimmed != "" && len(trimmed) < len(line) {
			return line[:len(line)-len(trimmed)]
		}
	}
	return "  "
}

func writeFile(path string, b []byte, mode os.FileMode) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".tex-hooks-*.json")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if err := tmp.Chmod(mode); err != nil {
		tmp.Close()
		return err
	}
	if _, err := tmp.Write(b); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// ---- order-keeping JSON ----

// value is an object, an array, or any other JSON value kept as raw bytes.
// Only the objects and arrays on the path being edited are decoded; the rest
// stay raw (raw != nil).
type value struct {
	obj *object
	arr *array
	raw json.RawMessage
}

type member struct {
	key string
	val *value
}

type object struct{ members []member }

type array struct{ items []value }

func (o *object) get(k string) *value {
	for _, m := range o.members {
		if m.key == k {
			return m.val
		}
	}
	return nil
}

func (o *object) remove(k string) {
	for i, m := range o.members {
		if m.key == k {
			o.members = append(o.members[:i], o.members[i+1:]...)
			return
		}
	}
}

// object returns member k as an object, adding an empty one if it is missing.
func (o *object) object(k string) (*object, error) {
	v := o.get(k)
	if v == nil {
		v = &value{obj: &object{}}
		o.members = append(o.members, member{k, v})
	}
	if err := v.expand(); err != nil {
		return nil, err
	}
	if v.obj == nil {
		return nil, fmt.Errorf("%q is not an object", k)
	}
	return v.obj, nil
}

// array returns member k as an array, adding an empty one if it is missing.
func (o *object) array(k string) (*array, error) {
	v := o.get(k)
	if v == nil {
		v = &value{arr: &array{}}
		o.members = append(o.members, member{k, v})
	}
	if err := v.expand(); err != nil {
		return nil, err
	}
	if v.arr == nil {
		return nil, fmt.Errorf("%q is not an array", k)
	}
	return v.arr, nil
}

// expand decodes a raw object or array one level, keeping its members raw.
func (v *value) expand() error {
	if v.raw == nil {
		return nil
	}
	dec := json.NewDecoder(bytes.NewReader(v.raw))
	dec.UseNumber()
	nv, err := decodeValue(dec, true)
	if err != nil {
		return err
	}
	*v = *nv
	return nil
}

// decodeValue reads one value. With top set, an object or array is decoded
// one level and its members are kept raw; otherwise the value stays raw.
func decodeValue(dec *json.Decoder, top bool) (*value, error) {
	if !top {
		var raw json.RawMessage
		if err := dec.Decode(&raw); err != nil {
			return nil, err
		}
		return &value{raw: raw}, nil
	}
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	switch tok {
	case json.Delim('{'):
		o := &object{}
		for dec.More() {
			kt, err := dec.Token()
			if err != nil {
				return nil, err
			}
			k, _ := kt.(string)
			mv, err := decodeValue(dec, false)
			if err != nil {
				return nil, err
			}
			o.members = append(o.members, member{k, mv})
		}
		if _, err := dec.Token(); err != nil {
			return nil, err
		}
		return &value{obj: o}, nil
	case json.Delim('['):
		a := &array{}
		for dec.More() {
			iv, err := decodeValue(dec, false)
			if err != nil {
				return nil, err
			}
			a.items = append(a.items, *iv)
		}
		if _, err := dec.Token(); err != nil {
			return nil, err
		}
		return &value{arr: a}, nil
	}
	b, err := json.Marshal(tok)
	if err != nil {
		return nil, err
	}
	return &value{raw: b}, nil
}

func (v *value) encode(w *bytes.Buffer) error {
	switch {
	case v.obj != nil:
		w.WriteByte('{')
		for i, m := range v.obj.members {
			if i > 0 {
				w.WriteByte(',')
			}
			if err := encodeString(w, m.key); err != nil {
				return err
			}
			w.WriteByte(':')
			if err := m.val.encode(w); err != nil {
				return err
			}
		}
		w.WriteByte('}')
	case v.arr != nil:
		w.WriteByte('[')
		for i := range v.arr.items {
			if i > 0 {
				w.WriteByte(',')
			}
			if err := v.arr.items[i].encode(w); err != nil {
				return err
			}
		}
		w.WriteByte(']')
	default:
		if err := json.Compact(w, v.raw); err != nil {
			return err
		}
	}
	return nil
}

func encodeString(w *bytes.Buffer, s string) error {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(s); err != nil {
		return err
	}
	w.Truncate(w.Len() - 1) // Encode adds a newline
	return nil
}
