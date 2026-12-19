package server

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"tex/internal/client"
	"tex/internal/proto"
)

// startDaemonCfg is startDaemon with a custom closed-stack config.
func startDaemonCfg(t *testing.T, grace time.Duration, max int) (string, *Server) {
	t.Helper()
	dir, err := os.MkdirTemp("", "tx")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	socket := filepath.Join(dir, "t.sock")
	ln, err := Listen(socket)
	if err != nil {
		t.Fatal(err)
	}
	srv := New(Config{SocketPath: socket, Env: os.Environ(), CloseGrace: grace, ClosedMax: max})
	go func() {
		_ = srv.Serve(ln)
		ln.Close()
	}()
	t.Cleanup(srv.Shutdown)
	return socket, srv
}

func newSess(t *testing.T, c *client.Client, name string, cmd ...string) proto.Session {
	t.Helper()
	if len(cmd) == 0 {
		cmd = []string{"/bin/sh"}
	}
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Name: name, Cwd: os.TempDir(), Command: cmd}, &created); err != nil {
		t.Fatal(err)
	}
	return created.Session
}

func newPaneIn(t *testing.T, c *client.Client, sid string) proto.Pane {
	t.Helper()
	var created proto.PaneCreated
	if err := c.Call(&proto.Request{Type: "new_pane", SessionID: sid, Cwd: os.TempDir(), Command: []string{"/bin/sh"}}, &created); err != nil {
		t.Fatal(err)
	}
	return created.Pane
}

// listedPanes returns session id -> pane ids, in order.
func listedPanes(t *testing.T, c *client.Client) map[string][]string {
	t.Helper()
	sessions, err := c.List()
	if err != nil {
		t.Fatal(err)
	}
	out := map[string][]string{}
	for _, ss := range sessions {
		for _, p := range ss.Panes {
			out[ss.ID] = append(out[ss.ID], p.ID)
		}
		if len(ss.Panes) == 0 {
			out[ss.ID] = nil
		}
	}
	return out
}

func undo(t *testing.T, c *client.Client) (*proto.PaneCreated, *proto.SessionCreated) {
	t.Helper()
	payload, err := c.Request(&proto.Request{Type: "undo_close"})
	if err != nil {
		t.Fatal(err)
	}
	env, _ := proto.PeekType(payload)
	switch env.Type {
	case "pane_created":
		var pc proto.PaneCreated
		_ = proto.Decode(payload, &pc)
		return &pc, nil
	case "session_created":
		var sc proto.SessionCreated
		_ = proto.Decode(payload, &sc)
		return nil, &sc
	}
	t.Fatalf("undo_close reply %s", payload)
	return nil, nil
}

func alive(pid int) bool { return syscall.Kill(pid, 0) == nil }

func waitDead(t *testing.T, pid int) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for alive(pid) {
		if time.Now().After(deadline) {
			t.Fatalf("pid %d still alive", pid)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestClosePaneHidesAndUndoRestores(t *testing.T) {
	socket, _ := startDaemonCfg(t, time.Minute, 0)
	c := dial(t, socket)
	defer c.Close()
	ss := newSess(t, c, "undo")
	p1 := ss.Panes[0]
	p2 := newPaneIn(t, c, ss.ID)
	p3 := newPaneIn(t, c, ss.ID)

	if err := c.Call(&proto.Request{Type: "close_pane", PaneID: p2.ID}, nil); err != nil {
		t.Fatal(err)
	}
	if got := listedPanes(t, c)[ss.ID]; len(got) != 2 || got[0] != p1.ID || got[1] != p3.ID {
		t.Fatalf("after close: %v", got)
	}
	// Hidden panes are unknown to other requests and don't count in status.
	if err := c.Call(&proto.Request{Type: "attach", PaneID: p2.ID}, nil); err == nil {
		t.Fatal("attach to a closed pane should fail")
	}
	var st proto.Status
	if err := c.Call(&proto.Request{Type: "status"}, &st); err != nil {
		t.Fatal(err)
	}
	if st.PanesRunning != 2 {
		t.Fatalf("status counts closed panes: %+v", st)
	}
	// The process keeps running.
	if !alive(p2.PID) {
		t.Fatal("closed pane's process was killed")
	}

	pc, _ := undo(t, c)
	if pc == nil || pc.Pane.ID != p2.ID || pc.Pane.SessionID != ss.ID || pc.Pane.Status != "running" {
		t.Fatalf("reopened: %+v", pc)
	}
	if got := listedPanes(t, c)[ss.ID]; len(got) != 3 || got[1] != p2.ID {
		t.Fatalf("after undo, position: %v", got)
	}
	// Nothing left to reopen.
	_, err := c.Request(&proto.Request{Type: "undo_close"})
	var re *client.RemoteError
	if !errors.As(err, &re) || !strings.Contains(re.Message, "nothing to reopen") {
		t.Fatalf("want nothing to reopen, got %v", err)
	}
}

func TestUndoCloseIsLIFOAndRecreatesSession(t *testing.T) {
	socket, _ := startDaemonCfg(t, time.Minute, 0)
	c := dial(t, socket)
	defer c.Close()
	a := newSess(t, c, "alpha")
	b := newSess(t, c, "beta")
	a2 := newPaneIn(t, c, a.ID)

	// Close a pane, then the last pane of alpha (alpha disappears), then session beta.
	for _, r := range []proto.Request{
		{Type: "close_pane", PaneID: a2.ID},
		{Type: "close_pane", PaneID: a.Panes[0].ID},
		{Type: "close_session", SessionID: b.ID},
	} {
		if err := c.Call(&r, nil); err != nil {
			t.Fatal(err)
		}
	}
	if got := listedPanes(t, c); len(got) != 0 {
		t.Fatalf("everything should be hidden: %v", got)
	}
	// Errors for unknown ids.
	if err := c.Call(&proto.Request{Type: "close_pane", PaneID: a2.ID}, nil); err == nil {
		t.Fatal("closing a closed pane should fail")
	}
	if err := c.Call(&proto.Request{Type: "close_session", SessionID: "s_none"}, nil); err == nil {
		t.Fatal("closing an unknown session should fail")
	}

	_, sc := undo(t, c)
	if sc == nil || sc.Session.ID != b.ID || sc.Session.Name != "beta" || len(sc.Session.Panes) != 1 || sc.Session.Panes[0].ID != b.Panes[0].ID {
		t.Fatalf("first undo should reopen beta: %+v", sc)
	}
	pc, _ := undo(t, c)
	if pc == nil || pc.Pane.ID != a.Panes[0].ID {
		t.Fatalf("second undo: %+v", pc)
	}
	sessions, _ := c.List()
	if len(sessions) != 2 || sessions[0].ID != a.ID || sessions[0].Name != "alpha" || sessions[1].ID != b.ID {
		t.Fatalf("alpha recreated with its id, name and order: %+v", sessions)
	}
	pc, _ = undo(t, c)
	if pc == nil || pc.Pane.ID != a2.ID {
		t.Fatalf("third undo: %+v", pc)
	}
	if got := listedPanes(t, c)[a.ID]; len(got) != 2 || got[0] != a.Panes[0].ID || got[1] != a2.ID {
		t.Fatalf("alpha panes: %v", got)
	}
}

func TestClosedPaneKilledAfterGrace(t *testing.T) {
	socket, _ := startDaemonCfg(t, 200*time.Millisecond, 0)
	c := dial(t, socket)
	defer c.Close()
	ss := newSess(t, c, "grace")
	if err := c.Call(&proto.Request{Type: "close_session", SessionID: ss.ID}, nil); err != nil {
		t.Fatal(err)
	}
	waitDead(t, ss.Panes[0].PID)
	if _, err := c.Request(&proto.Request{Type: "undo_close"}); err == nil {
		t.Fatal("an expired item must not be reopenable")
	}
}

func TestClosedStackIsBounded(t *testing.T) {
	socket, _ := startDaemonCfg(t, time.Minute, 2)
	c := dial(t, socket)
	defer c.Close()
	var sess []proto.Session
	for _, n := range []string{"one", "two", "three"} {
		sess = append(sess, newSess(t, c, n))
	}
	for _, ss := range sess {
		if err := c.Call(&proto.Request{Type: "close_session", SessionID: ss.ID}, nil); err != nil {
			t.Fatal(err)
		}
	}
	waitDead(t, sess[0].Panes[0].PID) // pushed out by the bound
	if !alive(sess[1].Panes[0].PID) || !alive(sess[2].Panes[0].PID) {
		t.Fatal("items within the bound must keep running")
	}
	_, a := undo(t, c)
	_, b := undo(t, c)
	if a == nil || b == nil || a.Session.ID != sess[2].ID || b.Session.ID != sess[1].ID {
		t.Fatalf("undo order: %+v %+v", a, b)
	}
	if _, err := c.Request(&proto.Request{Type: "undo_close"}); err == nil {
		t.Fatal("the evicted session must not come back")
	}
}

func TestReopenPaneAfterProcessExit(t *testing.T) {
	socket, srv := startDaemonCfg(t, time.Minute, 0)
	c := dial(t, socket)
	defer c.Close()
	if err := c.Call(&proto.Request{Type: "subscribe"}, nil); err != nil {
		t.Fatal(err)
	}
	ss := newSess(t, c, "exits", "/bin/sh", "-c", "read x; exit 4")
	p := ss.Panes[0]
	if err := c.Call(&proto.Request{Type: "close_pane", PaneID: p.ID}, nil); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Kill(p.PID, syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	waitDead(t, p.PID)
	// Wait until the hidden pane has noticed the exit.
	deadline := time.Now().Add(5 * time.Second)
	for {
		srv.mu.Lock()
		running := srv.closed[0].pane.Running()
		srv.mu.Unlock()
		if !running {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("closed pane never exited")
		}
		time.Sleep(20 * time.Millisecond)
	}
	pc, _ := undo(t, c)
	if pc == nil || pc.Pane.ID != p.ID || pc.Pane.Status != "exited" {
		t.Fatalf("reopened exited pane: %+v", pc)
	}
	// Still attachable: the screen was kept.
	if err := c.Call(&proto.Request{Type: "attach", PaneID: p.ID}, nil); err != nil {
		t.Fatal(err)
	}
}

func TestShutdownKillsClosedPanes(t *testing.T) {
	socket, srv := startDaemonCfg(t, time.Hour, 0)
	c := dial(t, socket)
	defer c.Close()
	ss := newSess(t, c, "bye")
	if err := c.Call(&proto.Request{Type: "close_session", SessionID: ss.ID}, nil); err != nil {
		t.Fatal(err)
	}
	if !alive(ss.Panes[0].PID) {
		t.Fatal("closed pane should still run")
	}
	srv.Shutdown()
	waitDead(t, ss.Panes[0].PID)
}

func TestKillPaneStaysImmediate(t *testing.T) {
	socket, _ := startDaemonCfg(t, time.Hour, 0)
	c := dial(t, socket)
	defer c.Close()
	ss := newSess(t, c, "kill")
	if err := c.Call(&proto.Request{Type: "kill_pane", PaneID: ss.Panes[0].ID}, nil); err != nil {
		t.Fatal(err)
	}
	waitDead(t, ss.Panes[0].PID)
	if _, err := c.Request(&proto.Request{Type: "undo_close"}); err == nil {
		t.Fatal("killed panes are not undoable")
	}
}
