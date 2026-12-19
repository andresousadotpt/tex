package server

import (
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"tex/internal/client"
	"tex/internal/proto"
)

// startDaemon runs a server in-process on a short temp socket path.
func startDaemon(t *testing.T) (socket string, srv *Server, served chan error) {
	t.Helper()
	dir, err := os.MkdirTemp("", "tx")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	socket = filepath.Join(dir, "t.sock")
	if len(socket) > 100 {
		t.Fatalf("socket path too long: %s", socket)
	}
	ln, err := Listen(socket)
	if err != nil {
		t.Fatal(err)
	}
	fi, err := os.Stat(socket)
	if err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("socket mode: %v %v", fi.Mode(), err)
	}
	if _, err := Listen(socket); !errors.Is(err, ErrAlreadyRunning) {
		t.Fatalf("second Listen should hit the lock, got %v", err)
	}
	srv = New(Config{SocketPath: socket, Env: os.Environ()})
	served = make(chan error, 1)
	go func() {
		served <- srv.Serve(ln)
		ln.Close()
	}()
	t.Cleanup(srv.Shutdown)
	return socket, srv, served
}

func dial(t *testing.T, socket string) *client.Client {
	t.Helper()
	c, err := client.Dial(socket, "cli")
	if err != nil {
		t.Fatal(err)
	}
	if c.Hello.Version != 1 || c.Hello.PID != os.Getpid() || !strings.HasPrefix(c.Hello.Engine, "libghostty-vt") {
		t.Fatalf("hello_ok: %+v", c.Hello)
	}
	return c
}

// waitEvent returns the first event of type typ satisfying pred.
func waitEvent(t *testing.T, c *client.Client, typ string, timeout time.Duration, pred func([]byte) bool) []byte {
	t.Helper()
	deadline := time.After(timeout)
	for {
		select {
		case p, ok := <-c.Events():
			if !ok {
				t.Fatalf("connection closed while waiting for %s", typ)
			}
			env, _ := proto.PeekType(p)
			if env.Type == typ && (pred == nil || pred(p)) {
				return p
			}
		case <-deadline:
			t.Fatalf("timed out waiting for %s event", typ)
		}
	}
}

func screenText(s *proto.Screen) map[int]string {
	out := map[int]string{}
	for _, l := range s.Lines {
		var b strings.Builder
		for _, r := range l.Runs {
			b.WriteString(r.T)
		}
		out[l.Y] = b.String()
	}
	return out
}

func hasLine(s *proto.Screen, want string) bool {
	for _, line := range screenText(s) {
		if strings.TrimSpace(line) == want {
			return true
		}
	}
	return false
}

func decodeScreen(t *testing.T, p []byte) *proto.Screen {
	t.Helper()
	var s proto.Screen
	if err := proto.Decode(p, &s); err != nil {
		t.Fatal(err)
	}
	return &s
}

func TestDaemonSessionSurvivesClientDisconnect(t *testing.T) {
	socket, srv, served := startDaemon(t)
	cwd := t.TempDir()

	c1 := dial(t, socket)
	var created proto.SessionCreated
	if err := c1.Call(&proto.Request{Type: "new_session", Cwd: cwd, Command: []string{"/bin/sh"}, Cols: 80, Rows: 24}, &created); err != nil {
		t.Fatal(err)
	}
	sess := created.Session
	if a, n, ok := strings.Cut(sess.Name, "-"); !ok || a == "" || n == "" || len(sess.Panes) != 1 || !strings.HasPrefix(sess.ID, "s_") {
		t.Fatalf("session: %+v", sess)
	}
	pane := sess.Panes[0]
	if !strings.HasPrefix(pane.ID, "p_") || pane.Status != "running" || pane.Cols != 80 || pane.Rows != 24 || pane.PID <= 0 {
		t.Fatalf("pane: %+v", pane)
	}

	// Same name again is deduplicated.
	var second proto.SessionCreated
	if err := c1.Call(&proto.Request{Type: "new_session", Name: sess.Name, Cwd: cwd, Command: []string{"/bin/sh"}}, &second); err != nil {
		t.Fatal(err)
	}
	if second.Session.Name != sess.Name+"-2" {
		t.Fatalf("dedupe: %q", second.Session.Name)
	}

	if err := c1.Call(&proto.Request{Type: "attach", PaneID: pane.ID, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	first := decodeScreen(t, waitEvent(t, c1, "screen", 5*time.Second, nil))
	if !first.Full || first.Cols != 80 || first.Rows != 24 || first.Colors.Bg != "#0D0E11" || first.Colors.Fg != "#C9CCD4" {
		t.Fatalf("first screen: full=%v %dx%d colors=%+v", first.Full, first.Cols, first.Rows, first.Colors)
	}

	if err := c1.Send(&proto.Request{Type: "input", PaneID: pane.ID, Data: []byte("echo hello-tex\n")}); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c1, "screen", 5*time.Second, func(p []byte) bool {
		return hasLine(decodeScreen(t, p), "hello-tex")
	})

	// Drop the client entirely.
	c1.Close()
	time.Sleep(100 * time.Millisecond)

	c2 := dial(t, socket)
	defer c2.Close()
	sessions, err := c2.List()
	if err != nil {
		t.Fatal(err)
	}
	var found *proto.Pane
	for _, s := range sessions {
		for _, p := range s.Panes {
			if p.ID == pane.ID {
				p := p
				found = &p
			}
		}
	}
	if found == nil || found.Status != "running" || found.ExitCode != nil {
		t.Fatalf("pane after reconnect: %+v", found)
	}
	if err := syscall.Kill(found.PID, 0); err != nil {
		t.Fatalf("shell died with its client: %v", err)
	}

	if err := c2.Call(&proto.Request{Type: "attach", PaneID: pane.ID, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	snap := decodeScreen(t, waitEvent(t, c2, "screen", 5*time.Second, nil))
	if !snap.Full || !hasLine(snap, "hello-tex") {
		t.Fatalf("re-attach snapshot lacks hello-tex: full=%v lines=%v", snap.Full, screenText(snap))
	}

	// Resize → full snapshot at the new size.
	if err := c2.Call(&proto.Request{Type: "resize", PaneID: pane.ID, Cols: 100, Rows: 30}, nil); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c2, "screen", 5*time.Second, func(p []byte) bool {
		s := decodeScreen(t, p)
		return s.Full && s.Cols == 100 && s.Rows == 30
	})

	// Paste and key both reach the shell.
	if err := c2.Send(&proto.Request{Type: "paste", PaneID: pane.ID, Text: "echo pasted-ok"}); err != nil {
		t.Fatal(err)
	}
	if err := c2.Send(&proto.Request{Type: "key", PaneID: pane.ID, Key: "Enter", Action: "press"}); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c2, "screen", 5*time.Second, func(p []byte) bool {
		return hasLine(decodeScreen(t, p), "pasted-ok")
	})

	// Shutdown stops the daemon and SIGHUPs the shell.
	if err := c2.Call(&proto.Request{Type: "shutdown"}, nil); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-served:
		if err != nil {
			t.Fatalf("Serve: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Serve did not return after shutdown")
	}
	_ = srv
	deadline := time.Now().Add(3 * time.Second)
	for syscall.Kill(found.PID, 0) == nil {
		if time.Now().After(deadline) {
			t.Fatalf("shell pid %d still alive after shutdown", found.PID)
		}
		time.Sleep(20 * time.Millisecond)
	}
	if _, err := client.Dial(socket, "cli"); err == nil {
		t.Fatal("daemon still accepting after shutdown")
	}
}

func TestPaneExitKeepsPaneListed(t *testing.T) {
	socket, _, _ := startDaemon(t)
	c := dial(t, socket)
	defer c.Close()
	if err := c.Call(&proto.Request{Type: "subscribe"}, nil); err != nil {
		t.Fatal(err)
	}
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Name: "exiter", Command: []string{"/bin/sh", "-c", "echo bye; exit 3"}}, &created); err != nil {
		t.Fatal(err)
	}
	id := created.Session.Panes[0].ID
	p := waitEvent(t, c, "pane_exited", 5*time.Second, func(p []byte) bool {
		var e proto.PaneExited
		return proto.Decode(p, &e) == nil && e.PaneID == id
	})
	var ev proto.PaneExited
	_ = proto.Decode(p, &ev)
	if ev.ExitCode != 3 {
		t.Fatalf("exit code %d, want 3", ev.ExitCode)
	}
	// A debounced sessions push reflects the exit.
	waitEvent(t, c, "sessions", 3*time.Second, func(p []byte) bool {
		var s proto.Sessions
		_ = proto.Decode(p, &s)
		for _, ss := range s.Sessions {
			for _, pp := range ss.Panes {
				if pp.ID == id && pp.Status == "exited" && pp.ExitCode != nil && *pp.ExitCode == 3 {
					return true
				}
			}
		}
		return false
	})
	// Still attachable: the final screen is kept.
	if err := c.Call(&proto.Request{Type: "attach", PaneID: id}, nil); err != nil {
		t.Fatal(err)
	}
	s := decodeScreen(t, waitEvent(t, c, "screen", 5*time.Second, nil))
	if !hasLine(s, "bye") {
		t.Fatalf("exited pane screen: %v", screenText(s))
	}
	// kill_pane removes it, and the now-empty session with it.
	if err := c.Call(&proto.Request{Type: "kill_pane", PaneID: id}, nil); err != nil {
		t.Fatal(err)
	}
	sessions, _ := c.List()
	if len(sessions) != 0 {
		t.Fatalf("sessions after kill: %+v", sessions)
	}
	var st proto.Status
	if err := c.Call(&proto.Request{Type: "status"}, &st); err != nil {
		t.Fatal(err)
	}
	if st.Socket != socket || st.Sessions != 0 || st.PID != os.Getpid() {
		t.Fatalf("status %+v", st)
	}
}

func TestUnknownTypeAndHandshake(t *testing.T) {
	socket, _, _ := startDaemon(t)
	c := dial(t, socket)
	defer c.Close()
	_, err := c.Request(&proto.Request{Type: "frobnicate"})
	var re *client.RemoteError
	if !errors.As(err, &re) || !strings.Contains(re.Message, "unknown type") {
		t.Fatalf("want unknown type error, got %v", err)
	}
}

// A client that stops reading must not stall the pane or other clients, and
// gets a full snapshot once it catches up.
func TestSlowClientDoesNotBlockPane(t *testing.T) {
	socket, _, _ := startDaemon(t)
	fast := dial(t, socket)
	defer fast.Close()
	var created proto.SessionCreated
	if err := fast.Call(&proto.Request{Type: "new_session", Command: []string{"/bin/sh"}, Cols: 80, Rows: 24}, &created); err != nil {
		t.Fatal(err)
	}
	id := created.Session.Panes[0].ID

	// Slow client: raw socket, handshake + attach, then never read.
	slow, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer slow.Close()
	for _, r := range []proto.Request{
		{Type: "hello", ID: proto.Int64(1), Version: 1, Client: "cli"},
		{Type: "attach", ID: proto.Int64(2), PaneID: id, Cols: 80, Rows: 24},
	} {
		if err := proto.WriteMsg(slow, r); err != nil {
			t.Fatal(err)
		}
	}

	if err := fast.Call(&proto.Request{Type: "attach", PaneID: id, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	// Lots of output with distinct rows so every frame is big.
	cmd := "i=0; while [ $i -lt 4000 ]; do echo \"row-$i $(printf '%060d' $i)\"; i=$((i+1)); done; echo done-marker\n"
	if err := fast.Send(&proto.Request{Type: "input", PaneID: id, Data: []byte(cmd)}); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, fast, "screen", 30*time.Second, func(p []byte) bool {
		return hasLine(decodeScreen(t, p), "done-marker")
	})

	// Now the slow client catches up: eventually it sees a full frame with
	// the final screen.
	deadline := time.Now().Add(10 * time.Second)
	_ = slow.SetReadDeadline(deadline)
	sawDrop := false
	for {
		payload, err := proto.ReadFrame(slow)
		if err != nil {
			t.Fatalf("slow client never resynced: %v", err)
		}
		env, _ := proto.PeekType(payload)
		if env.Type != "screen" {
			continue
		}
		s := decodeScreen(t, payload)
		if hasLine(s, "done-marker") {
			if !s.Full && !sawDrop {
				// It kept up after all; still fine.
				return
			}
			if s.Full {
				return
			}
		}
		if s.Full {
			sawDrop = true
		}
	}
}

func TestSetThemeRecoloursPanes(t *testing.T) {
	socket, _, _ := startDaemon(t)
	c := dial(t, socket)
	defer c.Close()
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Cwd: t.TempDir(), Command: []string{"/bin/sh"}, Cols: 80, Rows: 24}, &created); err != nil {
		t.Fatal(err)
	}
	paneID := created.Session.Panes[0].ID
	if err := c.Call(&proto.Request{Type: "attach", PaneID: paneID, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c, "screen", 5*time.Second, nil)

	pal := []string{"#222222", "#D96A4D", "#9AAB84", "#CFAE7A", "#8AA0B4", "#B193A8", "#8FAFA8", "#B5B1AB",
		"#5F5C58", "#E8886E", "#B3C39D", "#E0C493", "#A4B9CC", "#C8ADC0", "#A8C7C0", "#EFECE7"}
	if err := c.Call(&proto.Request{Type: "set_theme", Theme: &proto.ThemeColors{Fg: "#D6D2CC", Bg: "#1A1A1A", Cursor: "#E05D3A", Palette: pal[:15]}}, nil); err == nil {
		t.Fatal("15-colour palette should be rejected")
	}
	if err := c.Call(&proto.Request{Type: "set_theme", Theme: &proto.ThemeColors{Fg: "#D6D2CC", Bg: "#1A1A1A", Cursor: "#E05D3A", Palette: pal}}, nil); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c, "screen", 5*time.Second, func(p []byte) bool {
		s := decodeScreen(t, p)
		return s.Full && s.Colors.Bg == "#1A1A1A" && s.Colors.Fg == "#D6D2CC" && s.Colors.Cursor == "#E05D3A"
	})

	// New panes start with the new theme.
	var second proto.PaneCreated
	if err := c.Call(&proto.Request{Type: "new_pane", SessionID: created.Session.ID, Command: []string{"/bin/sh"}, Cols: 80, Rows: 24}, &second); err != nil {
		t.Fatal(err)
	}
	if err := c.Call(&proto.Request{Type: "attach", PaneID: second.Pane.ID, Cols: 80, Rows: 24}, nil); err != nil {
		t.Fatal(err)
	}
	waitEvent(t, c, "screen", 5*time.Second, func(p []byte) bool {
		s := decodeScreen(t, p)
		return s.PaneID == second.Pane.ID && s.Colors.Bg == "#1A1A1A"
	})
}
