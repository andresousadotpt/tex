// Package screen turns libghostty render state into the `screen` events of
// PROTOCOL.md: rows of style runs with resolved RGB colours.
package screen

import (
	"fmt"
	"strconv"
	"strings"

	"tex/internal/proto"
)

// RGB is a resolved colour.
type RGB struct{ R, G, B uint8 }

// Hex formats c as "#RRGGBB".
func (c RGB) Hex() string { return fmt.Sprintf("#%02X%02X%02X", c.R, c.G, c.B) }

// ParseHex parses "#RRGGBB".
func ParseHex(s string) (RGB, error) {
	s = strings.TrimPrefix(s, "#")
	if len(s) != 6 {
		return RGB{}, fmt.Errorf("bad colour %q", s)
	}
	v, err := strconv.ParseUint(s, 16, 32)
	if err != nil {
		return RGB{}, fmt.Errorf("bad colour %q", s)
	}
	return RGB{uint8(v >> 16), uint8(v >> 8), uint8(v)}, nil
}

// Style is a cell's visual style. The zero value is the default style
// (protocol style id 0). Style is comparable so it can key a map.
type Style struct {
	Fg, Bg    string // "#RRGGBB" or "" for the default colour
	Bold, Dim bool
	Italic    bool
	Underline int // 0 none, 1 single, 2 double, 3 curly
	Strike    bool
	Inverse   bool
	Blink     bool
}

// Attrs converts s to its wire representation.
func (s Style) Attrs() proto.StyleAttrs {
	return proto.StyleAttrs{
		Fg: s.Fg, Bg: s.Bg, B: s.Bold, D: s.Dim, I: s.Italic,
		U: s.Underline, X: s.Strike, Inv: s.Inverse, Blink: s.Blink,
	}
}

// Cell is one grid cell as read from the terminal. Wide-character spacer
// tails are never stored; a Cell with Width 2 covers two columns.
type Cell struct {
	Text  string // grapheme cluster; "" means blank
	Width int    // 1 or 2
	Style Style
	Link  string // OSC 8 hyperlink URI; "" means none
}

// Row is one viewport row: its index and its cells, left to right.
type Row struct {
	Y     int
	Cells []Cell
}

// StyledRun is a run before style ids are assigned.
type StyledRun struct {
	Text  string
	Count int // grapheme count
	Width int
	Style Style
	Link  string // OSC 8 hyperlink URI shared by every cell of the run
}

// BuildRuns groups cells into runs where every grapheme shares a style and a
// cell width (and hyperlink). Trailing blank default-style cells are trimmed (the protocol
// says missing cells at the end of a row are blank with style 0).
func BuildRuns(cells []Cell) []StyledRun {
	end := len(cells)
	for end > 0 {
		c := cells[end-1]
		if (c.Text == "" || c.Text == " ") && c.Style == (Style{}) && c.Link == "" {
			end--
			continue
		}
		break
	}
	var runs []StyledRun
	var sb strings.Builder
	for i := 0; i < end; i++ {
		c := cells[i]
		w := c.Width
		if w != 2 {
			w = 1
		}
		text := c.Text
		if text == "" {
			text = " "
		}
		if n := len(runs); n > 0 && runs[n-1].Style == c.Style && runs[n-1].Width == w && runs[n-1].Link == c.Link {
			sb.WriteString(text)
			runs[n-1].Count++
			continue
		}
		if n := len(runs); n > 0 {
			runs[n-1].Text = sb.String()
			sb.Reset()
		}
		sb.WriteString(text)
		runs = append(runs, StyledRun{Count: 1, Width: w, Style: c.Style, Link: c.Link})
	}
	if n := len(runs); n > 0 {
		runs[n-1].Text = sb.String()
	}
	return runs
}

// Frame is a screen update for one pane, independent of any connection.
type Frame struct {
	PaneID     string
	Full       bool
	Cols, Rows int
	Colors     proto.Colors
	Cursor     proto.Cursor
	Scrollback proto.Scrollback
	Lines      []FrameLine
	Find       *proto.Find
}

// FrameLine is one row of a Frame with its runs already built.
type FrameLine struct {
	Y     int
	Runs  []StyledRun
	Dirty bool // changed since the previous read (informational)
}

// StyleTable assigns stable style ids for one connection. Id 0 is always the
// default style. Not safe for concurrent use.
type StyleTable struct {
	ids  map[Style]int
	next int
}

// NewStyleTable returns a table containing only the default style.
func NewStyleTable() *StyleTable {
	return &StyleTable{ids: map[Style]int{{}: 0}, next: 1}
}

// ID returns s's id, allocating one if needed.
func (t *StyleTable) ID(s Style) int {
	if id, ok := t.ids[s]; ok {
		return id
	}
	id := t.next
	t.next++
	t.ids[s] = id
	return id
}

// Encode turns f into a wire `screen` event using t's ids. The styles map
// holds exactly the ids used in this message.
func (t *StyleTable) Encode(f *Frame) *proto.Screen {
	out := &proto.Screen{
		Type:       "screen",
		PaneID:     f.PaneID,
		Full:       f.Full,
		Cols:       f.Cols,
		Rows:       f.Rows,
		Colors:     f.Colors,
		Cursor:     f.Cursor,
		Scrollback: f.Scrollback,
		Find:       f.Find,
		Styles:     map[string]proto.StyleAttrs{},
		Lines:      make([]proto.Line, 0, len(f.Lines)),
	}
	for _, l := range f.Lines {
		pl := proto.Line{Y: l.Y, Runs: make([]proto.Run, 0, len(l.Runs))}
		for _, r := range l.Runs {
			id := t.ID(r.Style)
			key := strconv.Itoa(id)
			if _, ok := out.Styles[key]; !ok {
				out.Styles[key] = r.Style.Attrs()
			}
			pl.Runs = append(pl.Runs, proto.Run{T: r.Text, S: id, W: r.Width, L: r.Link})
		}
		out.Lines = append(out.Lines, pl)
	}
	return out
}
