package pane

import (
	"bytes"

	ghostty "go.mitchellh.com/libghostty"
)

// Cell size in pixels that the mouse encoder works in. It matches the fixed
// 8×16 per cell that panes report to programs (PROTOCOL.md).
const (
	wheelCellW = 8
	wheelCellH = 16
	// wheelMaxLines caps the reports one request can produce.
	wheelMaxLines = 200
)

// Wheel handles mouse wheel motion over cell x,y (lines < 0 = up), the way a
// terminal does: to the program if it tracks the mouse, as ↑/↓ keys on the
// alternate screen with alternate scroll mode (1007), else by moving the viewport.
func (p *Pane) Wheel(lines, x, y int, mods []string) {
	if lines == 0 {
		return
	}
	if p.isExited() {
		p.Scroll(lines, "", 0)
		return
	}
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	out := p.wheelBytesLocked(lines, x, y, ParseMods(mods))
	p.mu.Unlock()
	if out == nil {
		p.Scroll(lines, "", 0)
		return
	}
	p.write(out)
}

// wheelBytesLocked returns what the program should get for the wheel, or nil
// when the viewport should scroll instead.
func (p *Pane) wheelBytesLocked(lines, x, y int, mods ghostty.Mods) []byte {
	n := lines
	if n < 0 {
		n = -n
	}
	n = min(n, wheelMaxLines)
	if p.mouseTrackingLocked() {
		return p.wheelReportLocked(lines < 0, n, x, y, mods)
	}
	scr, err := p.term.ActiveScreen()
	if err != nil || scr != ghostty.ScreenAlternate {
		return nil
	}
	if on, err := p.term.Mode(ghostty.ModeMouseAlternateScroll); err != nil || !on {
		return nil
	}
	app, _ := p.term.Mode(ghostty.ModeCursorKeys)
	key := "\x1b["
	if app {
		key = "\x1bO"
	}
	if lines < 0 {
		key += "A"
	} else {
		key += "B"
	}
	return bytes.Repeat([]byte(key), n)
}

func (p *Pane) mouseTrackingLocked() bool {
	for _, m := range []ghostty.Mode{
		ghostty.ModeMouseEventX10, ghostty.ModeMouseEventNormal,
		ghostty.ModeMouseEventButton, ghostty.ModeMouseEventAny,
	} {
		if on, err := p.term.Mode(m); err == nil && on {
			return true
		}
	}
	return false
}

// wheelReportLocked encodes n wheel-button presses (button 4 up, 5 down) at
// cell x,y in the mouse format the program asked for. Wheel buttons have no
// release. Returns nil if the encoder produces nothing.
func (p *Pane) wheelReportLocked(up bool, n, x, y int, mods ghostty.Mods) []byte {
	cols, rows := max(p.cols, 1), max(p.rows, 1)
	x = min(max(x, 0), cols-1)
	y = min(max(y, 0), rows-1)
	enc, err := ghostty.NewMouseEncoder()
	if err != nil {
		return nil
	}
	defer enc.Close()
	if enc.SetFromTerminal(p.term) != nil {
		return nil
	}
	if enc.SetSize(ghostty.MouseEncoderSize{
		ScreenWidth: uint32(cols * wheelCellW), ScreenHeight: uint32(rows * wheelCellH),
		CellWidth: wheelCellW, CellHeight: wheelCellH,
	}) != nil {
		return nil
	}
	ev, err := ghostty.NewMouseEvent()
	if err != nil {
		return nil
	}
	defer ev.Close()
	button := ghostty.MouseButtonFive
	if up {
		button = ghostty.MouseButtonFour
	}
	if ev.SetAction(ghostty.MouseActionPress) != nil || ev.SetButton(button) != nil || ev.SetMods(mods) != nil {
		return nil
	}
	if ev.SetPosition(ghostty.MousePosition{
		X: float32(x*wheelCellW + wheelCellW/2), Y: float32(y*wheelCellH + wheelCellH/2),
	}) != nil {
		return nil
	}
	one, err := enc.Encode(ev)
	if err != nil || len(one) == 0 {
		return nil
	}
	return bytes.Repeat(one, n)
}
