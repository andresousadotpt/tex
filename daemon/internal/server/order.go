package server

import (
	"errors"
	"fmt"

	"tex/internal/pane"
)

// movePanes reorders panes inside their session: ids are taken out and put
// back, in the given order, just before the pane before ("" = at the end).
// Every id and before must be in the same session, and before must not be
// one of ids. Clients use it to drag a tab (one pane, or every pane of a
// split) to a new place.
func (s *Server) movePanes(ids []string, before string) error {
	if len(ids) == 0 {
		return errors.New("pane_ids must not be empty")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	moving := make(map[string]bool, len(ids))
	var ss *Session
	for _, id := range ids {
		p, ok := s.panes[id]
		if !ok {
			return fmt.Errorf("no pane %q", id)
		}
		if moving[id] {
			return fmt.Errorf("pane %q listed twice", id)
		}
		moving[id] = true
		if ss == nil {
			ss = s.sessionByID(p.SessionID)
		} else if ss.ID != p.SessionID {
			return errors.New("pane_ids must all be in one session")
		}
	}
	if ss == nil {
		return fmt.Errorf("no session for pane %q", ids[0])
	}
	if before != "" {
		if moving[before] {
			return errors.New("before_pane_id must not be one of pane_ids")
		}
		p, ok := s.panes[before]
		if !ok || p.SessionID != ss.ID {
			return fmt.Errorf("no pane %q in session %s", before, ss.ID)
		}
	}
	rest := make([]*pane.Pane, 0, len(ss.Panes))
	for _, p := range ss.Panes {
		if !moving[p.ID] {
			rest = append(rest, p)
		}
	}
	at := len(rest)
	for i, p := range rest {
		if p.ID == before {
			at = i
			break
		}
	}
	out := make([]*pane.Pane, 0, len(ss.Panes))
	out = append(out, rest[:at]...)
	for _, id := range ids {
		out = append(out, s.panes[id])
	}
	out = append(out, rest[at:]...)
	changed := false
	for i := range out {
		if out[i] != ss.Panes[i] {
			changed = true
			break
		}
	}
	if !changed {
		return nil
	}
	ss.Panes = out
	s.changed()
	return nil
}

// paneIndexLocked is where p sits in its session, or -1.
func (s *Server) paneIndexLocked(p *pane.Pane) int {
	if ss := s.sessionByID(p.SessionID); ss != nil {
		for i, q := range ss.Panes {
			if q == p {
				return i
			}
		}
	}
	return -1
}
