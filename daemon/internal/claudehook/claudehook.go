// Package claudehook adds tex's SessionStart hook to Claude Code's
// settings.json, and removes it. The hook runs `tex __internal agent-report
// claude` in tex panes, so the daemon can resume the session after a restart.
//
// Edits keep the file's key order and indentation, and follow a symlinked
// settings.json to the file it points at.
package claudehook

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Marker identifies tex's hook in settings.json.
const Marker = "__internal agent-report claude"

// Command is the hook command. It does nothing outside tex panes, and never
// fails or prints, because Claude Code adds a SessionStart hook's output to
// the conversation.
const Command = `/bin/sh -c '[ -n "$TEX_PANE" ] && [ -x "$TEX_CLI" ] && "$TEX_CLI" ` + Marker + ` >/dev/null 2>&1; exit 0'`

// SettingsPath returns Claude Code's user settings file.
func SettingsPath() (string, error) {
	if d := os.Getenv("CLAUDE_CONFIG_DIR"); d != "" {
		return filepath.Join(d, "settings.json"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".claude", "settings.json"), nil
}

// Installed reports whether the settings file at path has tex's hook.
func Installed(path string) (bool, error) {
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return bytes.Contains(b, []byte(Marker)), nil
}

// Install adds the hook to the file at path, creating it if needed. It
// reports whether it changed anything.
func Install(path string) (bool, error) {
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
			if g.raw != nil && bytes.Contains(g.raw, []byte(Marker)) {
				return false, nil
			}
		}
		entry, _ := json.Marshal(map[string]any{
			"hooks": []map[string]any{{"type": "command", "command": Command, "timeout": 5}},
		})
		groups.items = append(groups.items, value{raw: entry})
		return true, nil
	})
}

// Uninstall removes the hook from the file at path. It reports whether it
// changed anything.
func Uninstall(path string) (bool, error) {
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
			if g.raw != nil && bytes.Contains(g.raw, []byte(Marker)) {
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
	tmp, err := os.CreateTemp(filepath.Dir(path), ".settings-*.json")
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
