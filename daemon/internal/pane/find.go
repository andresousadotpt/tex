package pane

import (
	"errors"
	"log"

	ghostty "go.mitchellh.com/libghostty"

	"tex/internal/proto"
)

// maxFindFeeds bounds the search work done per frame, so a long scrollback never
// stalls output; the rest is picked up on later frames.
const maxFindFeeds = 64

// Find sets the text to find in this pane's screen and scrollback ("" ends find)
// and optionally moves the selection: step "next" goes to older matches, "previous"
// to newer ones. A new query selects the newest match. The viewport scrolls to the
// selected match when it is off screen. Every attached client gets a full frame
// with the new find state.
func (p *Pane) Find(query, step string, index int) {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	if err := p.findLocked(query, step, index); err != nil {
		log.Printf("pane %s: find: %v", p.ID, err)
	}
	p.mu.Unlock()
	p.markAllFull()
}

func (p *Pane) findLocked(query, step string, index int) error {
	if query == "" {
		if p.search != nil {
			p.search.Close()
			p.search = nil
		}
		p.findQuery = ""
		return nil
	}
	if p.search == nil {
		s, err := ghostty.NewSearch(p.term)
		if err != nil {
			return err
		}
		p.search = s
	}
	fresh := query != p.findQuery
	if err := p.search.SetNeedle([]byte(query)); err != nil {
		return err
	}
	p.findQuery = query
	if err := p.search.Run(); err != nil {
		return err
	}
	var err error
	switch {
	case index > 0:
		err = p.selectIndexLocked(index)
	case step == "previous":
		err = p.search.SelectPrevious()
	case step == "next" || fresh:
		err = p.search.SelectNext()
	}
	if err != nil && !isNoValue(err) {
		return err
	}
	return nil
}

func isNoValue(err error) bool {
	var ge *ghostty.Error
	return errors.As(err, &ge) && ge.Result == ghostty.ResultNoValue
}

// findStateLocked catches the search up with the terminal and returns what clients
// draw: the match count, the selected index and the visible match segments.
// Returns nil when find is not active. Caller holds p.mu.
func (p *Pane) findStateLocked() *proto.Find {
	if p.search == nil {
		return nil
	}
	for i := 0; i < maxFindFeeds; i++ {
		if err := p.search.Feed(); err != nil {
			break
		}
		st, err := p.search.Tick()
		if err != nil || st == ghostty.SearchStatusComplete {
			break
		}
	}
	f := &proto.Find{Query: p.findQuery, Matches: []proto.FindMatch{}}
	if n, err := p.search.MatchCount(); err == nil {
		f.Total = int(n)
	}
	if idx, err := p.search.SelectedIndex(); err == nil && idx != nil {
		f.Selected = int(*idx) + 1
	}
	var selStart, selEnd ghostty.Point
	haveSel := false
	if m, err := p.search.SelectedMatch(); err == nil && m != nil {
		a, e1 := p.term.PointFromGridRef(&m.Start, ghostty.PointTagScreen)
		b, e2 := p.term.PointFromGridRef(&m.End, ghostty.PointTagScreen)
		if e1 == nil && e2 == nil {
			selStart, selEnd, haveSel = a, b, true
		}
	}
	vms, err := p.search.ViewportMatches()
	if err != nil {
		return f
	}
	for i := range vms {
		m := &vms[i]
		a, e1 := p.term.PointFromGridRef(&m.Start, ghostty.PointTagViewport)
		b, e2 := p.term.PointFromGridRef(&m.End, ghostty.PointTagViewport)
		if e1 != nil || e2 != nil {
			continue // off screen
		}
		sel := false
		if haveSel {
			sa, e3 := p.term.PointFromGridRef(&m.Start, ghostty.PointTagScreen)
			sb, e4 := p.term.PointFromGridRef(&m.End, ghostty.PointTagScreen)
			sel = e3 == nil && e4 == nil && sa == selStart && sb == selEnd
		}
		f.Matches = append(f.Matches, segments(a, b, p.cols, p.rows, sel)...)
	}
	return f
}

// segments splits an inclusive match from a to b (viewport points) into one
// segment per row, clipped to the viewport.
func segments(a, b ghostty.Point, cols, rows int, sel bool) []proto.FindMatch {
	var out []proto.FindMatch
	for y := int(a.Y); y <= int(b.Y) && y < rows; y++ {
		x0, x1 := 0, cols-1
		if y == int(a.Y) {
			x0 = int(a.X)
		}
		if y == int(b.Y) {
			x1 = int(b.X)
		}
		if x1 >= x0 {
			out = append(out, proto.FindMatch{Y: y, X: x0, W: x1 - x0 + 1, Sel: sel})
		}
	}
	return out
}

// selectIndexLocked selects the index-th match (1-based, newest first).
func (p *Pane) selectIndexLocked(index int) error {
	n, err := p.search.MatchCount()
	if err != nil || n == 0 {
		return err
	}
	want := uint(index-1) % n
	for i := uint(0); i <= n; i++ {
		if cur, err := p.search.SelectedIndex(); err != nil {
			return err
		} else if cur != nil && *cur == want {
			return nil
		}
		if err := p.search.SelectNext(); err != nil {
			return err
		}
	}
	return nil
}

// maxLineRunes caps a find_all snippet line.
const maxLineRunes = 240

// FindAll searches this pane's screen and scrollback once, without touching the
// pane's own find state. It returns the match count and the lines of the newest
// maxLines matches.
func (p *Pane) FindAll(query string, maxLines int) (int, []proto.FindLine) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || query == "" {
		return 0, nil
	}
	s, err := ghostty.NewSearch(p.term)
	if err != nil {
		return 0, nil
	}
	defer s.Close()
	if s.SetNeedle([]byte(query)) != nil || s.Run() != nil {
		return 0, nil
	}
	n, err := s.MatchCount()
	if err != nil || n == 0 {
		return 0, nil
	}
	ms, err := s.Matches()
	if err != nil {
		return int(n), nil
	}
	fm, err := ghostty.NewFormatter(p.term, ghostty.WithFormatterUnwrap(true), ghostty.WithFormatterTrim(true))
	if err != nil {
		return int(n), nil
	}
	defer fm.Close()
	lines := []proto.FindLine{}
	for i := range ms {
		if len(lines) >= maxLines {
			break
		}
		m := &ms[i]
		line, err := p.term.SelectLine(ghostty.SelectLineOptions{Ref: &m.Start})
		if err != nil || line == nil {
			continue
		}
		ls, e1 := p.term.PointFromGridRef(&line.Start, ghostty.PointTagScreen)
		ms0, e2 := p.term.PointFromGridRef(&m.Start, ghostty.PointTagScreen)
		me, e3 := p.term.PointFromGridRef(&m.End, ghostty.PointTagScreen)
		if e1 != nil || e2 != nil || e3 != nil || fm.SetSelection(line) != nil {
			continue
		}
		text, err := fm.FormatString()
		if err != nil {
			continue
		}
		x := cellOffset(ls, ms0, p.cols)
		w := cellOffset(ms0, me, p.cols) + 1
		if r := []rune(text); len(r) > maxLineRunes {
			text = string(r[:maxLineRunes])
		}
		lines = append(lines, proto.FindLine{Index: i + 1, Text: text, X: x, W: w})
	}
	return int(n), lines
}

// cellOffset is how many cells b is after a on a soft-wrapped line of cols columns.
func cellOffset(a, b ghostty.Point, cols int) int {
	d := (int(b.Y)-int(a.Y))*cols + int(b.X) - int(a.X)
	if d < 0 {
		return 0
	}
	return d
}
