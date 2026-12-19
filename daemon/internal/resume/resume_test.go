package resume

import (
	"encoding/binary"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

const sid = "7c1e0b52-93a4-4d1f-a6f0-2f4b8e1d9c33"

func TestClaudeCommand(t *testing.T) {
	r := Rules["claude"]
	cases := []struct {
		args []string
		want []string
	}{
		{nil, []string{"claude", "--resume", sid}},
		{[]string{"--model", "opus", "fix the bug"}, []string{"claude", "--resume", sid, "--model", "opus"}},
		{[]string{"--model=opus", "--dangerously-skip-permissions"}, []string{"claude", "--resume", sid, "--model=opus", "--dangerously-skip-permissions"}},
		{[]string{"--resume", "0000", "-c", "--session-id", "x", "--fork-session"}, []string{"claude", "--resume", sid}},
		{[]string{"--add-dir", "/a", "/b", "--verbose"}, []string{"claude", "--resume", sid, "--add-dir", "/a", "/b", "--verbose"}},
		{[]string{"--unknown", "--model", "sonnet", "--", "--model", "x"}, []string{"claude", "--resume", sid, "--model", "sonnet"}},
	}
	for _, c := range cases {
		got, err := r.Command("claude", sid, c.args)
		if err != nil || !reflect.DeepEqual(got, c.want) {
			t.Errorf("Command(%q) = %q, %v; want %q", c.args, got, err, c.want)
		}
	}
	if _, err := r.Command("claude", sid, []string{"-p", "hi"}); !errors.Is(err, ErrNotResumable) {
		t.Errorf("print mode: %v", err)
	}
	if _, err := r.Command("claude", "; rm -rf ~", nil); err == nil {
		t.Error("a session id that isn't a UUID was accepted")
	}
}

func TestCodexCommand(t *testing.T) {
	r := Rules["codex"]
	const id = "019a2f7e-5b1c-7d3e-9f40-6a8b2c1d0e57"
	cases := []struct {
		args []string
		want []string
	}{
		{nil, []string{"codex", "resume", id}},
		{[]string{"-m", "o3", "--yolo", "fix it"}, []string{"codex", "resume", "-m", "o3", "--yolo", id}},
		{[]string{"resume", "--last", "-c", "model=x"}, []string{"codex", "resume", "-c", "model=x", id}},
		{[]string{"fork", "0000", "-s", "read-only"}, []string{"codex", "resume", "-s", "read-only", id}},
		{[]string{"-C", "/elsewhere", "--remote", "unix://", "-p", "work"}, []string{"codex", "resume", "-p", "work", id}},
	}
	for _, c := range cases {
		got, err := r.Command("codex", id, c.args)
		if err != nil || !reflect.DeepEqual(got, c.want) {
			t.Errorf("Command(%q) = %q, %v; want %q", c.args, got, err, c.want)
		}
	}
	for _, args := range [][]string{{"exec", "hi"}, {"e", "hi"}, {"-m", "o3", "review"}, {"--cd", "/x", "exec"}} {
		if _, err := r.Command("codex", id, args); !errors.Is(err, ErrNotResumable) {
			t.Errorf("%q: %v", args, err)
		}
	}
}

func TestOpencodeCommand(t *testing.T) {
	r := Rules["opencode"]
	const id = "ses_0123456789abABCDEFGHIJ1234"
	got, err := r.Command("/opt/homebrew/bin/opencode", id, []string{"--auto", "-s", "ses_old", "-p", "hi", "/some/dir"})
	if err != nil || strings.Join(got, " ") != "/opt/homebrew/bin/opencode -s "+id+" --auto" {
		t.Fatalf("%q %v", got, err)
	}
	if _, err := r.Command("opencode", id, []string{"run", "hello"}); !errors.Is(err, ErrNotResumable) {
		t.Fatalf("run: %v", err)
	}
	if _, err := r.Command("opencode", "ses; rm", nil); err == nil {
		t.Fatal("bad id accepted")
	}
}

func TestAgentArgs(t *testing.T) {
	r := Rules["claude"]
	for _, c := range []struct {
		argv []string
		prog string
		ok   bool
	}{
		{[]string{"/Users/me/.local/bin/claude", "--model", "opus"}, "/Users/me/.local/bin/claude", true},
		{[]string{"claude"}, "claude", true},
		{[]string{"node", "--no-warnings", "/opt/homebrew/bin/claude", "-c"}, "/opt/homebrew/bin/claude", true},
		{[]string{"node", "server.js", "claude"}, "", false},
		{[]string{"-zsh"}, "", false},
		{nil, "", false},
	} {
		prog, _, ok := r.AgentArgs(c.argv)
		if ok != c.ok || prog != c.prog {
			t.Errorf("AgentArgs(%q) = %q, %v", c.argv, prog, ok)
		}
	}
}

func TestParseProcArgs2(t *testing.T) {
	b := make([]byte, 4)
	binary.LittleEndian.PutUint32(b, 3)
	b = append(b, "/usr/local/bin/claude\x00\x00\x00\x00claude\x00--model\x00opus\x00PATH=/bin\x00CLAUDE_CONFIG_DIR=/c\x00\x00junk"...)
	argv, env, err := ParseProcArgs2(b)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(argv, []string{"claude", "--model", "opus"}) || !reflect.DeepEqual(env, []string{"PATH=/bin", "CLAUDE_CONFIG_DIR=/c"}) {
		t.Fatalf("argv %q env %q", argv, env)
	}
	if _, _, err := ParseProcArgs2([]byte{1}); err == nil {
		t.Fatal("short buffer accepted")
	}
}

func TestLaunch(t *testing.T) {
	rec := &Record{Command: []string{"/bin/claude", "--resume", sid}, Env: []string{"CLAUDE_CONFIG_DIR=/c d"}}
	got, ok := Launch([]string{"/bin/zsh", "-l"}, rec)
	want := []string{"/bin/zsh", "-l", "-i", "-c", `"$@"; exec "$0" -l`, "/bin/zsh", "/usr/bin/env", "CLAUDE_CONFIG_DIR=/c d", "/bin/claude", "--resume", sid}
	if !ok || !reflect.DeepEqual(got, want) {
		t.Fatalf("zsh: %q", got)
	}
	got, ok = Launch([]string{"/opt/homebrew/bin/fish", "-l"}, &Record{Command: []string{"claude", "--append-system-prompt", `it's \ ok`}})
	if !ok || got[4] != `'claude' '--append-system-prompt' 'it\'s \\ ok'; exec '/opt/homebrew/bin/fish' -l` {
		t.Fatalf("fish: %q", got)
	}
	if _, ok := Launch([]string{"/bin/bash", "-c", "make"}, rec); ok {
		t.Fatal("bash -c got a launch")
	}
	if _, ok := Launch([]string{"/bin/bash", "-lc", "make"}, rec); ok {
		t.Fatal("bash -lc got a launch")
	}
	if _, ok := Launch([]string{"/bin/bash", "--login"}, rec); !ok {
		t.Fatal("bash --login got no launch")
	}
	if _, ok := Launch([]string{"/usr/bin/top"}, rec); ok {
		t.Fatal("non-shell command got a launch")
	}
}

// fakeProc is a process table: pid → parent and argv.
type fakeProc struct {
	parent map[int]int
	argv   map[int][]string
	env    map[int][]string
}

func (f fakeProc) Parent(pid int) int { return f.parent[pid] }
func (f fakeProc) Args(pid int) ([]string, []string, error) {
	a, ok := f.argv[pid]
	if !ok {
		return nil, nil, errors.New("no such process")
	}
	return a, f.env[pid], nil
}
func (f fakeProc) Exe(int) string { return "" }

func TestFind(t *testing.T) {
	// pane shell 10 → claude 11 → sh 12 → tex 13 (the hook)
	p := fakeProc{
		parent: map[int]int{10: 1, 11: 10, 12: 11, 13: 12, 20: 1, 21: 20},
		argv: map[int][]string{
			10: {"-zsh"}, 11: {"/x/claude", "--model", "opus", "hello"}, 12: {"/bin/sh", "-c", "…"}, 13: {"tex"},
			20: {"-zsh"}, 21: {"/x/claude"},
		},
		env: map[int][]string{11: {"PATH=/bin", "CLAUDE_CONFIG_DIR=/c", "SECRET=1"}},
	}
	rec, err := Find(p, Rules["claude"], 13, 10, sid, "/proj")
	if err != nil {
		t.Fatal(err)
	}
	if rec.OwnerPID != 11 || !reflect.DeepEqual(rec.Command, []string{"/x/claude", "--resume", sid, "--model", "opus"}) ||
		!reflect.DeepEqual(rec.Env, []string{"CLAUDE_CONFIG_DIR=/c"}) || rec.Cwd != "/proj" {
		t.Fatalf("record %+v", rec)
	}
	if _, err := Find(p, Rules["claude"], 21, 10, sid, "/proj"); err == nil {
		t.Fatal("an agent in another pane was accepted")
	}
	if _, err := Find(p, Rules["claude"], 12, 20, sid, "/proj"); err == nil {
		t.Fatal("wrong pane accepted")
	}
	if _, err := Find(p, Rules["claude"], 10, 10, sid, "/proj"); err == nil {
		t.Fatal("found claude where there is none")
	}
}

func TestProgramPath(t *testing.T) {
	dir := t.TempDir()
	bin := filepath.Join(dir, "bin")
	other := filepath.Join(dir, "other")
	for _, d := range []string{bin, other} {
		if err := os.Mkdir(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	real := filepath.Join(dir, "claude-2.0")
	if err := os.WriteFile(real, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(real, filepath.Join(bin, "claude")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(other, "claude"), []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	env := []string{"PATH=.:" + bin}
	if got := ProgramPath("claude", env, real); got != filepath.Join(bin, "claude") {
		t.Errorf("resolved %q", got)
	}
	// The first file PATH finds isn't the running program: stay with the bare name.
	if got := ProgramPath("claude", []string{"PATH=" + other + ":" + bin}, real); got != "claude" {
		t.Errorf("planted file chosen: %q", got)
	}
	if got := ProgramPath("/abs/claude", env, real); got != "/abs/claude" {
		t.Errorf("absolute: %q", got)
	}
	if got := ProgramPath("./claude", env, real); got != "claude" {
		t.Errorf("relative: %q", got)
	}
}
