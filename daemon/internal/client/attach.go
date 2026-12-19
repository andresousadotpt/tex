package client

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"

	"golang.org/x/term"

	"tex/internal/proto"
)

// PrefixKey is Ctrl-b; `Ctrl-b d` detaches, `Ctrl-b Ctrl-b` sends Ctrl-b.
const PrefixKey = 0x02

// AttachResult says why Attach returned.
type AttachResult struct {
	Detached bool
	Exited   bool
	ExitCode int
	Lost     bool
}

func (r AttachResult) String() string {
	switch {
	case r.Exited:
		return fmt.Sprintf("[pane exited with code %d]", r.ExitCode)
	case r.Lost:
		return "[lost connection to tex daemon]"
	default:
		return "[detached]"
	}
}

// Attach runs a raw-mode terminal client for paneID on in/out until the user
// detaches, the pane exits, or the connection drops.
func Attach(c *Client, paneID string, in, out *os.File) (AttachResult, error) {
	inFd, outFd := int(in.Fd()), int(out.Fd())
	if !term.IsTerminal(inFd) {
		return AttachResult{}, fmt.Errorf("attach needs a terminal on stdin")
	}
	cols, rows := outerSize(outFd)
	old, err := term.MakeRaw(inFd)
	if err != nil {
		return AttachResult{}, err
	}
	r := newRenderer(out, cols, rows)
	r.enter()
	defer func() {
		r.leave()
		_ = term.Restore(inFd, old)
	}()

	if err := c.Call(&proto.Request{Type: "attach", PaneID: paneID, Cols: cols, Rows: rows}, nil); err != nil {
		return AttachResult{}, err
	}

	result := make(chan AttachResult, 2)

	// SIGWINCH → resize.
	winch := make(chan os.Signal, 1)
	signal.Notify(winch, syscall.SIGWINCH)
	defer signal.Stop(winch)
	go func() {
		for range winch {
			w, h := outerSize(outFd)
			r.setOuter(w, h)
			_ = c.Send(&proto.Request{Type: "resize", PaneID: paneID, Cols: w, Rows: h})
		}
	}()

	// stdin → input, with the Ctrl-b prefix.
	go func() {
		buf := make([]byte, 4096)
		prefix := false
		for {
			n, err := in.Read(buf)
			if n > 0 {
				var send bytes.Buffer
				for _, b := range buf[:n] {
					if prefix {
						prefix = false
						switch b {
						case 'd', 'D':
							result <- AttachResult{Detached: true}
							return
						case PrefixKey:
							send.WriteByte(PrefixKey)
						default:
							send.WriteByte(PrefixKey)
							send.WriteByte(b)
						}
						continue
					}
					if b == PrefixKey {
						prefix = true
						continue
					}
					send.WriteByte(b)
				}
				if send.Len() > 0 {
					if c.Send(&proto.Request{Type: "input", PaneID: paneID, Data: send.Bytes()}) != nil {
						result <- AttachResult{Lost: true}
						return
					}
				}
			}
			if err != nil {
				if err != io.EOF {
					result <- AttachResult{Detached: true}
				}
				return
			}
		}
	}()

	for {
		select {
		case res := <-result:
			_ = c.Send(&proto.Request{Type: "detach", PaneID: paneID})
			return res, nil
		case payload, ok := <-c.Events():
			if !ok {
				return AttachResult{Lost: true}, nil
			}
			env, err := proto.PeekType(payload)
			if err != nil {
				continue
			}
			switch env.Type {
			case "screen":
				var s proto.Screen
				if proto.Decode(payload, &s) == nil && s.PaneID == paneID {
					r.draw(&s)
				}
			case "title":
				var e proto.PaneEvent
				if proto.Decode(payload, &e) == nil && e.PaneID == paneID && e.Title != nil {
					r.title(*e.Title)
				}
			case "bell":
				var e proto.PaneEvent
				if proto.Decode(payload, &e) == nil && e.PaneID == paneID {
					_, _ = out.Write([]byte{0x07})
				}
			case "pane_exited":
				var e proto.PaneExited
				if proto.Decode(payload, &e) == nil && e.PaneID == paneID {
					return AttachResult{Exited: true, ExitCode: e.ExitCode}, nil
				}
			}
		}
	}
}

// renderer draws screen events onto the outer terminal.
type renderer struct {
	out         io.Writer
	outerW      int
	outerH      int
	styles      map[int]proto.StyleAttrs
	colors      proto.Colors
	lastTitle   string
	cursorShape string
}

func newRenderer(out io.Writer, w, h int) *renderer {
	return &renderer{out: out, outerW: w, outerH: h, styles: map[int]proto.StyleAttrs{}}
}

func (r *renderer) setOuter(w, h int) { r.outerW, r.outerH = w, h }

func (r *renderer) enter() {
	// Alt screen, clear, no autowrap (pane may be wider than us).
	io.WriteString(r.out, "\x1b[?1049h\x1b[H\x1b[2J\x1b[?7l")
}

func (r *renderer) leave() {
	io.WriteString(r.out, "\x1b[0m\x1b[?7h\x1b[0 q\x1b[?25h\x1b[?1049l")
}

func (r *renderer) title(t string) {
	if t == r.lastTitle {
		return
	}
	r.lastTitle = t
	fmt.Fprintf(r.out, "\x1b]2;%s\x07", strings.Map(func(c rune) rune {
		if c < 0x20 || c == 0x7f {
			return -1
		}
		return c
	}, t))
}

func (r *renderer) draw(s *proto.Screen) {
	for k, v := range s.Styles {
		if id, err := strconv.Atoi(k); err == nil {
			r.styles[id] = v
		}
	}
	r.colors = s.Colors
	var b strings.Builder
	b.WriteString("\x1b[?2026h\x1b[?25l")
	seen := map[int]bool{}
	for _, l := range s.Lines {
		if l.Y >= r.outerH {
			continue
		}
		seen[l.Y] = true
		fmt.Fprintf(&b, "\x1b[%d;1H\x1b[0m", l.Y+1)
		col := 0
		for _, run := range l.Runs {
			b.WriteString(r.sgr(run.S))
			for _, g := range splitGraphemes(run.T) {
				if col+run.W > r.outerW {
					break
				}
				b.WriteString(g)
				col += run.W
			}
		}
		b.WriteString("\x1b[0m\x1b[K")
	}
	if s.Full {
		for y := 0; y < r.outerH; y++ {
			if !seen[y] {
				fmt.Fprintf(&b, "\x1b[%d;1H\x1b[0m\x1b[K", y+1)
			}
		}
	}
	shape := cursorShape(s.Cursor.Style, s.Cursor.Blink)
	if shape != r.cursorShape {
		b.WriteString(shape)
		r.cursorShape = shape
	}
	fmt.Fprintf(&b, "\x1b[%d;%dH", s.Cursor.Y+1, s.Cursor.X+1)
	if s.Cursor.Visible && s.Scrollback.Offset == 0 {
		b.WriteString("\x1b[?25h")
	}
	b.WriteString("\x1b[?2026l")
	io.WriteString(r.out, b.String())
}

func cursorShape(style string, blink bool) string {
	n := 2
	switch style {
	case "underline":
		n = 4
	case "bar":
		n = 6
	}
	if blink {
		n--
	}
	return fmt.Sprintf("\x1b[%d q", n)
}

// sgr renders a style id as an SGR sequence (after a reset). Default colours
// are left to the outer terminal; inverse is re-expressed as SGR 7 so it
// looks right on the user's own theme.
func (r *renderer) sgr(id int) string {
	st := r.styles[id]
	parts := []string{"0"}
	fg, bg := st.Fg, st.Bg
	if st.Inv {
		fg, bg = st.Bg, st.Fg
		if strings.EqualFold(fg, r.colors.Fg) {
			fg = ""
		}
		if strings.EqualFold(bg, r.colors.Bg) {
			bg = ""
		}
		parts = append(parts, "7")
	}
	if st.B {
		parts = append(parts, "1")
	}
	if st.D {
		parts = append(parts, "2")
	}
	if st.I {
		parts = append(parts, "3")
	}
	switch st.U {
	case 0:
	case 2:
		parts = append(parts, "4:2")
	case 3:
		parts = append(parts, "4:3")
	default:
		parts = append(parts, "4")
	}
	if st.Blink {
		parts = append(parts, "5")
	}
	if st.X {
		parts = append(parts, "9")
	}
	if c := rgbParam(fg); c != "" {
		parts = append(parts, "38;2;"+c)
	}
	if c := rgbParam(bg); c != "" {
		parts = append(parts, "48;2;"+c)
	}
	return "\x1b[" + strings.Join(parts, ";") + "m"
}

func rgbParam(hex string) string {
	hex = strings.TrimPrefix(hex, "#")
	if len(hex) != 6 {
		return ""
	}
	v, err := strconv.ParseUint(hex, 16, 32)
	if err != nil {
		return ""
	}
	return fmt.Sprintf("%d;%d;%d", v>>16&0xff, v>>8&0xff, v&0xff)
}

// splitGraphemes approximates grapheme clusters: a base rune followed by any
// combining marks, variation selectors, or ZWJ sequences.
func splitGraphemes(s string) []string {
	var out []string
	var cur strings.Builder
	joinNext := false
	for _, r := range s {
		extend := joinNext || isExtend(r)
		if cur.Len() > 0 && !extend {
			out = append(out, cur.String())
			cur.Reset()
		}
		cur.WriteRune(r)
		joinNext = r == 0x200D
	}
	if cur.Len() > 0 {
		out = append(out, cur.String())
	}
	return out
}

func isExtend(r rune) bool {
	switch {
	case r == 0x200D, r >= 0xFE00 && r <= 0xFE0F, r >= 0x1F3FB && r <= 0x1F3FF,
		r >= 0x0300 && r <= 0x036F, r >= 0x1AB0 && r <= 0x1AFF,
		r >= 0x20D0 && r <= 0x20FF, r >= 0xE0020 && r <= 0xE007F:
		return true
	}
	return false
}

// outerSize returns the terminal size, defaulting to 80x24 when unknown
// (e.g. a pty whose size was never set).
func outerSize(fd int) (int, int) {
	w, h, err := term.GetSize(fd)
	if err != nil || w <= 0 || h <= 0 {
		return 80, 24
	}
	return w, h
}
