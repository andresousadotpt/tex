package cli

import (
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"tex/internal/proto"
)

// TestMain lets the test binary act as the `tex` binary: the CLI re-executes
// os.Executable() to start the daemon, which is this test binary here.
func TestMain(m *testing.M) {
	if os.Getenv("TEX_CLI_TEST_MAIN") == "1" {
		os.Exit(Execute())
	}
	os.Exit(m.Run())
}

func TestCLIAutoStartDaemonize(t *testing.T) {
	dir, err := os.MkdirTemp("", "tc")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := filepath.Join(dir, "t.sock")
	logPath := filepath.Join(dir, "texd.log")
	self, _ := os.Executable()
	env := append(os.Environ(),
		"TEX_CLI_TEST_MAIN=1", "TEX_SOCKET="+socket, "TEX_LOG="+logPath, "TEX_SKIP_LOGIN_ENV=1")
	run := func(args ...string) (string, error) {
		cmd := exec.Command(self, args...)
		cmd.Env = env
		out, err := cmd.CombinedOutput()
		return string(out), err
	}
	t.Cleanup(func() { run("daemon", "stop") })

	if out, err := run("daemon", "status"); err == nil || !strings.Contains(out, "not running") {
		t.Fatalf("status before start: %v %s", err, out)
	}
	out, err := run("new", "-d", "-s", "demo", "-c", dir, "--", "/bin/sh")
	if err != nil {
		t.Fatalf("new: %v %s", err, out)
	}
	if !strings.HasPrefix(out, "demo\ts_") {
		t.Fatalf("new output: %q", out)
	}
	out, err = run("ls")
	if err != nil || !regexp.MustCompile(`(?m)^demo\s+s_\w+\s+1\s+0\s`).MatchString(out) {
		t.Fatalf("ls: %v\n%s", err, out)
	}
	out, err = run("daemon", "status")
	if err != nil {
		t.Fatalf("status: %v %s", err, out)
	}
	m := regexp.MustCompile(`pid:\s+(\d+)`).FindStringSubmatch(out)
	if m == nil {
		t.Fatalf("no pid in status: %s", out)
	}
	pid, _ := strconv.Atoi(m[1])
	ppid, err := exec.Command("ps", "-o", "ppid=", "-p", strconv.Itoa(pid)).Output()
	if err != nil || strings.TrimSpace(string(ppid)) != "1" {
		t.Fatalf("daemon %d not reparented to launchd: ppid=%q err=%v", pid, ppid, err)
	}
	logged, _ := os.ReadFile(logPath)
	if !strings.Contains(string(logged), "listening on "+socket) {
		t.Fatalf("log %s: %s", logPath, logged)
	}
	if out, err := run("kill", "demo"); err != nil {
		t.Fatalf("kill: %v %s", err, out)
	}
	if out, _ := run("ls"); strings.Contains(out, "demo") {
		t.Fatalf("demo still listed: %s", out)
	}
	if out, err := run("daemon", "stop"); err != nil || !strings.Contains(out, "stopped") {
		t.Fatalf("stop: %v %s", err, out)
	}
	deadline := time.Now().Add(3 * time.Second)
	for exec.Command("kill", "-0", strconv.Itoa(pid)).Run() == nil {
		if time.Now().After(deadline) {
			t.Fatalf("daemon %d still running after stop", pid)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func TestResolvePane(t *testing.T) {
	sessions := []proto.Session{
		{ID: "s_1", Name: "a", Panes: []proto.Pane{{ID: "p_1", Status: "exited"}, {ID: "p_2", Status: "running"}}},
		{ID: "s_2", Name: "b", Panes: []proto.Pane{{ID: "p_3", Status: "running"}}},
	}
	for target, want := range map[string]string{"": "p_3", "a": "p_2", "s_2": "p_3", "p_1": "p_1"} {
		if got, err := resolvePane(sessions, target); err != nil || got != want {
			t.Errorf("resolvePane(%q) = %q, %v; want %q", target, got, err, want)
		}
	}
	if _, err := resolvePane(sessions, "nope"); err == nil {
		t.Error("unknown target should fail")
	}
}
