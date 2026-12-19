package pane

import (
	"testing"
	"time"

	"tex/internal/screen"
)

func startFindPane(t *testing.T) *Pane {
	t.Helper()
	p, err := Start(Config{
		ID: "p_find", SessionID: "s_find",
		Command: []string{"/bin/sh", "-c", "printf 'alpha one\\nbeta\\nsay ALPHA two\\n'; sleep 30"},
		Cwd:     t.TempDir(),
		Env:     []string{"PATH=/usr/bin:/bin", "TERM=xterm-256color"},
		Cols:    40, Rows: 10,
		Theme: screen.DefaultTheme(),
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(p.Kill)
	deadline := time.Now().Add(5 * time.Second)
	for {
		if n, _ := p.FindAll("alpha", 5); n == 2 {
			return p
		}
		if time.Now().After(deadline) {
			t.Fatal("output never arrived")
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestFindAllLines(t *testing.T) {
	p := startFindPane(t)
	n, lines := p.FindAll("alpha", 5)
	if n != 2 || len(lines) != 2 {
		t.Fatalf("got %d matches, %d lines", n, len(lines))
	}
	// Newest first, case-insensitive, with the match position in the line.
	if lines[0].Index != 1 || lines[0].Text != "say ALPHA two" || lines[0].X != 4 || lines[0].W != 5 {
		t.Fatalf("newest line = %+v", lines[0])
	}
	if lines[1].Index != 2 || lines[1].Text != "alpha one" || lines[1].X != 0 {
		t.Fatalf("oldest line = %+v", lines[1])
	}
	if n, _ := p.FindAll("zzz", 5); n != 0 {
		t.Fatalf("zzz: %d matches", n)
	}
	if n, lines := p.FindAll("alpha", 1); n != 2 || len(lines) != 1 {
		t.Fatalf("maxLines ignored: %d, %d", n, len(lines))
	}
}

func TestFindStateAndSteps(t *testing.T) {
	p := startFindPane(t)
	state := func() (int, int, int) {
		p.mu.Lock()
		defer p.mu.Unlock()
		f := p.findStateLocked()
		if f == nil {
			return -1, -1, -1
		}
		sel := 0
		for _, m := range f.Matches {
			if m.Sel {
				sel++
			}
		}
		return f.Total, f.Selected, sel
	}

	p.Find("alpha", "", 0)
	if total, selected, sel := state(); total != 2 || selected != 1 || sel != 1 {
		t.Fatalf("new query: total=%d selected=%d sel segments=%d", total, selected, sel)
	}
	p.Find("alpha", "next", 0)
	if _, selected, _ := state(); selected != 2 {
		t.Fatalf("next: selected=%d", selected)
	}
	p.Find("alpha", "next", 0) // wraps to the newest
	if _, selected, _ := state(); selected != 1 {
		t.Fatalf("wrap: selected=%d", selected)
	}
	p.Find("alpha", "previous", 0)
	if _, selected, _ := state(); selected != 2 {
		t.Fatalf("previous: selected=%d", selected)
	}
	p.Find("alpha", "", 1)
	if _, selected, _ := state(); selected != 1 {
		t.Fatalf("index 1: selected=%d", selected)
	}
	p.Find("", "", 0)
	if total, _, _ := state(); total != -1 {
		t.Fatal("find still active after an empty query")
	}
}
