package agenthook

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const existing = `{
    "model": "opus",
    "hooks": {
        "SessionStart": [
            {
                "hooks": [{"type": "command", "command": "other-tool hook", "timeout": 10}]
            }
        ],
        "Stop": []
    },
    "url": "https://x.test/?a=1&b=<2>",
    "n": 1.50
}
`

func TestInstallKeepsOrderAndIsIdempotent(t *testing.T) {
	dir := t.TempDir()
	real := filepath.Join(dir, "dotfiles-settings.json")
	if err := os.WriteFile(real, []byte(existing), 0o644); err != nil {
		t.Fatal(err)
	}
	// settings.json is a symlink into the user's dotfiles: edit the target.
	link := filepath.Join(dir, "settings.json")
	if err := os.Symlink(real, link); err != nil {
		t.Fatal(err)
	}
	changed, err := Install("claude", link)
	if err != nil || !changed {
		t.Fatalf("install: %v %v", changed, err)
	}
	if fi, err := os.Lstat(link); err != nil || fi.Mode()&os.ModeSymlink == 0 {
		t.Fatal("the symlink was replaced")
	}
	b, _ := os.ReadFile(real)
	s := string(b)
	if fi, _ := os.Stat(real); fi.Mode().Perm() != 0o644 {
		t.Errorf("mode changed to %v", fi.Mode().Perm())
	}
	for _, want := range []string{`"model"`, `"hooks"`, `"url"`, `"n"`} {
		if !strings.Contains(s, want) {
			t.Fatalf("lost %s:\n%s", want, s)
		}
	}
	if strings.Index(s, `"model"`) > strings.Index(s, `"hooks"`) || strings.Index(s, `"hooks"`) > strings.Index(s, `"url"`) {
		t.Errorf("key order changed:\n%s", s)
	}
	if !strings.Contains(s, "&b=<2>") || !strings.Contains(s, "1.50") || !strings.Contains(s, "\n    \"model\"") {
		t.Errorf("values or indent changed:\n%s", s)
	}
	if strings.Index(s, "other-tool hook") > strings.Index(s, Marker("claude")) {
		t.Errorf("tex's hook should come after the existing one:\n%s", s)
	}
	var v map[string]any
	if err := json.Unmarshal(b, &v); err != nil {
		t.Fatalf("invalid JSON: %v", err)
	}
	if ok, _ := Installed("claude", link); !ok {
		t.Fatal("Installed = false after Install")
	}

	if changed, err := Install("claude", link); err != nil || changed {
		t.Fatalf("second install changed the file: %v %v", changed, err)
	}

	if changed, err := Uninstall("claude", link); err != nil || !changed {
		t.Fatalf("uninstall: %v %v", changed, err)
	}
	b, _ = os.ReadFile(real)
	if strings.Contains(string(b), Marker("claude")) || !strings.Contains(string(b), "other-tool hook") {
		t.Fatalf("uninstall result:\n%s", b)
	}
}

func TestInstallCreatesFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sub", "settings.json")
	if ok, err := Installed("claude", path); ok || err != nil {
		t.Fatalf("Installed on a missing file: %v %v", ok, err)
	}
	if changed, err := Install("claude", path); err != nil || !changed {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(path)
	var v struct {
		Hooks map[string][]struct {
			Hooks []struct{ Type, Command string }
		}
	}
	if err := json.Unmarshal(b, &v); err != nil || v.Hooks["SessionStart"][0].Hooks[0].Command != Command("claude") {
		t.Fatalf("%v\n%s", err, b)
	}
	if changed, err := Uninstall("claude", path); err != nil || !changed {
		t.Fatal(err)
	}
	b, _ = os.ReadFile(path)
	if strings.TrimSpace(string(b)) != "{}" {
		t.Fatalf("left behind:\n%s", b)
	}
}

func TestInstallRefusesBadFiles(t *testing.T) {
	dir := t.TempDir()
	for name, content := range map[string]string{
		"comments.json": "{ // no\n}",
		"array.json":    "[]",
		"hooks.json":    `{"hooks": []}`,
	} {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := Install("claude", path); err == nil {
			t.Errorf("%s: no error", name)
		}
		if b, _ := os.ReadFile(path); string(b) != content {
			t.Errorf("%s was changed", name)
		}
	}
}

func TestAgentsDontTouchEachOther(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hooks.json")
	for _, a := range []string{"claude", "codex"} {
		if changed, err := Install(a, path); err != nil || !changed {
			t.Fatalf("%s: %v %v", a, changed, err)
		}
	}
	if changed, err := Uninstall("claude", path); err != nil || !changed {
		t.Fatal(err)
	}
	if ok, _ := Installed("codex", path); !ok {
		t.Fatal("removing claude's hook removed codex's")
	}
	if ok, _ := Installed("claude", path); ok {
		t.Fatal("claude's hook is still there")
	}
}

func TestTargetPaths(t *testing.T) {
	t.Setenv("CODEX_HOME", "/tmp/cx")
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	if p, _ := Targets["codex"].Path(); p != "/tmp/cx/hooks.json" {
		t.Errorf("codex: %s", p)
	}
	if p, _ := Targets["claude"].Path(); !strings.HasSuffix(p, "/.claude/settings.json") {
		t.Errorf("claude: %s", p)
	}
}

func TestOpencodePlugin(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("OPENCODE_CONFIG_DIR", dir)
	path, _ := Targets["opencode"].Path()
	if path != filepath.Join(dir, "plugins", "tex", "tui.ts") {
		t.Fatalf("path %s", path)
	}
	if !strings.Contains(opencodePlugin, Marker("opencode")) {
		t.Fatal("plugin source lacks the marker")
	}
	if changed, err := Install("opencode", path); err != nil || !changed {
		t.Fatal(err)
	}
	if ok, _ := Installed("opencode", path); !ok {
		t.Fatal("not installed")
	}
	if changed, _ := Install("opencode", path); changed {
		t.Fatal("second install changed it")
	}
	if changed, err := Uninstall("opencode", path); err != nil || !changed {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Dir(path)); !os.IsNotExist(err) {
		t.Fatal("plugin dir left behind")
	}
	// A file someone else wrote there is never removed.
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	_ = os.WriteFile(path, []byte("mine"), 0o644)
	if _, err := Uninstall("opencode", path); err == nil {
		t.Fatal("removed a foreign file")
	}
}
