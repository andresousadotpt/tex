package pane

import (
	"testing"

	"tex/internal/screen"
)

func startWheelPane(t *testing.T) *Pane {
	t.Helper()
	p, err := Start(Config{
		ID: "p_wheel", SessionID: "s_wheel",
		Command: []string{"/bin/sh", "-c", "sleep 30"},
		Cwd:     t.TempDir(),
		Env:     []string{"PATH=/usr/bin:/bin", "TERM=xterm-256color"},
		Cols:    40, Rows: 10,
		Theme: screen.DefaultTheme(),
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(p.Kill)
	return p
}

// wheelAfter feeds vt to the pane's terminal, as if the program wrote it, and
// returns what a wheel of lines at cell 3,2 would send to the program.
func wheelAfter(t *testing.T, p *Pane, vt string, lines int) string {
	t.Helper()
	p.mu.Lock()
	defer p.mu.Unlock()
	p.term.VTWrite([]byte(vt))
	return string(p.wheelBytesLocked(lines, 3, 2, 0))
}

func TestWheelPrimaryScreenScrollsViewport(t *testing.T) {
	p := startWheelPane(t)
	if got := wheelAfter(t, p, "hello\r\n", -3); got != "" {
		t.Fatalf("primary screen sent %q, want the viewport to scroll", got)
	}
}

func TestWheelAlternateScreenSendsArrows(t *testing.T) {
	p := startWheelPane(t)
	if got := wheelAfter(t, p, "\x1b[?1049h", -2); got != "\x1b[A\x1b[A" {
		t.Fatalf("up: got %q", got)
	}
	if got := wheelAfter(t, p, "", 3); got != "\x1b[B\x1b[B\x1b[B" {
		t.Fatalf("down: got %q", got)
	}
	// Cursor keys mode (DECCKM), as less and vim set it.
	if got := wheelAfter(t, p, "\x1b[?1h", -1); got != "\x1bOA" {
		t.Fatalf("app cursor: got %q", got)
	}
	// Alternate scroll mode off: the viewport scrolls instead.
	if got := wheelAfter(t, p, "\x1b[?1007l", -1); got != "" {
		t.Fatalf("1007 off: got %q", got)
	}
}

func TestWheelMouseTrackingSendsReports(t *testing.T) {
	p := startWheelPane(t)
	// Normal tracking + SGR, as nvim and agent TUIs ask for. Works on either screen.
	if got := wheelAfter(t, p, "\x1b[?1000h\x1b[?1006h", -2); got != "\x1b[<64;4;3M\x1b[<64;4;3M" {
		t.Fatalf("up: got %q", got)
	}
	if got := wheelAfter(t, p, "", 1); got != "\x1b[<65;4;3M" {
		t.Fatalf("down: got %q", got)
	}
	if got := wheelAfter(t, p, "\x1b[?1000l\x1b[?1006l", 1); got != "" {
		t.Fatalf("tracking off: got %q", got)
	}
}
