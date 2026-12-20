package screen

import (
	"fmt"

	ghostty "go.mitchellh.com/libghostty"

	"tex/internal/proto"
)

// Theme is the daemon-owned v1 colour theme (PROTOCOL.md "Theme").
type Theme struct {
	Fg, Bg, Cursor RGB
	Palette16      [16]RGB
}

// DefaultTheme returns the v1 theme.
func DefaultTheme() Theme {
	hex := []string{
		"#1C1E24", "#E5534B", "#6FCF97", "#F2C14A", "#79C0FF", "#D2A8FF", "#56D4DD", "#C9CCD4",
		"#4B5060", "#FF7B72", "#7EE787", "#FFD580", "#A5D6FF", "#E2C5FF", "#8AE9F0", "#F2F3F6",
	}
	t := Theme{Fg: must("#C9CCD4"), Bg: must("#0D0E11"), Cursor: must("#FF7A1F")}
	for i, h := range hex {
		t.Palette16[i] = must(h)
	}
	return t
}

// ThemeFrom validates and converts a set_theme payload.
func ThemeFrom(c proto.ThemeColors) (Theme, error) {
	var t Theme
	var err error
	if t.Fg, err = ParseHex(c.Fg); err != nil {
		return t, fmt.Errorf("theme fg: %w", err)
	}
	if t.Bg, err = ParseHex(c.Bg); err != nil {
		return t, fmt.Errorf("theme bg: %w", err)
	}
	if t.Cursor, err = ParseHex(c.Cursor); err != nil {
		return t, fmt.Errorf("theme cursor: %w", err)
	}
	if len(c.Palette) != 16 {
		return t, fmt.Errorf("theme palette: want 16 colours, got %d", len(c.Palette))
	}
	for i, h := range c.Palette {
		if t.Palette16[i], err = ParseHex(h); err != nil {
			return t, fmt.Errorf("theme palette %d: %w", i, err)
		}
	}
	return t, nil
}

func must(h string) RGB {
	c, err := ParseHex(h)
	if err != nil {
		panic(err)
	}
	return c
}

func toG(c RGB) ghostty.ColorRGB   { return ghostty.ColorRGB{R: c.R, G: c.G, B: c.B} }
func fromG(c ghostty.ColorRGB) RGB { return RGB{c.R, c.G, c.B} }

// Apply installs the theme as the terminal's default colours and palette.
// Palette entries 16–255 keep Ghostty's standard cube/greyscale ramp.
func (t Theme) Apply(term *ghostty.Terminal) error {
	fg, bg, cur := toG(t.Fg), toG(t.Bg), toG(t.Cursor)
	if err := term.SetColorForeground(&fg); err != nil {
		return err
	}
	if err := term.SetColorBackground(&bg); err != nil {
		return err
	}
	if err := term.SetColorCursor(&cur); err != nil {
		return err
	}
	pal := ghostty.DefaultPalette()
	for i, c := range t.Palette16 {
		pal[i] = toG(c)
	}
	return term.SetColorPalette(&pal)
}

// Reader extracts rows from a libghostty RenderState. It owns reusable
// iterators; use one Reader per pane, from one goroutine at a time.
type Reader struct {
	RS    *ghostty.RenderState
	rows  *ghostty.RenderStateRowIterator
	cells *ghostty.RenderStateRowCells
	buf   []byte
}

// NewReader allocates a render state and iterators.
func NewReader() (*Reader, error) {
	rs, err := ghostty.NewRenderState()
	if err != nil {
		return nil, err
	}
	ri, err := ghostty.NewRenderStateRowIterator()
	if err != nil {
		rs.Close()
		return nil, err
	}
	rc, err := ghostty.NewRenderStateRowCells()
	if err != nil {
		rs.Close()
		ri.Close()
		return nil, err
	}
	return &Reader{RS: rs, rows: ri, cells: rc}, nil
}

// Close frees the native handles.
func (r *Reader) Close() {
	r.cells.Close()
	r.rows.Close()
	r.RS.Close()
}

// Snapshot is what Read extracts after an Update.
type Snapshot struct {
	Cols, Rows int
	Dirty      ghostty.RenderStateDirty
	Fg, Bg     RGB
	CursorRGB  RGB
	Cursor     struct {
		X, Y           int
		Visible, Blink bool
		Style          string
	}
	// Lines holds every row whose content must be sent: all rows if full was
	// requested or the render state is globally dirty, else only dirty rows.
	// Each line's Dirty flag says whether it changed since the last Read.
	Lines []FrameLine
	// AllRows reports whether Lines covers every row.
	AllRows bool
}

// Read updates the render state from term (caller holds the terminal lock)
// and extracts the rows to send. When full is true every row is returned.
// Dirty flags are consumed.
func (r *Reader) Read(term *ghostty.Terminal, full bool, theme Theme) (*Snapshot, error) {
	if err := r.RS.Update(term); err != nil {
		return nil, fmt.Errorf("render update: %w", err)
	}
	s := &Snapshot{}
	cols, err := r.RS.Cols()
	if err != nil {
		return nil, err
	}
	rows, err := r.RS.Rows()
	if err != nil {
		return nil, err
	}
	s.Cols, s.Rows = int(cols), int(rows)
	if s.Dirty, err = r.RS.Dirty(); err != nil {
		return nil, err
	}
	colors, err := r.RS.Colors()
	if err != nil {
		return nil, err
	}
	s.Fg, s.Bg = fromG(colors.Foreground), fromG(colors.Background)
	s.CursorRGB = theme.Cursor
	if colors.CursorHasValue {
		s.CursorRGB = fromG(colors.Cursor)
	}
	cur, err := r.RS.Cursor()
	if err != nil {
		return nil, err
	}
	s.Cursor.Visible = cur.Visible && cur.ViewportHasValue
	s.Cursor.Blink = cur.Blinking
	if cur.ViewportHasValue {
		s.Cursor.X, s.Cursor.Y = int(cur.ViewportX), int(cur.ViewportY)
		if cur.WideTail && s.Cursor.X > 0 {
			s.Cursor.X--
		}
	}
	s.Cursor.Style = cursorStyleName(cur.VisualStyle)

	all := full || s.Dirty == ghostty.RenderStateDirtyFull
	s.AllRows = all
	if err := r.RS.RowIterator(r.rows); err != nil {
		return nil, err
	}
	y := 0
	for r.rows.Next() {
		dirty, err := r.rows.Dirty()
		if err != nil {
			return nil, err
		}
		if all || dirty {
			cells, err := r.readRow(term, y, s.Fg, s.Bg)
			if err != nil {
				return nil, err
			}
			s.Lines = append(s.Lines, FrameLine{Y: y, Runs: BuildRuns(cells), Dirty: dirty || s.Dirty == ghostty.RenderStateDirtyFull})
		}
		y++
	}
	if err := r.RS.Clean(); err != nil {
		return nil, err
	}
	return s, nil
}

func cursorStyleName(s ghostty.CursorStyle) string {
	switch s {
	case ghostty.CursorStyleBar:
		return "bar"
	case ghostty.CursorStyleUnderline:
		return "underline"
	case ghostty.CursorStyleBlockHollow:
		return "block_hollow"
	default:
		return "block"
	}
}

// maxLinkLen caps the OSC 8 URIs sent to clients; longer ones are dropped.
const maxLinkLen = 2048

func (r *Reader) readRow(term *ghostty.Terminal, y int, defFg, defBg RGB) ([]Cell, error) {
	if err := r.rows.Cells(r.cells); err != nil {
		return nil, err
	}
	var out []Cell
	var st ghostty.RenderCellStyle
	x := -1
	for r.cells.Next() {
		x++
		raw, err := r.cells.Raw()
		if err != nil {
			return nil, err
		}
		wide, err := raw.Wide()
		if err != nil {
			return nil, err
		}
		if wide == ghostty.CellWideSpacerTail {
			continue
		}
		cell := Cell{Width: 1}
		if wide == ghostty.CellWideWide {
			cell.Width = 2
		}
		if wide != ghostty.CellWideSpacerHead {
			r.buf, err = r.cells.AppendGraphemes(r.buf[:0])
			if err != nil {
				return nil, err
			}
			cell.Text = string(r.buf)
		}
		if err := r.cells.StyleInto(&st); err != nil {
			return nil, err
		}
		if st.HasStyling || st.HasForeground || st.HasBackground {
			style, err := r.cells.Style()
			if err != nil {
				return nil, err
			}
			cell.Style = resolveStyle(&st, style, defFg, defBg)
			if style.Invisible() {
				cell.Text = ""
			}
		}
		if has, err := raw.HasHyperlink(); err == nil && has {
			cell.Link = hyperlinkAt(term, x, y)
		}
		out = append(out, cell)
	}
	return out, nil
}

// hyperlinkAt returns the OSC 8 URI of viewport cell (x, y), or "" if it has
// none or the URI is too long to send.
func hyperlinkAt(term *ghostty.Terminal, x, y int) string {
	ref, err := term.GridRef(ghostty.Point{Tag: ghostty.PointTagViewport, X: uint16(x), Y: uint32(y)})
	if err != nil {
		return ""
	}
	uri, err := ref.HyperlinkURI()
	if err != nil || len(uri) > maxLinkLen {
		return ""
	}
	return uri
}

// resolveStyle builds a Style with inverse already applied to fg/bg.
func resolveStyle(st *ghostty.RenderCellStyle, style *ghostty.Style, defFg, defBg RGB) Style {
	s := Style{
		Bold:   st.Bold,
		Dim:    st.Faint,
		Italic: st.Italic,
		Strike: st.Strikethrough,
		Blink:  style.Blink(),
	}
	switch style.Underline() {
	case ghostty.UnderlineNone:
	case ghostty.UnderlineDouble:
		s.Underline = 2
	case ghostty.UnderlineCurly:
		s.Underline = 3
	default:
		s.Underline = 1
	}
	if st.HasForeground {
		s.Fg = fromG(st.Foreground).Hex()
	}
	if st.HasBackground {
		s.Bg = fromG(st.Background).Hex()
	}
	if st.Inverse {
		s.Inverse = true
		fg, bg := s.Fg, s.Bg
		if fg == "" {
			fg = defFg.Hex()
		}
		if bg == "" {
			bg = defBg.Hex()
		}
		s.Fg, s.Bg = bg, fg
	}
	return s
}

// Frame assembles a screen frame from the snapshot. With full, every line is
// included and Full is set; otherwise only dirty lines (Full is set anyway if
// the whole screen was dirty).
func (s *Snapshot) Frame(paneID string, sb proto.Scrollback, full bool) *Frame {
	f := &Frame{
		PaneID: paneID,
		Full:   full || s.AllRows,
		Cols:   s.Cols,
		Rows:   s.Rows,
		Colors: proto.Colors{Fg: s.Fg.Hex(), Bg: s.Bg.Hex(), Cursor: s.CursorRGB.Hex()},
		Cursor: proto.Cursor{
			X: s.Cursor.X, Y: s.Cursor.Y, Visible: s.Cursor.Visible,
			Style: s.Cursor.Style, Blink: s.Cursor.Blink,
		},
		Scrollback: sb,
	}
	for _, l := range s.Lines {
		if f.Full || l.Dirty {
			f.Lines = append(f.Lines, l)
		}
	}
	return f
}
