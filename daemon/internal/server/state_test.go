package server

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"tex/internal/proto"
	"tex/internal/resume"
)

const testSID = "7c1e0b52-93a4-4d1f-a6f0-2f4b8e1d9c33"

// startStateDaemon runs a server that saves to dir/state.json, restoring it first.
func startStateDaemon(t *testing.T, dir string, cfg Config) (string, *Server) {
	t.Helper()
	sockDir, err := os.MkdirTemp("", "tx")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(sockDir) })
	socket := filepath.Join(sockDir, "t.sock")
	ln, err := Listen(socket)
	if err != nil {
		t.Fatal(err)
	}
	cfg.SocketPath = socket
	cfg.StatePath = filepath.Join(dir, "state.json")
	if cfg.Env == nil {
		cfg.Env = []string{"HOME=" + dir, "PATH=/usr/bin:/bin", "SHELL=/bin/sh"}
	}
	srv := New(cfg)
	if err := srv.Restore(); err != nil {
		t.Fatal(err)
	}
	go func() { _ = srv.Serve(ln); ln.Close() }()
	t.Cleanup(srv.Shutdown)
	return socket, srv
}

func readState(t *testing.T, dir string) savedState {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, "state.json"))
	if err != nil {
		t.Fatal(err)
	}
	fi, _ := os.Stat(filepath.Join(dir, "state.json"))
	if fi.Mode().Perm() != 0o600 {
		t.Fatalf("state.json mode %v", fi.Mode().Perm())
	}
	var st savedState
	if err := json.Unmarshal(b, &st); err != nil {
		t.Fatal(err)
	}
	return st
}

func TestSessionsAreRestoredWithTheirIDs(t *testing.T) {
	dir := t.TempDir()
	work := filepath.Join(dir, "work")
	if err := os.Mkdir(work, 0o755); err != nil {
		t.Fatal(err)
	}
	socket, srv := startStateDaemon(t, dir, Config{})
	c := dial(t, socket)
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Name: "proj", Cwd: work, Command: []string{"/bin/sh"}, Cols: 90, Rows: 30}, &created); err != nil {
		t.Fatal(err)
	}
	var second proto.PaneCreated
	if err := c.Call(&proto.Request{Type: "new_pane", SessionID: created.Session.ID, Cwd: dir, Command: []string{"/bin/sh"}}, &second); err != nil {
		t.Fatal(err)
	}
	if err := c.Call(&proto.Request{Type: "rename_pane", PaneID: second.Pane.ID, Name: "logs"}, nil); err != nil {
		t.Fatal(err)
	}
	// A killed pane is not saved.
	var gone proto.PaneCreated
	if err := c.Call(&proto.Request{Type: "new_pane", SessionID: created.Session.ID, Command: []string{"/bin/sh"}}, &gone); err != nil {
		t.Fatal(err)
	}
	if err := c.Call(&proto.Request{Type: "kill_pane", PaneID: gone.Pane.ID}, nil); err != nil {
		t.Fatal(err)
	}
	c.Close()

	deadline := time.Now().Add(5 * time.Second)
	for {
		if st, err := os.ReadFile(filepath.Join(dir, "state.json")); err == nil && strings.Contains(string(st), `"logs"`) && !strings.Contains(string(st), gone.Pane.ID) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("state was not saved")
		}
		time.Sleep(50 * time.Millisecond)
	}
	srv.Shutdown()
	st := readState(t, dir)
	if len(st.Sessions) != 1 || len(st.Sessions[0].Panes) != 2 {
		t.Fatalf("saved %+v", st)
	}

	socket2, _ := startStateDaemon(t, dir, Config{})
	c2 := dial(t, socket2)
	defer c2.Close()
	sessions, err := c2.List()
	if err != nil {
		t.Fatal(err)
	}
	if len(sessions) != 1 || sessions[0].ID != created.Session.ID || sessions[0].Name != "proj" || !sessions[0].CreatedAt.Equal(created.Session.CreatedAt) {
		t.Fatalf("restored sessions: %+v", sessions)
	}
	ps := sessions[0].Panes
	if len(ps) != 2 || ps[0].ID != created.Session.Panes[0].ID || ps[1].ID != second.Pane.ID || ps[1].Name != "logs" {
		t.Fatalf("restored panes: %+v", ps)
	}
	if ps[0].Status != "running" || ps[0].Cols != 90 || ps[0].Rows != 30 || !sameDir(ps[0].Cwd, work) {
		t.Fatalf("restored pane: %+v", ps[0])
	}
}

func TestDiscardDeletesState(t *testing.T) {
	dir := t.TempDir()
	socket, srv := startStateDaemon(t, dir, Config{})
	c := dial(t, socket)
	if err := c.Call(&proto.Request{Type: "new_session", Command: []string{"/bin/sh"}}, nil); err != nil {
		t.Fatal(err)
	}
	c.Close()
	srv.save()
	if _, err := os.Stat(filepath.Join(dir, "state.json")); err != nil {
		t.Fatal(err)
	}
	srv.shutdown(true)
	if _, err := os.Stat(filepath.Join(dir, "state.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("state.json still there: %v", err)
	}
}

// reportProc pretends the test process (the reporter) runs under a claude
// process (pid 999990) whose parent is the pane's shell.
type reportProc struct{ pane int }

func (p reportProc) Parent(pid int) int {
	switch pid {
	case os.Getpid():
		return 999990
	case 999990:
		return p.pane
	}
	return 1
}

func (p reportProc) Args(pid int) ([]string, []string, error) {
	switch pid {
	case 999990:
		return []string{"/opt/claude", "--model", "opus", "do things"}, []string{"CLAUDE_CONFIG_DIR=/cfg"}, nil
	case p.pane:
		return []string{"/bin/sh"}, nil, nil
	}
	return []string{"tex"}, nil, nil
}

func (reportProc) Exe(int) string { return "" }

func TestAgentReportIsSavedAndResumed(t *testing.T) {
	dir := t.TempDir()
	proj := filepath.Join(dir, "proj")
	if err := os.Mkdir(proj, 0o755); err != nil {
		t.Fatal(err)
	}
	rp := &reportProc{}
	socket, srv := startStateDaemon(t, dir, Config{Proc: procFunc(func() resume.Proc { return *rp })})
	c := dial(t, socket)
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Cwd: proj, Command: []string{"/bin/bash"}}, &created); err != nil {
		t.Fatal(err)
	}
	p := created.Session.Panes[0]
	rp.pane = p.PID

	bad := []*proto.Request{
		{Type: "agent_report", PaneID: p.ID, Agent: "nope", AgentSessionID: testSID, Cwd: proj},
		{Type: "agent_report", PaneID: p.ID, Agent: "claude", AgentSessionID: "not-a-uuid", Cwd: proj},
		{Type: "agent_report", PaneID: p.ID, Agent: "claude", AgentSessionID: testSID, Cwd: "relative"},
		{Type: "agent_report", PaneID: "p_none", Agent: "claude", AgentSessionID: testSID, Cwd: proj},
	}
	for _, r := range bad {
		if err := c.Call(r, nil); err == nil {
			t.Errorf("accepted %+v", r)
		}
	}
	if err := c.Call(&proto.Request{Type: "agent_report", PaneID: p.ID, Agent: "claude", AgentSessionID: testSID, Cwd: proj}, nil); err != nil {
		t.Fatal(err)
	}
	sessions, _ := c.List()
	if r := sessions[0].Panes[0].Resume; r == nil || r.Agent != "claude" {
		t.Fatalf("pane resume: %+v", sessions[0].Panes[0])
	}
	c.Close()
	srv.Shutdown()

	st := readState(t, dir)
	rec := st.Sessions[0].Panes[0].Resume
	if rec == nil || strings.Join(rec.Command, " ") != "/opt/claude --resume "+testSID+" --model opus" ||
		strings.Join(rec.Env, " ") != "CLAUDE_CONFIG_DIR=/cfg" || rec.Cwd != proj {
		t.Fatalf("saved record: %+v", rec)
	}

	// Make the saved command something that runs here, then restart: the
	// restored bash runs it first and is then a shell again.
	rec.Command = []string{"/bin/echo", "RESUMED", testSID}
	rec.Env = nil
	if err := writeState(filepath.Join(dir, "state.json"), st); err != nil {
		t.Fatal(err)
	}
	socket2, _ := startStateDaemon(t, dir, Config{Proc: procFunc(func() resume.Proc { return *rp })})
	c2 := dial(t, socket2)
	defer c2.Close()
	sessions, err := c2.List()
	if err != nil {
		t.Fatal(err)
	}
	rp2 := sessions[0].Panes[0]
	if rp2.ID != p.ID || strings.Join(rp2.Command, " ") != "/bin/bash" || rp2.Resume == nil {
		t.Fatalf("restored pane: %+v", rp2)
	}
	if err := c2.Call(&proto.Request{Type: "attach", PaneID: p.ID, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c2, "screen", 10*time.Second, func(b []byte) bool {
		return hasLine(decodeScreen(t, b), "RESUMED "+testSID)
	})
	if err := c2.Send(&proto.Request{Type: "input", PaneID: p.ID, Data: []byte("echo shell-$((40+2))\n")}); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c2, "screen", 10*time.Second, func(b []byte) bool {
		return hasLine(decodeScreen(t, b), "shell-42")
	})
}

// procFunc reads the process table through f each time, so a test can set the
// pane's pid after the server started.
type procFunc func() resume.Proc

func (f procFunc) Parent(pid int) int                       { return f().Parent(pid) }
func (f procFunc) Args(pid int) ([]string, []string, error) { return f().Args(pid) }
func (f procFunc) Exe(pid int) string                       { return f().Exe(pid) }

func sameDir(a, b string) bool {
	ra, err1 := filepath.EvalSymlinks(a)
	rb, err2 := filepath.EvalSymlinks(b)
	return err1 == nil && err2 == nil && ra == rb
}
