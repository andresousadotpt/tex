package screen

import (
	"bytes"
	"encoding/json"
	"flag"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"

	ghostty "go.mitchellh.com/libghostty"

	"tex/internal/proto"
)

// Golden protocol fixtures shared with the Swift app (repo-root
// protocol/fixtures/). Every file is produced by the daemon's real types and
// encoder; screen fixtures come from a real libghostty terminal.
//
// Regenerate:  go test ./internal/screen -run TestProtocolFixtures -update
var update = flag.Bool("update", false, "rewrite protocol/fixtures")

const fixturesDir = "../../../protocol/fixtures"

func TestProtocolFixtures(t *testing.T) {
	fixtures := buildFixtures(t)
	if *update {
		_ = os.RemoveAll(fixturesDir)
	}
	for name, v := range fixtures {
		want, err := json.MarshalIndent(v, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		want = append(want, '\n')
		path := filepath.Join(fixturesDir, name+".json")
		if *update {
			if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, want, 0o644); err != nil {
				t.Fatal(err)
			}
			continue
		}
		got, err := os.ReadFile(path)
		if err != nil {
			t.Fatalf("%s: %v (run with -update to regenerate)", path, err)
		}
		if !bytes.Equal(got, want) {
			t.Errorf("%s is stale: encoder output differs (run with -update)\n--- file\n%s\n--- encoder\n%s", path, got, want)
		}
		// Every fixture must round-trip through the daemon's decoder too.
		var env proto.Envelope
		if err := json.Unmarshal(got, &env); err != nil || env.Type == "" {
			t.Errorf("%s: no type: %v", path, err)
		}
	}
	if !*update {
		// No orphan files.
		var names []string
		_ = filepath.Walk(fixturesDir, func(p string, fi os.FileInfo, err error) error {
			if err == nil && !fi.IsDir() && filepath.Ext(p) == ".json" {
				rel, _ := filepath.Rel(fixturesDir, p)
				names = append(names, rel[:len(rel)-5])
			}
			return nil
		})
		sort.Strings(names)
		for _, n := range names {
			if _, ok := fixtures[n]; !ok {
				t.Errorf("orphan fixture %s.json", n)
			}
		}
	}
}

func buildFixtures(t *testing.T) map[string]any {
	t.Helper()
	id := proto.Int64
	ts := time.Date(2026, 12, 19, 0, 41, 7, 0, time.UTC)
	code := 0
	running := proto.Pane{
		ID: "p_91c2", SessionID: "s_7f3a", Title: "zsh ~/repos/personal/tex",
		Cwd: "/Users/me/repos/personal/tex", Command: []string{"/bin/zsh", "-l"}, PID: 48211,
		Status: proto.StatusRunning, Cols: 120, Rows: 40, CreatedAt: ts, LastActivity: ts.Add(90 * time.Second),
	}
	exited := running
	exited.ID, exited.Title, exited.Command, exited.PID = "p_04ab", "make ~/repos/personal/tex", []string{"make", "test"}, 48300
	exited.Status, exited.ExitCode, exited.BellCount = proto.StatusExited, &code, 2
	exited.CreatedAt = ts.Add(time.Minute)
	exited.Name = "tests"
	resumable := running
	resumable.Resume = &proto.PaneResume{Agent: "claude", ReportedAt: ts.Add(30 * time.Second)}
	session := proto.Session{ID: "s_7f3a", Name: "tex", CreatedAt: ts, Clients: 1, Panes: []proto.Pane{resumable, exited}}
	title, cwd, bells := "vim PROTOCOL.md", "/Users/me/repos/personal/tex/app", 3

	full, partial := screenFixtures(t)
	withFind := *partial
	withFind.Find = &proto.Find{Query: "tex", Total: 3, Selected: 1, Matches: []proto.FindMatch{
		{Y: 0, X: 18, W: 3, Sel: true}, {Y: 2, X: 4, W: 3},
	}}

	return map[string]any{
		// Requests.
		"requests/hello":          proto.Request{Type: "hello", ID: id(1), Version: 1, Client: "app"},
		"requests/list":           proto.Request{Type: "list", ID: id(2)},
		"requests/status":         proto.Request{Type: "status", ID: id(3)},
		"requests/new_session":    proto.Request{Type: "new_session", ID: id(4), Name: "tex", Cwd: "/Users/me/repos/personal/tex", Command: []string{"/bin/zsh", "-l"}, Cols: 120, Rows: 40},
		"requests/new_pane":       proto.Request{Type: "new_pane", ID: id(5), SessionID: "s_7f3a", Cwd: "/Users/me", Cols: 120, Rows: 40},
		"requests/rename_session": proto.Request{Type: "rename_session", ID: id(6), SessionID: "s_7f3a", Name: "work"},
		"requests/rename_pane":    proto.Request{Type: "rename_pane", ID: id(19), PaneID: "p_91c2", Name: "server"},
		"requests/move_panes":     proto.Request{Type: "move_panes", ID: id(23), PaneIDs: []string{"p_04ab", "p_5d10"}, SessionID: "s_7f3a", BeforePaneID: "p_91c2"},
		"requests/kill_pane":      proto.Request{Type: "kill_pane", ID: id(7), PaneID: "p_04ab"},
		"requests/kill_session":   proto.Request{Type: "kill_session", ID: id(8), SessionID: "s_7f3a"},
		"requests/attach":         proto.Request{Type: "attach", ID: id(9), PaneID: "p_91c2", Cols: 120, Rows: 40},
		"requests/detach":         proto.Request{Type: "detach", ID: id(10), PaneID: "p_91c2"},
		"requests/resize":         proto.Request{Type: "resize", ID: id(11), PaneID: "p_91c2", Cols: 100, Rows: 30},
		"requests/input":          proto.Request{Type: "input", PaneID: "p_91c2", Data: []byte("echo hello-tex\r")},
		"requests/key":            proto.Request{Type: "key", PaneID: "p_91c2", Key: "KeyC", Mods: []string{"ctrl"}, Text: "", Action: "press"},
		"requests/paste":          proto.Request{Type: "paste", PaneID: "p_91c2", Text: "line one\nline two"},
		"requests/scroll":         proto.Request{Type: "scroll", PaneID: "p_91c2", Lines: -5},
		"requests/scroll_to":      proto.Request{Type: "scroll", PaneID: "p_91c2", To: "top"},
		"requests/scroll_prompts": proto.Request{Type: "scroll", PaneID: "p_91c2", Prompts: -1},
		"requests/scroll_wheel":   proto.Request{Type: "scroll", PaneID: "p_91c2", Lines: -3, Wheel: true, X: 12, Y: 5, Mods: []string{"alt"}},
		"requests/find":           proto.Request{Type: "find", PaneID: "p_91c2", Query: "tex", Step: "next"},
		"requests/find_index":     proto.Request{Type: "find", PaneID: "p_91c2", Query: "tex", Index: 2},
		"requests/find_all":       proto.Request{Type: "find_all", ID: id(14), Query: "tex"},
		"requests/set_theme": proto.Request{Type: "set_theme", ID: id(18), Theme: &proto.ThemeColors{
			Fg: "#C9CCD4", Bg: "#0D0E11", Cursor: "#FF7A1F",
			Palette: []string{"#1C1E24", "#E5534B", "#6FCF97", "#F2C14A", "#79C0FF", "#D2A8FF", "#56D4DD", "#C9CCD4",
				"#4B5060", "#FF7B72", "#7EE787", "#FFD580", "#A5D6FF", "#E2C5FF", "#8AE9F0", "#F2F3F6"}}},
		"requests/close_pane":       proto.Request{Type: "close_pane", ID: id(15), PaneID: "p_04ab"},
		"requests/close_session":    proto.Request{Type: "close_session", ID: id(16), SessionID: "s_7f3a"},
		"requests/undo_close":       proto.Request{Type: "undo_close", ID: id(17)},
		"requests/subscribe":        proto.Request{Type: "subscribe", ID: id(12)},
		"requests/shutdown":         proto.Request{Type: "shutdown", ID: id(13)},
		"requests/shutdown_discard": proto.Request{Type: "shutdown", ID: id(21), Discard: true},
		"requests/restart":          proto.Request{Type: "restart", ID: id(22), Binary: "/Applications/Tex.app/Contents/Helpers/tex"},
		"requests/agent_report": proto.Request{Type: "agent_report", ID: id(20), PaneID: "p_91c2", Agent: "claude",
			AgentSessionID: "7c1e0b52-93a4-4d1f-a6f0-2f4b8e1d9c33", Cwd: "/Users/me/repos/personal/tex"},

		// Replies.
		"replies/hello_ok":        proto.HelloOK{Type: "hello_ok", Re: id(1), Version: 1, PID: 5945, StartedAt: ts, Engine: "libghostty-vt 0.1.0", DaemonVersion: "0.1.0"},
		"replies/sessions":        proto.Sessions{Type: "sessions", Re: id(2), Sessions: []proto.Session{session}},
		"replies/status":          proto.Status{Type: "status", Re: id(3), PID: 5945, Version: "0.1.0", StartedAt: ts, Socket: "/Users/me/Library/Application Support/tex/tex.sock", Engine: "libghostty-vt 0.1.0", PanesRunning: 1, PanesExited: 1, Sessions: 1},
		"replies/session_created": proto.SessionCreated{Type: "session_created", Re: id(4), Session: proto.Session{ID: "s_7f3a", Name: "tex", CreatedAt: ts, Panes: []proto.Pane{running}}},
		"replies/pane_created":    proto.PaneCreated{Type: "pane_created", Re: id(5), Pane: running},
		"replies/ok":              proto.OK{Type: "ok", Re: id(6)},
		"replies/find_results": proto.FindResults{Type: "find_results", Re: id(14), Query: "tex", Results: []proto.FindPaneMatch{
			{PaneID: "p_91c2", SessionID: "s_7f3a", Total: 3, Lines: []proto.FindLine{
				{Index: 1, Text: "~/repos/personal/tex", X: 17, W: 3},
				{Index: 2, Text: "cd tex && make test", X: 3, W: 3},
			}},
		}},
		"replies/error": proto.Error{Type: "error", Re: id(7), Message: `no pane "p_dead"`},

		// Events.
		"events/screen_full":    full,
		"events/screen_partial": partial,
		"events/screen_find":    &withFind,
		"events/title":          proto.PaneEvent{Type: "title", PaneID: "p_91c2", Title: &title},
		"events/bell":           proto.PaneEvent{Type: "bell", PaneID: "p_91c2", BellCount: &bells},
		"events/pane_exited":    proto.PaneExited{Type: "pane_exited", PaneID: "p_04ab", ExitCode: 0},
		"events/cwd":            proto.PaneEvent{Type: "cwd", PaneID: "p_91c2", Cwd: &cwd},
		"events/sessions":       proto.Sessions{Type: "sessions", Sessions: []proto.Session{session}},
	}
}

// screenFixtures drives a real libghostty terminal through the same Reader,
// Snapshot.Frame and StyleTable the daemon uses.
func screenFixtures(t *testing.T) (*proto.Screen, *proto.Screen) {
	t.Helper()
	theme := DefaultTheme()
	term, err := ghostty.NewTerminal(ghostty.WithSize(24, 4))
	if err != nil {
		t.Fatal(err)
	}
	defer term.Close()
	if err := theme.Apply(term); err != nil {
		t.Fatal(err)
	}
	rd, err := NewReader()
	if err != nil {
		t.Fatal(err)
	}
	defer rd.Close()
	tab := NewStyleTable()
	sb := proto.Scrollback{Offset: 0, Total: 0}

	term.VTWrite([]byte(
		"\x1b[1;32m~/tex\x1b[0m $ ls\r\n" + // bold palette green
			"世界 \x1b[7minv\x1b[0m \x1b[4:3;31mcurly\x1b[0m\r\n" + // wide chars, inverse, curly underline
			"\x1b[38;2;255;122;31morange\x1b[0m\x1b[48;5;4m bg \x1b[0m \x1b[2;3;9mdim\x1b[0m\r\n" + // truecolor, 256 bg, dim+italic+strike
			"$ "))
	snap, err := rd.Read(term, true, theme)
	if err != nil {
		t.Fatal(err)
	}
	full := tab.Encode(snap.Frame("p_91c2", sb, true))

	term.VTWrite([]byte("\x1b[1mmake\x1b[0m 🙂 \x1b]8;;https://example.com/a\x1b\\docs\x1b]8;;\x1b\\")) // OSC 8 hyperlink
	snap, err = rd.Read(term, false, theme)
	if err != nil {
		t.Fatal(err)
	}
	partial := tab.Encode(snap.Frame("p_91c2", sb, false))
	if partial.Full || len(partial.Lines) != 1 || partial.Lines[0].Y != 3 {
		t.Fatalf("partial fixture not partial: %+v", partial)
	}
	return full, partial
}
