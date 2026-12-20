package screen

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"

	ghostty "go.mitchellh.com/libghostty"
)

func cells(s string, st Style) []Cell {
	var out []Cell
	for _, r := range s {
		out = append(out, Cell{Text: string(r), Width: 1, Style: st})
	}
	return out
}

func TestBuildRunsGroupsByStyle(t *testing.T) {
	green := Style{Fg: "#6FCF97", Bold: true}
	row := append(cells("ab", green), cells("cd  ", Style{})...)
	got := BuildRuns(row)
	want := []StyledRun{
		{Text: "ab", Count: 2, Width: 1, Style: green},
		{Text: "cd", Count: 2, Width: 1, Style: Style{}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v\nwant %+v", got, want)
	}
}

func TestBuildRunsWideChars(t *testing.T) {
	row := []Cell{
		{Text: "a", Width: 1},
		{Text: "世", Width: 2},
		{Text: "界", Width: 2},
		{Text: "b", Width: 1},
		{Text: "", Width: 1, Style: Style{Bg: "#E5534B"}}, // styled blank stays
	}
	got := BuildRuns(row)
	want := []StyledRun{
		{Text: "a", Count: 1, Width: 1},
		{Text: "世界", Count: 2, Width: 2},
		{Text: "b", Count: 1, Width: 1},
		{Text: " ", Count: 1, Width: 1, Style: Style{Bg: "#E5534B"}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v\nwant %+v", got, want)
	}
}

func TestBuildRunsBlankRow(t *testing.T) {
	if got := BuildRuns(cells("    ", Style{})); len(got) != 0 {
		t.Fatalf("blank row should have no runs, got %+v", got)
	}
}

func TestStyleTableStableIDs(t *testing.T) {
	tab := NewStyleTable()
	red := Style{Fg: "#E5534B"}
	f := &Frame{PaneID: "p_1", Lines: []FrameLine{{Y: 0, Runs: []StyledRun{
		{Text: "x", Count: 1, Width: 1, Style: red},
		{Text: "y", Count: 1, Width: 1},
	}}}}
	a := tab.Encode(f)
	b := tab.Encode(f)
	if a.Lines[0].Runs[0].S != b.Lines[0].Runs[0].S || a.Lines[0].Runs[1].S != 0 {
		t.Fatalf("ids not stable: %+v %+v", a.Lines, b.Lines)
	}
	if len(a.Styles) != 2 || a.Styles["1"].Fg != "#E5534B" {
		t.Fatalf("styles = %+v", a.Styles)
	}
	js, _ := json.Marshal(a.Styles["0"])
	if string(js) != "{}" {
		t.Fatalf("default style should encode as {}, got %s", js)
	}
}

// End-to-end through libghostty: SGR colours resolve via the theme palette,
// inverse is applied, and wide characters get w=2.
func TestReaderResolvesStyles(t *testing.T) {
	theme := DefaultTheme()
	term, err := ghostty.NewTerminal(ghostty.WithSize(20, 3))
	if err != nil {
		t.Fatal(err)
	}
	defer term.Close()
	if err := theme.Apply(term); err != nil {
		t.Fatal(err)
	}
	r, err := NewReader()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()

	term.VTWrite([]byte("\x1b[1;32mok\x1b[0m \x1b[7minv\x1b[0m\r\n世界!"))
	snap, err := r.Read(term, true, theme)
	if err != nil {
		t.Fatal(err)
	}
	if snap.Cols != 20 || snap.Rows != 3 || len(snap.Lines) != 3 {
		t.Fatalf("snap size %dx%d lines=%d", snap.Cols, snap.Rows, len(snap.Lines))
	}
	l0 := snap.Lines[0].Runs
	if len(l0) != 3 {
		t.Fatalf("line0 runs: %+v", l0)
	}
	if l0[0].Text != "ok" || l0[0].Style.Fg != "#6FCF97" || !l0[0].Style.Bold {
		t.Fatalf("green run: %+v", l0[0])
	}
	if l0[2].Text != "inv" || !l0[2].Style.Inverse || l0[2].Style.Fg != "#0D0E11" || l0[2].Style.Bg != "#C9CCD4" {
		t.Fatalf("inverse run: %+v", l0[2])
	}
	l1 := snap.Lines[1].Runs
	if len(l1) != 2 || l1[0].Text != "世界" || l1[0].Width != 2 || l1[0].Count != 2 || l1[1].Text != "!" {
		t.Fatalf("wide line: %+v", l1)
	}
	if snap.Cursor.X != 5 || snap.Cursor.Y != 1 {
		t.Fatalf("cursor %+v", snap.Cursor)
	}
	if !strings.EqualFold(snap.Bg.Hex(), "#0D0E11") {
		t.Fatalf("bg %s", snap.Bg.Hex())
	}

	// Only the touched row is dirty afterwards.
	term.VTWrite([]byte("?"))
	snap, err = r.Read(term, false, theme)
	if err != nil {
		t.Fatal(err)
	}
	if snap.AllRows || len(snap.Lines) != 1 || snap.Lines[0].Y != 1 {
		t.Fatalf("partial update lines: %+v (all=%v)", snap.Lines, snap.AllRows)
	}
}

func TestBuildRunsSplitsOnHyperlink(t *testing.T) {
	row := cells("see docs!", Style{})
	for i := 4; i < 8; i++ {
		row[i].Link = "https://example.com/a"
	}
	got := BuildRuns(row)
	want := []StyledRun{
		{Text: "see ", Count: 4, Width: 1},
		{Text: "docs", Count: 4, Width: 1, Link: "https://example.com/a"},
		{Text: "!", Count: 1, Width: 1},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v\nwant %+v", got, want)
	}
}

func TestReaderReadsHyperlinks(t *testing.T) {
	term, err := ghostty.NewTerminal(ghostty.WithSize(20, 2))
	if err != nil {
		t.Fatal(err)
	}
	defer term.Close()
	rd, err := NewReader()
	if err != nil {
		t.Fatal(err)
	}
	defer rd.Close()
	term.VTWrite([]byte("世 \x1b]8;id=1;file:///tmp/x\x1b\\x\x1b]8;;\x1b\\ y"))
	snap, err := rd.Read(term, true, DefaultTheme())
	if err != nil {
		t.Fatal(err)
	}
	var link StyledRun
	for _, r := range snap.Lines[0].Runs {
		if r.Link != "" {
			link = r
		}
	}
	if link.Text != "x" || link.Link != "file:///tmp/x" {
		t.Fatalf("runs %+v", snap.Lines[0].Runs)
	}
}
