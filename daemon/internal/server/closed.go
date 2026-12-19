package server

import (
	"errors"
	"fmt"
	"log"
	"sort"
	"time"

	"tex/internal/pane"
)

// Defaults for closed (undoable) panes and sessions. See "Closing and reopening"
// in PROTOCOL.md.
const (
	// DefaultCloseGrace is how long a closed item stays reopenable before it is killed.
	DefaultCloseGrace = 10 * time.Minute
	// DefaultClosedMax is how many closed items are kept; older ones are killed.
	DefaultClosedMax = 20
)

// ErrNothingToReopen is returned by undo_close when the stack is empty.
var ErrNothingToReopen = errors.New("nothing to reopen")

// closedItem is one entry of the closed stack: either a single pane (with what
// is needed to recreate its session) or a whole session.
type closedItem struct {
	// pane is set for a closed pane; session is the session it belonged to (its
	// Panes field is not used).
	pane *pane.Pane
	// index is where the closed pane sat in its session (-1 = unknown, the end).
	index int
	// session is the closed session (with its panes) or the closed pane's session.
	session *Session
	timer   *time.Timer
	// closedAt and grace give the deadline, which a restart carries over.
	closedAt time.Time
	grace    time.Duration
}

func (it *closedItem) panes() []*pane.Pane {
	if it.pane != nil {
		return []*pane.Pane{it.pane}
	}
	return it.session.Panes
}

func (s *Server) closeGrace() time.Duration {
	if s.cfg.CloseGrace > 0 {
		return s.cfg.CloseGrace
	}
	return DefaultCloseGrace
}

func (s *Server) closedMax() int {
	if s.cfg.ClosedMax > 0 {
		return s.cfg.ClosedMax
	}
	return DefaultClosedMax
}

// closedPaneIDLocked reports whether id belongs to a closed pane.
func (s *Server) closedPaneIDLocked(id string) bool {
	for _, it := range s.closed {
		for _, p := range it.panes() {
			if p.ID == id {
				return true
			}
		}
	}
	return false
}

// closedSessionIDLocked reports whether id belongs to a closed session, or to the
// session of a closed pane (which may be recreated on reopen).
func (s *Server) closedSessionIDLocked(id string) bool {
	for _, it := range s.closed {
		if it.session.ID == id {
			return true
		}
	}
	return false
}

// pushClosedLocked adds it to the stack, starts its grace timer and returns the
// items pushed out by the bound (the caller kills them after unlocking).
func (s *Server) pushClosedLocked(it *closedItem) []*closedItem {
	it.closedAt, it.grace = time.Now(), s.closeGrace()
	it.timer = time.AfterFunc(it.grace, func() { s.expireClosed(it) })
	s.closed = append(s.closed, it)
	var evicted []*closedItem
	for len(s.closed) > s.closedMax() {
		old := s.closed[0]
		s.closed = s.closed[1:]
		old.timer.Stop()
		evicted = append(evicted, old)
	}
	return evicted
}

func killClosed(items []*closedItem, why string) {
	for _, it := range items {
		for _, p := range it.panes() {
			p.Kill()
			log.Printf("closed pane %s killed (%s)", p.ID, why)
		}
	}
}

// expireClosed kills it once its grace period is over, if it is still closed.
func (s *Server) expireClosed(it *closedItem) {
	s.mu.Lock()
	found := false
	for i, x := range s.closed {
		if x == it {
			s.closed = append(s.closed[:i], s.closed[i+1:]...)
			found = true
			break
		}
	}
	s.mu.Unlock()
	if found {
		killClosed([]*closedItem{it}, "grace period over")
	}
}

// closePane hides a pane and keeps it reopenable for the grace period.
func (s *Server) closePane(id string) error {
	s.mu.Lock()
	p, ok := s.panes[id]
	if !ok {
		s.mu.Unlock()
		return fmt.Errorf("no pane %q", id)
	}
	ss := s.sessionByID(p.SessionID())
	meta := &Session{ID: p.SessionID()}
	if ss != nil {
		meta.Name, meta.CreatedAt = ss.Name, ss.CreatedAt
	}
	index := s.paneIndexLocked(p)
	s.removePaneLocked(p)
	evicted := s.pushClosedLocked(&closedItem{pane: p, index: index, session: meta})
	conns := s.connList()
	s.mu.Unlock()
	for _, c := range conns {
		c.detach(id)
	}
	killClosed(evicted, "too many closed")
	log.Printf("pane %s closed", id)
	s.changed()
	return nil
}

// closeSession hides a session with all its panes, reopenable for the grace period.
func (s *Server) closeSession(id string) error {
	s.mu.Lock()
	var ss *Session
	for i, x := range s.sessions {
		if x.ID == id {
			ss = x
			s.sessions = append(s.sessions[:i], s.sessions[i+1:]...)
			break
		}
	}
	if ss == nil {
		s.mu.Unlock()
		return fmt.Errorf("no session %q", id)
	}
	for _, p := range ss.Panes {
		delete(s.panes, p.ID)
		delete(s.titles, p.ID)
	}
	evicted := s.pushClosedLocked(&closedItem{session: ss})
	conns := s.connList()
	s.mu.Unlock()
	for _, p := range ss.Panes {
		for _, c := range conns {
			c.detach(p.ID)
		}
	}
	killClosed(evicted, "too many closed")
	log.Printf("session %s closed", id)
	s.changed()
	return nil
}

// undoClose reopens the newest closed item. It returns the pane, or the session
// when a whole session was reopened.
func (s *Server) undoClose() (*pane.Pane, *Session, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.closed) == 0 {
		return nil, nil, ErrNothingToReopen
	}
	it := s.closed[len(s.closed)-1]
	s.closed = s.closed[:len(s.closed)-1]
	it.timer.Stop()
	defer s.changed()

	if it.pane == nil {
		ss := it.session
		ss.Name = s.uniqueSessionNameLocked(ss.Name)
		for _, p := range ss.Panes {
			s.panes[p.ID] = p
		}
		s.insertSessionLocked(ss)
		log.Printf("session %s reopened", ss.ID)
		return nil, ss, nil
	}

	p := it.pane
	ss := s.sessionByID(it.session.ID)
	if ss == nil {
		ss = &Session{ID: it.session.ID, Name: s.uniqueSessionNameLocked(it.session.Name), CreatedAt: it.session.CreatedAt}
		if ss.CreatedAt.IsZero() {
			ss.CreatedAt = p.CreatedAt
		}
		s.insertSessionLocked(ss)
	}
	// Back where it was; the order is the user's (move_panes), not created_at.
	if i := it.index; i >= 0 && i < len(ss.Panes) {
		ss.Panes = append(ss.Panes[:i], append([]*pane.Pane{p}, ss.Panes[i:]...)...)
	} else {
		ss.Panes = append(ss.Panes, p)
	}
	s.panes[p.ID] = p
	log.Printf("pane %s reopened", p.ID)
	return p, nil, nil
}

func (s *Server) insertSessionLocked(ss *Session) {
	s.sessions = append(s.sessions, ss)
	sort.SliceStable(s.sessions, func(i, j int) bool { return s.sessions[i].CreatedAt.Before(s.sessions[j].CreatedAt) })
}

func (s *Server) uniqueSessionNameLocked(name string) string {
	return UniqueName(name, func(n string) bool {
		for _, ss := range s.sessions {
			if ss.Name == n {
				return true
			}
		}
		return false
	})
}

// takeAllClosedLocked empties the stack and stops every timer (for shutdown).
func (s *Server) takeAllClosedLocked() []*pane.Pane {
	var out []*pane.Pane
	for _, it := range s.closed {
		it.timer.Stop()
		out = append(out, it.panes()...)
	}
	s.closed = nil
	return out
}
