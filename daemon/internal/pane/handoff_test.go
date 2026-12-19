package pane

import (
	"strings"
	"testing"
	"time"

	ghostty "go.mitchellh.com/libghostty"
	"golang.org/x/sys/unix"

	"tex/internal/screen"
)

func startTestPane(t *testing.T, script string) *Pane {
	t.Helper()
	p, err := Start(Config{
		ID: "p_test", SessionID: "s_test",
		Command: []string{"/bin/sh", "-c", script},
		Cwd:     t.TempDir(),
		Env:     []string{"PATH=/usr/bin:/bin", "TERM=xterm-256color"},
		Cols:    40, Rows: 6,
		Theme: screen.DefaultTheme(),
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(p.Kill)
	return p
}

// plainText returns the active screen with scrollback as plain text.
func plainText(t *testing.T, p *Pane) string {
	t.Helper()
	p.mu.Lock()
	defer p.mu.Unlock()
	f, err := ghostty.NewFormatter(p.term, ghostty.WithFormatterFormat(ghostty.FormatterFormatPlain))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	b, err := f.Format()
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestFreezeParksReaderAndThawResumes(t *testing.T) {
	p := startTestPane(t, `printf 'ready\n'; while read l; do printf 'got:%s\n' "$l"; done`)
	waitFor(t, "ready", func() bool { return strings.Contains(plainText(t, p), "ready") })

	st, err := p.Freeze()
	if err != nil {
		t.Fatal(err)
	}
	if st.PID != p.PID() || st.Fd != p.fd || st.Exited {
		t.Fatalf("state = %+v", st)
	}
	if !strings.Contains(string(st.Screen), "ready") {
		t.Fatalf("screen dump lacks output")
	}
	// The descriptor must survive exec while frozen.
	if fl, _ := unix.FcntlInt(uintptr(st.Fd), unix.F_GETFD, 0); fl&unix.FD_CLOEXEC != 0 {
		t.Fatal("pty descriptor still close-on-exec")
	}
	// While frozen the program's output stays in the pty, unread.
	p.Input([]byte("one\n"))
	time.Sleep(200 * time.Millisecond)
	if strings.Contains(plainText(t, p), "got:one") {
		t.Fatal("frozen pane kept reading")
	}
	p.Thaw()
	if fl, _ := unix.FcntlInt(uintptr(st.Fd), unix.F_GETFD, 0); fl&unix.FD_CLOEXEC == 0 {
		t.Fatal("thaw didn't restore close-on-exec")
	}
	waitFor(t, "output after thaw", func() bool { return strings.Contains(plainText(t, p), "got:one") })
}

// adoptCopy simulates the next daemon program in this process: it adopts a
// duplicate of the frozen pane's descriptor, so the old pane can be closed.
func adoptCopy(t *testing.T, old *Pane, st HandoffState) *Pane {
	t.Helper()
	dup, err := unix.Dup(st.Fd)
	if err != nil {
		t.Fatal(err)
	}
	st.Fd = dup
	// The old pane's waitLoop owns the process in this test; the adopted
	// pane only waits for its own close.
	prev := adoptWait
	adoptWait = func(int) func() int { return func() int { select {} } }
	defer func() { adoptWait = prev }()
	np, err := Adopt(Config{
		ID: old.ID, SessionID: old.SessionID(), Command: old.Command,
		Theme: screen.DefaultTheme(), CreatedAt: old.CreatedAt,
	}, st)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(np.Close)
	old.Close() // closes the old descriptor only; the reader is parked
	return np
}

func TestAdoptKeepsScreenAndIO(t *testing.T) {
	script := `i=0; while [ $i -lt 30 ]; do printf 'line %d\n' $i; i=$((i+1)); done; ` +
		`printf '\033]0;my title\007'; while read l; do printf 'got:%s\n' "$l"; done`
	p := startTestPane(t, script)
	waitFor(t, "lines", func() bool { return strings.Contains(plainText(t, p), "line 29") })
	waitFor(t, "title", func() bool { return p.Info().Title == "my title" })
	p.Resize(50, 8)

	st, err := p.Freeze()
	if err != nil {
		t.Fatal(err)
	}
	np := adoptCopy(t, p, st)

	text := plainText(t, np)
	for _, want := range []string{"line 0", "line 15", "line 29"} {
		if !strings.Contains(text, want) {
			t.Fatalf("adopted pane lacks %q (scrollback lost)", want)
		}
	}
	info := np.Info()
	if info.Title != "my title" || info.Cols != 50 || info.Rows != 8 || info.PID != p.PID() {
		t.Fatalf("info = %+v", info)
	}
	np.Input([]byte("after\n"))
	waitFor(t, "output through adopted pty", func() bool { return strings.Contains(plainText(t, np), "got:after") })
}

func TestAdoptRestoresAlternateScreen(t *testing.T) {
	// A long command line wraps; then a full-screen program draws a status
	// line at the bottom, which moves the (shared) cursor away.
	script := `printf 'shell history %060d\r\n' 0; printf '\033[?1049h\033[Hfull screen app\033[6;1H:'; sleep 30`
	p := startTestPane(t, script)
	waitFor(t, "alt screen", func() bool { return strings.Contains(plainText(t, p), "full screen app") })

	cursor := func(p *Pane) (int, int) {
		p.mu.Lock()
		defer p.mu.Unlock()
		x, _ := p.term.CursorX()
		y, _ := p.term.CursorY()
		return int(x), int(y)
	}
	x0, y0 := cursor(p)
	st, err := p.Freeze()
	if err != nil {
		t.Fatal(err)
	}
	// Reading the primary screen must leave the live terminal as it was, in
	// case the handoff fails and the pane carries on.
	if x, y := cursor(p); x != x0 || y != y0 || !strings.Contains(plainText(t, p), "full screen app") {
		t.Fatalf("live terminal changed: cursor %d,%d (was %d,%d)", x, y, x0, y0)
	}
	if len(st.Alt) == 0 || !strings.Contains(string(st.Screen), "shell history") {
		t.Fatalf("dump: alt %d bytes, primary has history: %v", len(st.Alt), strings.Contains(string(st.Screen), "shell history"))
	}
	np := adoptCopy(t, p, st)
	np.mu.Lock()
	scr, _ := np.term.ActiveScreen()
	np.mu.Unlock()
	if scr != ghostty.ScreenAlternate {
		t.Fatal("adopted pane isn't on the alternate screen")
	}
	if !strings.Contains(plainText(t, np), "full screen app") {
		t.Fatal("alternate screen contents lost")
	}
	if x, y := cursor(np); x != x0 || y != y0 {
		t.Fatalf("adopted cursor %d,%d, want %d,%d", x, y, x0, y0)
	}
	// Leaving the full-screen program shows the shell's screen again, with
	// the cursor where the shell left it (the line after the history).
	np.replay([]byte("\x1b[?1049l$ "))
	lines := strings.Split(plainText(t, np), "\n")
	if !strings.Contains(lines[0], "shell history") || len(lines) < 3 || lines[2] != "$" {
		t.Fatalf("primary screen after exit:\n%s", strings.Join(lines, "\n"))
	}
}

func TestSavedScreenReplaysAboveNewProgram(t *testing.T) {
	p := startTestPane(t, `printf '\033[31mred text\033[0m\nplain\n'; sleep 30`)
	waitFor(t, "output", func() bool { return strings.Contains(plainText(t, p), "plain") })
	saved := p.SavedScreen()
	if strings.Contains(string(saved), "\x1b[?") {
		t.Fatalf("saved screen carries modes: %q", saved)
	}
	np, err := Start(Config{
		ID: "p_new", SessionID: "s_test",
		Command: []string{"/bin/sh", "-c", "printf 'new prompt'; sleep 30"},
		Cwd:     t.TempDir(), Env: []string{"PATH=/usr/bin:/bin"},
		Cols: 40, Rows: 6, Theme: screen.DefaultTheme(),
		Replay: saved,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer np.Kill()
	waitFor(t, "new output", func() bool { return strings.Contains(plainText(t, np), "new prompt") })
	text := plainText(t, np)
	if i, j := strings.Index(text, "red text"), strings.Index(text, "new prompt"); i < 0 || j < i {
		t.Fatalf("restored text missing or after the new output:\n%s", text)
	}
}

func TestFreezeExitedPane(t *testing.T) {
	p := startTestPane(t, `printf 'bye\n'; exit 3`)
	waitFor(t, "exit", func() bool { return !p.Running() })
	st, err := p.Freeze()
	if err != nil {
		t.Fatal(err)
	}
	if !st.Exited || st.ExitCode != 3 {
		t.Fatalf("state = exited %v code %d", st.Exited, st.ExitCode)
	}
	np := adoptCopy(t, p, st)
	if np.Running() || *np.Info().ExitCode != 3 {
		t.Fatalf("adopted exited pane = %+v", np.Info())
	}
}
