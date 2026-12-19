package server

import (
	"errors"
	"fmt"
	"log"

	"tex/internal/pane"
)

// movePanes moves panes to a new place: ids are taken out of their session
// and put back, in the given order, just before the pane before ("" = at the
// end) of session to ("" = the session they are in). Every id must be in one
// session, and before must be in the destination and not one of ids. Moving
// a session's last panes away removes that session. Clients use it to drag a
// tab (one pane, or every pane of a split) to a new place.
func (s *Server) movePanes(ids []string, to, before string) error {
	if len(ids) == 0 {
		return errors.New("pane_ids must not be empty")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	moving := make(map[string]bool, len(ids))
	var src *Session
	for _, id := range ids {
		p, ok := s.panes[id]
		if !ok {
			return fmt.Errorf("no pane %q", id)
		}
		if moving[id] {
			return fmt.Errorf("pane %q listed twice", id)
		}
		moving[id] = true
		if src == nil {
			src = s.sessionByID(p.SessionID())
		} else if src.ID != p.SessionID() {
			return errors.New("pane_ids must all be in one session")
		}
	}
	if src == nil {
		return fmt.Errorf("no session for pane %q", ids[0])
	}
	dst := src
	if to != "" && to != src.ID {
		if dst = s.sessionByID(to); dst == nil {
			return fmt.Errorf("no session %q", to)
		}
	}
	if before != "" {
		if moving[before] {
			return errors.New("before_pane_id must not be one of pane_ids")
		}
		p, ok := s.panes[before]
		if !ok || p.SessionID() != dst.ID {
			return fmt.Errorf("no pane %q in session %s", before, dst.ID)
		}
	}

	keep := func(ps []*pane.Pane) []*pane.Pane {
		out := make([]*pane.Pane, 0, len(ps))
		for _, p := range ps {
			if !moving[p.ID] {
				out = append(out, p)
			}
		}
		return out
	}
	rest := keep(dst.Panes)
	at := len(rest)
	for i, p := range rest {
		if p.ID == before {
			at = i
			break
		}
	}
	out := make([]*pane.Pane, 0, len(rest)+len(ids))
	out = append(out, rest[:at]...)
	for _, id := range ids {
		out = append(out, s.panes[id])
	}
	out = append(out, rest[at:]...)

	if dst == src {
		if samePanes(out, src.Panes) {
			return nil
		}
		src.Panes = out
		s.changed()
		return nil
	}
	src.Panes = keep(src.Panes)
	dst.Panes = out
	for _, id := range ids {
		s.panes[id].SetSessionID(dst.ID)
	}
	if len(src.Panes) == 0 {
		for i, x := range s.sessions {
			if x == src {
				s.sessions = append(s.sessions[:i], s.sessions[i+1:]...)
				break
			}
		}
	}
	log.Printf("moved %d panes from session %s to %s", len(ids), src.ID, dst.ID)
	s.changed()
	return nil
}

func samePanes(a, b []*pane.Pane) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// paneIndexLocked is where p sits in its session, or -1.
func (s *Server) paneIndexLocked(p *pane.Pane) int {
	if ss := s.sessionByID(p.SessionID()); ss != nil {
		for i, q := range ss.Panes {
			if q == p {
				return i
			}
		}
	}
	return -1
}
