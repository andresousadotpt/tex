package server

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"sort"
	"time"

	"golang.org/x/sys/unix"

	"tex/internal/pane"
	"tex/internal/proto"
	"tex/internal/resume"
)

// Saving and restoring (PROTOCOL.md "Saving and restoring").
//
// The daemon writes its sessions and panes to Config.StatePath whenever they
// change, and Restore starts them again on the next start, with the same ids,
// so clients find their layouts. A pane whose agent reported with
// agent_report starts the agent again.

const (
	stateVersion = 1
	// saveDelay coalesces bursts of changes into one write.
	saveDelay = 500 * time.Millisecond
	// ownerGrace is how long a resume record outlives its agent's process. At
	// logout the agent can exit a moment before the daemon is told to stop,
	// and the record must still be saved then.
	ownerGrace = 3 * time.Second
	// pendingGrace is how long a restored record waits for the restarted agent
	// to report again before it is dropped.
	pendingGrace = 2 * time.Minute
)

// savedState is the file's content. Unknown fields are ignored on load, so
// later versions can add to it.
type savedState struct {
	Version  int            `json:"version"`
	SavedAt  time.Time      `json:"saved_at"`
	Sessions []savedSession `json:"sessions"`
}

type savedSession struct {
	ID        string      `json:"id"`
	Name      string      `json:"name"`
	CreatedAt time.Time   `json:"created_at"`
	Panes     []savedPane `json:"panes"`
}

type savedPane struct {
	ID        string         `json:"id"`
	Name      string         `json:"name,omitempty"`
	Cwd       string         `json:"cwd"`
	Command   []string       `json:"command"`
	Cols      int            `json:"cols"`
	Rows      int            `json:"rows"`
	CreatedAt time.Time      `json:"created_at"`
	Resume    *resume.Record `json:"resume,omitempty"`
	// Screen is the pane's text and scrollback (VT text with styles, see
	// pane.SavedScreen), saved only by the last save before the daemon stops
	// or restarts. It holds pane contents: never log it.
	Screen []byte `json:"screen,omitempty"`
}

// resumeEntry is a pane's resume record and what the daemon knows about its
// owner.
type resumeEntry struct {
	rec *resume.Record
	// goneAt is when the owner was first seen gone (zero while it runs).
	goneAt time.Time
	// restoredAt is set for a record loaded from disk whose agent hasn't
	// reported again yet (rec.OwnerPID is 0).
	restoredAt time.Time
}

func (s *Server) proc() resume.Proc {
	if s.cfg.Proc != nil {
		return s.cfg.Proc
	}
	return resume.System{}
}

// paneInfoLocked is p.Info() plus what the server knows about the pane.
func (s *Server) paneInfoLocked(p *pane.Pane) proto.Pane {
	info := p.Info()
	if e := s.resumes[p.ID]; e != nil {
		info.Resume = &proto.PaneResume{Agent: e.rec.Agent, ReportedAt: e.rec.ReportedAt}
	}
	return info
}

// agentReport records how to resume the agent that reported from peerPID in
// paneID.
func (s *Server) agentReport(peerPID int, paneID, agent, sessionID, cwd string) error {
	rule := resume.Rules[agent]
	if rule == nil {
		return fmt.Errorf("unknown agent %q", agent)
	}
	if fi, err := os.Stat(cwd); err != nil || !fi.IsDir() || !filepath.IsAbs(cwd) {
		return fmt.Errorf("cwd %q is not a directory", cwd)
	}
	p, err := s.pane(paneID)
	if err != nil {
		return err
	}
	if peerPID <= 0 {
		return errors.New("can't identify the reporting process")
	}
	pr := s.proc()
	rec, err := resume.Find(pr, rule, peerPID, p.PID(), sessionID, cwd)
	if errors.Is(err, resume.ErrNotResumable) {
		return nil // e.g. `claude -p`: nothing to resume, and not an error
	}
	if err != nil {
		return err
	}
	rec.ReportedAt = time.Now().UTC().Truncate(time.Second)

	s.mu.Lock()
	defer s.mu.Unlock()
	if _, ok := s.panes[paneID]; !ok {
		return fmt.Errorf("no pane %q", paneID)
	}
	// An agent started by another agent in the same pane (a nested run)
	// doesn't replace the outer one: resuming the outer agent is what brings
	// the pane back.
	if old := s.resumes[paneID]; old != nil && old.rec.OwnerPID > 0 && old.rec.OwnerPID != rec.OwnerPID &&
		old.goneAt.IsZero() && isAncestor(pr, old.rec.OwnerPID, rec.OwnerPID) {
		return nil
	}
	s.resumes[paneID] = &resumeEntry{rec: rec}
	s.changed()
	log.Printf("pane %s: %s can be resumed", paneID, rule.Name)
	return nil
}

func isAncestor(pr resume.Proc, anc, pid int) bool {
	for n := 0; pid > 1 && n < 64; n++ {
		pid = pr.Parent(pid)
		if pid == anc {
			return true
		}
	}
	return false
}

// expireResumes drops records whose agent exited more than ownerGrace ago, and
// restored records whose agent never reported again. Called every second.
func (s *Server) expireResumes(now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	dirty := false
	for id, e := range s.resumes {
		if _, listed := s.panes[id]; !listed && !s.closedPaneIDLocked(id) {
			delete(s.resumes, id)
			dirty = true
			continue
		}
		if e.rec.OwnerPID == 0 {
			if now.Sub(e.restoredAt) >= pendingGrace {
				delete(s.resumes, id)
				dirty = true
			}
			continue
		}
		if resume.Alive(e.rec.OwnerPID) {
			e.goneAt = time.Time{}
			continue
		}
		if e.goneAt.IsZero() {
			e.goneAt = now
		} else if now.Sub(e.goneAt) >= ownerGrace {
			delete(s.resumes, id)
			dirty = true
		}
	}
	if dirty {
		s.changed()
	}
}

// ---- saving ----

// snapshotLocked builds what is saved: every listed session and pane, and
// with screens their contents. Closed (hidden) items are left out.
func (s *Server) snapshotLocked(screens bool) savedState {
	st := savedState{Version: stateVersion, SavedAt: time.Now().UTC().Truncate(time.Second), Sessions: []savedSession{}}
	for _, ss := range s.sessions {
		out := savedSession{ID: ss.ID, Name: ss.Name, CreatedAt: ss.CreatedAt, Panes: []savedPane{}}
		for _, p := range ss.Panes {
			info := p.Info()
			sp := savedPane{
				ID: p.ID, Name: info.Name, Cwd: info.Cwd, Command: p.Command,
				Cols: info.Cols, Rows: info.Rows, CreatedAt: p.CreatedAt,
			}
			if e := s.resumes[p.ID]; e != nil {
				sp.Resume = e.rec
			}
			if screens {
				sp.Screen = p.SavedScreen()
			}
			out.Panes = append(out.Panes, sp)
		}
		st.Sessions = append(st.Sessions, out)
	}
	return st
}

// requestSave schedules a save. Never blocks.
func (s *Server) requestSave() {
	if s.cfg.StatePath == "" {
		return
	}
	select {
	case s.saveCh <- struct{}{}:
	default:
	}
}

func (s *Server) saveLoop() {
	if s.cfg.StatePath == "" {
		return
	}
	for {
		select {
		case <-s.saveCh:
		case <-s.shutdownCh:
			return
		}
		select {
		case <-time.After(saveDelay):
		case <-s.shutdownCh:
			return // Shutdown saves one last time itself
		}
		s.save()
	}
}

// save writes the state file atomically, unless saving has stopped.
func (s *Server) save() { s.saveNow(false) }

// saveNow is save; with screens it saves the panes' contents too, which only
// the last save before stopping or restarting does (they are large).
func (s *Server) saveNow(screens bool) {
	if s.cfg.StatePath == "" {
		return
	}
	s.saveMu.Lock()
	defer s.saveMu.Unlock()
	s.mu.Lock()
	if s.saveStopped {
		s.mu.Unlock()
		return
	}
	st := s.snapshotLocked(screens)
	s.mu.Unlock()
	if err := writeState(s.cfg.StatePath, st); err != nil {
		log.Printf("saving sessions: %v", err)
	}
}

// stopSaving makes the current state the one the next start restores
// (unless discard), and stops saving, so that panes dying during shutdown
// don't change it.
func (s *Server) stopSaving(discard bool) {
	if s.cfg.StatePath == "" {
		return
	}
	if !discard {
		s.saveNow(true)
	}
	s.saveMu.Lock()
	defer s.saveMu.Unlock()
	s.mu.Lock()
	s.saveStopped = true
	s.mu.Unlock()
	if discard {
		if err := os.Remove(s.cfg.StatePath); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Printf("discarding saved sessions: %v", err)
		} else {
			log.Printf("discarded saved sessions")
		}
	}
}

func writeState(path string, st savedState) error {
	b, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".state-*.json")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		return err
	}
	if _, err := tmp.Write(append(b, '\n')); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// ---- restoring ----

// Restore starts the sessions saved by the previous daemon. Call it before
// Serve. A pane that can't start is skipped; a missing file is no error.
func (s *Server) Restore() error {
	if s.cfg.StatePath == "" {
		return nil
	}
	b, err := os.ReadFile(s.cfg.StatePath)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var st savedState
	if err := json.Unmarshal(b, &st); err != nil {
		return fmt.Errorf("%s: %w", s.cfg.StatePath, err)
	}
	if st.Version != stateVersion {
		return fmt.Errorf("%s: unknown version %d", s.cfg.StatePath, st.Version)
	}
	home, _ := os.UserHomeDir()
	now := time.Now()
	nPanes, nAgents := 0, 0

	s.mu.Lock()
	defer s.mu.Unlock()
	for _, sv := range st.Sessions {
		if sv.ID == "" || s.sessionByID(sv.ID) != nil {
			continue
		}
		ss := &Session{ID: sv.ID, Name: sv.Name, CreatedAt: sv.CreatedAt}
		for _, sp := range sv.Panes {
			if sp.ID == "" || len(sp.Command) == 0 || s.panes[sp.ID] != nil {
				continue
			}
			spec := paneSpec{cwd: firstDir(sp.Cwd, home), command: sp.Command, cols: sp.Cols, rows: sp.Rows}
			var launch []string
			rec := sp.Resume
			if rec != nil && resume.Rules[rec.Agent] != nil && isDir(rec.Cwd) {
				if argv, ok := resume.Launch(sp.Command, rec); ok {
					launch, spec.cwd = argv, rec.Cwd
				}
			}
			if launch == nil {
				rec = nil
			}
			if err := s.defaults(&spec); err != nil {
				log.Printf("restoring pane %s: %v", sp.ID, err)
				continue
			}
			p, err := s.startPaneWithLocked(sp.ID, ss.ID, spec, pane.Config{Launch: launch, CreatedAt: sp.CreatedAt, Name: sp.Name, Replay: sp.Screen})
			if err != nil {
				log.Printf("restoring pane %s: %v", sp.ID, err)
				continue
			}
			ss.Panes = append(ss.Panes, p)
			nPanes++
			if rec != nil {
				rec.OwnerPID = 0
				s.resumes[p.ID] = &resumeEntry{rec: rec, restoredAt: now}
				nAgents++
			}
		}
		if len(ss.Panes) == 0 {
			continue
		}
		if ss.CreatedAt.IsZero() {
			ss.CreatedAt = ss.Panes[0].CreatedAt
		}
		s.sessions = append(s.sessions, ss)
	}
	sort.SliceStable(s.sessions, func(i, j int) bool { return s.sessions[i].CreatedAt.Before(s.sessions[j].CreatedAt) })
	for _, ss := range s.sessions {
		sort.SliceStable(ss.Panes, func(i, j int) bool { return ss.Panes[i].CreatedAt.Before(ss.Panes[j].CreatedAt) })
	}
	log.Printf("restored %d sessions, %d panes, %d agents", len(s.sessions), nPanes, nAgents)
	s.changed()
	return nil
}

func isDir(p string) bool {
	if p == "" || !filepath.IsAbs(p) {
		return false
	}
	fi, err := os.Stat(p)
	return err == nil && fi.IsDir()
}

// firstDir returns the first argument that is an existing directory.
func firstDir(dirs ...string) string {
	for _, d := range dirs {
		if isDir(d) {
			return d
		}
	}
	return ""
}

// peerPID returns the pid of the process on the other end of nc, or 0.
func peerPID(nc net.Conn) int {
	uc, ok := nc.(*net.UnixConn)
	if !ok {
		return 0
	}
	raw, err := uc.SyscallConn()
	if err != nil {
		return 0
	}
	pid := 0
	_ = raw.Control(func(fd uintptr) {
		if v, err := unix.GetsockoptInt(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERPID); err == nil {
			pid = v
		}
	})
	return pid
}
