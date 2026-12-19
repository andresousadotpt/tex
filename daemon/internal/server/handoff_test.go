package server

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/unix"

	"tex/internal/proto"
)

func TestRestartRefusesWhatCantTakeOver(t *testing.T) {
	socket, _, _ := startDaemon(t)
	c := dial(t, socket)
	notExec := filepath.Join(t.TempDir(), "tex")
	if err := os.WriteFile(notExec, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	for bin, want := range map[string]string{
		"relative/tex":       "not an absolute path",
		"/nonexistent/tex":   "no such file",
		notExec:              "not an executable file",
		"/bin/echo":          "not a tex binary",
		filepath.Dir(socket): "not an executable file",
	} {
		err := c.Call(&proto.Request{Type: "restart", Binary: bin}, nil)
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("restart %s: %v, want %q", bin, err, want)
		}
	}
	// Still serving on the same connection.
	if err := c.Call(&proto.Request{Type: "list"}, nil); err != nil {
		t.Fatal(err)
	}
}

// A handoff whose exec fails puts everything back: panes run and read their
// ptys again, the socket accepts again, closed items stay reopenable, and
// the descriptors are close-on-exec again.
func TestFailedHandOverPutsEverythingBack(t *testing.T) {
	socket, srv, _ := startDaemon(t)
	c := dial(t, socket)
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Cwd: t.TempDir(), Command: []string{"/bin/sh"}, Cols: 80, Rows: 24}, &created); err != nil {
		t.Fatal(err)
	}
	keep := created.Session.Panes[0].ID
	var closing proto.PaneCreated
	if err := c.Call(&proto.Request{Type: "new_pane", SessionID: created.Session.ID, Command: []string{"/bin/sh"}}, &closing); err != nil {
		t.Fatal(err)
	}
	if err := c.Call(&proto.Request{Type: "close_pane", PaneID: closing.Pane.ID}, nil); err != nil {
		t.Fatal(err)
	}

	srv.mu.Lock()
	ln := srv.ln.(*Listener)
	srv.restarting = true
	srv.mu.Unlock()
	err := srv.handOver(filepath.Join(t.TempDir(), "gone"), ln)
	srv.mu.Lock()
	srv.restarting = false
	srv.mu.Unlock()
	if err == nil || !strings.Contains(err.Error(), "exec") {
		t.Fatalf("handOver = %v, want an exec error", err)
	}

	// Clients were let go before the exec; new ones are accepted again.
	select {
	case <-c.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("client connection wasn't closed")
	}
	c2 := dial(t, socket)
	lnFd, lockFd, err := ln.descriptors()
	if err != nil {
		t.Fatal(err)
	}
	for _, fd := range []int{lnFd, lockFd} {
		if fl, _ := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0); fl&unix.FD_CLOEXEC == 0 {
			t.Errorf("descriptor %d left open across exec", fd)
		}
	}

	if err := c2.Call(&proto.Request{Type: "attach", PaneID: keep, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	if err := c2.Send(&proto.Request{Type: "input", PaneID: keep, Data: []byte("echo still-$((40+2))\n")}); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c2, "screen", 5*time.Second, func(p []byte) bool { return hasLine(decodeScreen(t, p), "still-42") })

	var reopened proto.PaneCreated
	if err := c2.Call(&proto.Request{Type: "undo_close"}, &reopened); err != nil {
		t.Fatal(err)
	}
	if reopened.Pane.ID != closing.Pane.ID || reopened.Pane.Status != "running" {
		t.Fatalf("reopened %+v", reopened.Pane)
	}
	srv.mu.Lock()
	restarting := srv.restarting
	srv.mu.Unlock()
	if restarting {
		t.Fatal("still marked as restarting")
	}
}

func TestShutdownSavesScreens(t *testing.T) {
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
	statePath := filepath.Join(dir, "state.json")
	srv := New(Config{SocketPath: socket, Env: os.Environ(), StatePath: statePath})
	go func() { _ = srv.Serve(ln); ln.Close() }()
	c := dial(t, socket)
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Cwd: dir, Command: []string{"/bin/sh", "-c", "echo synthetic-output-7; sleep 30"}}, &created); err != nil {
		t.Fatal(err)
	}
	pid := created.Session.Panes[0].ID
	if err := c.Call(&proto.Request{Type: "attach", PaneID: pid, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c, "screen", 5*time.Second, func(p []byte) bool { return hasLine(decodeScreen(t, p), "synthetic-output-7") })

	srv.Shutdown()
	b, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(statePath); fi.Mode().Perm() != 0o600 {
		t.Fatalf("state.json mode %v", fi.Mode())
	}
	// The screen is base64 in the file; restoring it shows the text again.
	ln2, err := Listen(socket)
	if err != nil {
		t.Fatal(err)
	}
	srv2 := New(Config{SocketPath: socket, Env: os.Environ(), StatePath: statePath})
	if err := srv2.Restore(); err != nil {
		t.Fatal(err)
	}
	go func() { _ = srv2.Serve(ln2); ln2.Close() }()
	t.Cleanup(srv2.Shutdown)
	if !strings.Contains(string(b), `"screen"`) {
		t.Fatal("state.json has no screen")
	}
	c2 := dial(t, socket)
	if err := c2.Call(&proto.Request{Type: "attach", PaneID: pid, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	// Frames after the first carry changed lines only: keep the whole screen.
	rows := map[int]string{}
	waitEvent(t, c2, "screen", 5*time.Second, func(p []byte) bool {
		for y, l := range screenText(decodeScreen(t, p)) {
			rows[y] = l
		}
		n := 0
		for _, l := range rows {
			if strings.TrimSpace(l) == "synthetic-output-7" {
				n++
			}
		}
		return n == 2 // the saved line, then the restarted program's
	})
}
