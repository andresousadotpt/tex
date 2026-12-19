package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"tex/internal/pane"
	"tex/internal/resume"
	"tex/internal/screen"
)

// Restarting in place (PROTOCOL.md "Restarting texd").
//
// `restart` replaces the daemon's program with a (possibly newer) tex binary
// by execve, so the pid stays the same: every pane process stays this
// process's child, every pty stays open, and the socket stays bound, so
// clients that reconnect wait in its backlog instead of failing. The old
// program writes what the new one needs (sessions, panes with their screens,
// the closed stack, resume records, theme, login environment) to an unlinked
// 0600 file and passes its descriptor in HandoffEnv.

const (
	// HandoffEnv names the variable that tells a starting daemon to take over
	// from the previous program (the handoff file's descriptor).
	HandoffEnv = "TEX_HANDOFF_FD"
	// HandoffVersion is the handoff file format. A binary must print it for
	// `tex __internal handoff-version` before the daemon execs it.
	HandoffVersion = 1

	handoffCheckTimeout = 5 * time.Second
)

// Handoff is the handoff file's content. It holds the login environment and
// pane contents: never log it.
type Handoff struct {
	Version  int                      `json:"version"`
	Listener int                      `json:"listener_fd"`
	Lock     int                      `json:"lock_fd"`
	Env      []string                 `json:"env"`
	Theme    screen.Theme             `json:"theme"`
	Sessions []handoffSession         `json:"sessions"`
	Closed   []handoffClosed          `json:"closed,omitempty"` // oldest first
	Resumes  map[string]handoffResume `json:"resumes,omitempty"`
	Titles   map[string]string        `json:"titles,omitempty"`
}

type handoffSession struct {
	ID        string        `json:"id"`
	Name      string        `json:"name"`
	CreatedAt time.Time     `json:"created_at"`
	Panes     []handoffPane `json:"panes"`
}

type handoffPane struct {
	ID        string            `json:"id"`
	SessionID string            `json:"session_id"`
	Command   []string          `json:"command"`
	CreatedAt time.Time         `json:"created_at"`
	State     pane.HandoffState `json:"state"`
}

type handoffClosed struct {
	// Pane is set for a closed pane; Session is then its session's metadata.
	// Otherwise Session is the closed session with its panes.
	Pane      *handoffPane   `json:"pane,omitempty"`
	Session   handoffSession `json:"session"`
	Remaining time.Duration  `json:"remaining"`
	// Index is where a closed pane sat in its session; nil (an older daemon)
	// means the end.
	Index *int `json:"index,omitempty"`
}

type handoffResume struct {
	Record     resume.Record `json:"record"`
	OwnerPID   int           `json:"owner_pid,omitempty"`
	GoneAt     time.Time     `json:"gone_at,omitempty"`
	RestoredAt time.Time     `json:"restored_at,omitempty"`
}

// ---- the old program ----

// checkRestart validates the restart request before it is answered: the
// daemon must own a real Listener, and binary (default: this daemon's own
// executable) must be a tex binary that speaks this handoff version.
func (s *Server) checkRestart(binary string) (string, error) {
	s.mu.Lock()
	_, ok := s.ln.(*Listener)
	busy := s.restarting
	s.mu.Unlock()
	if !ok {
		return "", errors.New("this daemon can't restart in place")
	}
	if busy {
		return "", errors.New("texd is already restarting")
	}
	if binary == "" {
		exe, err := os.Executable()
		if err != nil {
			return "", err
		}
		binary = exe
	}
	if !filepath.IsAbs(binary) {
		return "", fmt.Errorf("binary %q is not an absolute path", binary)
	}
	if real, err := filepath.EvalSymlinks(binary); err == nil {
		binary = real
	}
	fi, err := os.Stat(binary)
	if err != nil {
		return "", err
	}
	if !fi.Mode().IsRegular() || fi.Mode()&0o111 == 0 {
		return "", fmt.Errorf("%s is not an executable file", binary)
	}
	ctx, cancel := context.WithTimeout(context.Background(), handoffCheckTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, binary, "__internal", "handoff-version")
	// The app refuses to start with TEX_SPAWNED_BY set, so a wrong path that
	// names the app exits at once (PROTOCOL.md "Starting the daemon").
	cmd.Env = append(os.Environ(), "TEX_SPAWNED_BY=texd")
	cmd.Stdin = nil
	var out bytes.Buffer
	cmd.Stdout = io.Writer(&limitWriter{w: &out, n: 64})
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("%s can't take over this daemon (it doesn't support restarting in place)", binary)
	}
	v, err := strconv.Atoi(strings.TrimSpace(out.String()))
	if err != nil {
		return "", fmt.Errorf("%s is not a tex binary that can restart in place", binary)
	}
	if v != HandoffVersion {
		return "", fmt.Errorf("%s uses restart format %d, this daemon %d; stop and start texd instead", binary, v, HandoffVersion)
	}
	return binary, nil
}

type limitWriter struct {
	w io.Writer
	n int
}

func (l *limitWriter) Write(p []byte) (int, error) {
	k := len(p)
	if len(p) > l.n {
		p = p[:l.n]
	}
	l.n -= len(p)
	_, err := l.w.Write(p)
	return k, err
}

func (s *Server) isRestarting() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.restarting
}

// frozenPane is a pane handed over, with where it goes.
type frozenPane struct {
	p  *pane.Pane
	hp handoffPane
}

// restart hands everything to binary and execs it. It returns only if that
// failed, after putting everything back.
func (s *Server) restart(binary string) {
	s.mu.Lock()
	if s.restarting {
		s.mu.Unlock()
		return
	}
	s.restarting = true
	ln, _ := s.ln.(*Listener)
	s.mu.Unlock()

	err := s.handOver(binary, ln)
	// Still here: the exec didn't happen. Everything has been put back.
	log.Printf("restart failed, still running: %v", err)
	s.mu.Lock()
	s.restarting = false
	s.mu.Unlock()
}

func (s *Server) handOver(binary string, ln *Listener) error {
	lnFd, lockFd, err := ln.descriptors()
	if err != nil {
		return err
	}
	// 1. Stop accepting. New connections wait in the socket's backlog.
	resumeAccept, err := s.pauseAccept(ln)
	if err != nil {
		return err
	}
	defer resumeAccept()

	// 2. Take the model, and stop the closed items' timers.
	s.mu.Lock()
	h := &Handoff{
		Version: HandoffVersion, Listener: lnFd, Lock: lockFd,
		Env: s.cfg.Env, Theme: s.theme, Resumes: map[string]handoffResume{},
		Titles: map[string]string{},
	}
	var frozen []*frozenPane
	type closedRef struct {
		it        *closedItem
		remaining time.Duration
	}
	var closedRefs []closedRef
	now := time.Now()
	sessionPanes := map[string][]*frozenPane{}
	for _, ss := range s.sessions {
		for _, p := range ss.Panes {
			fp := &frozenPane{p: p, hp: handoffPane{ID: p.ID, SessionID: p.SessionID(), Command: p.Command, CreatedAt: p.CreatedAt}}
			frozen = append(frozen, fp)
			sessionPanes[ss.ID] = append(sessionPanes[ss.ID], fp)
		}
	}
	closedPanes := map[*closedItem][]*frozenPane{}
	for _, it := range s.closed {
		it.timer.Stop()
		rem := it.closedAt.Add(it.grace).Sub(now)
		if rem < time.Second {
			rem = time.Second
		}
		closedRefs = append(closedRefs, closedRef{it, rem})
		for _, p := range it.panes() {
			fp := &frozenPane{p: p, hp: handoffPane{ID: p.ID, SessionID: p.SessionID(), Command: p.Command, CreatedAt: p.CreatedAt}}
			frozen = append(frozen, fp)
			closedPanes[it] = append(closedPanes[it], fp)
		}
	}
	for id, e := range s.resumes {
		h.Resumes[id] = handoffResume{Record: *e.rec, OwnerPID: e.rec.OwnerPID, GoneAt: e.goneAt, RestoredAt: e.restoredAt}
	}
	for id, t := range s.titles {
		h.Titles[id] = t
	}
	sessions := append([]*Session(nil), s.sessions...)
	s.mu.Unlock()
	restartTimers := func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		for _, r := range closedRefs {
			it := r.it
			it.timer = time.AfterFunc(r.remaining, func() { s.expireClosed(it) })
		}
	}

	// 3. Park every pane between two reads and record it.
	var thawed sync.Once
	var done []*frozenPane
	thawAll := func() {
		thawed.Do(func() {
			for _, fp := range done {
				fp.p.Thaw()
			}
		})
	}
	for _, fp := range frozen {
		st, err := fp.p.Freeze()
		if err != nil {
			thawAll()
			restartTimers()
			return err
		}
		fp.hp.State = st
		done = append(done, fp)
	}
	for _, ss := range sessions {
		hs := handoffSession{ID: ss.ID, Name: ss.Name, CreatedAt: ss.CreatedAt}
		for _, fp := range sessionPanes[ss.ID] {
			hs.Panes = append(hs.Panes, fp.hp)
		}
		h.Sessions = append(h.Sessions, hs)
	}
	for _, r := range closedRefs {
		hc := handoffClosed{Remaining: r.remaining,
			Session: handoffSession{ID: r.it.session.ID, Name: r.it.session.Name, CreatedAt: r.it.session.CreatedAt}}
		fps := closedPanes[r.it]
		if r.it.pane != nil {
			hp := fps[0].hp
			hc.Pane = &hp
			idx := r.it.index
			hc.Index = &idx
		} else {
			for _, fp := range fps {
				hc.Session.Panes = append(hc.Session.Panes, fp.hp)
			}
		}
		h.Closed = append(h.Closed, hc)
	}

	fail := func(err error) error {
		thawAll()
		restartTimers()
		return err
	}

	// 4. Write the handoff file, unlinked, and keep the descriptors open
	// across exec.
	hf, err := writeHandoff(filepath.Dir(ln.path), h)
	if err != nil {
		return fail(err)
	}
	defer hf.Close()
	hfd := int(hf.Fd())
	for _, fd := range []int{lnFd, lockFd, hfd} {
		if err := clearCloexec(fd); err != nil {
			return fail(err)
		}
	}
	restoreCloexec := func() {
		for _, fd := range []int{lnFd, lockFd} {
			_ = setCloexec(fd)
		}
	}

	// 5. Save the sessions with their screens too, so that even a binary
	// that fails to start leaves something to restore.
	s.saveNow(true)

	// 6. Let queued replies (the restart "ok") go out, then close clients.
	s.mu.Lock()
	conns := s.connList()
	s.mu.Unlock()
	var wg sync.WaitGroup
	for _, c := range conns {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c.closeGracefully()
		}()
	}
	wg.Wait()

	// 7. Exec. On success this never returns.
	log.Printf("restarting into %s (%d panes)", binary, len(frozen))
	env := append(withoutEnv(os.Environ(), HandoffEnv), HandoffEnv+"="+strconv.Itoa(hfd))
	err = syscall.Exec(binary, []string{binary, "daemon", "--foreground"}, env)
	restoreCloexec()
	return fail(fmt.Errorf("exec %s: %w", binary, err))
}

// pauseAccept stops the accept loop without closing the socket. The
// returned func resumes it.
func (s *Server) pauseAccept(ln *Listener) (func(), error) {
	parked := make(chan struct{})
	resume := make(chan struct{})
	s.mu.Lock()
	s.acceptPause = &acceptPause{parked: parked, resume: resume}
	s.mu.Unlock()
	if err := ln.setDeadline(time.Unix(1, 0)); err != nil {
		s.mu.Lock()
		s.acceptPause = nil
		s.mu.Unlock()
		return nil, err
	}
	select {
	case <-parked:
	case <-time.After(2 * time.Second):
		_ = ln.setDeadline(time.Time{})
		s.mu.Lock()
		s.acceptPause = nil
		s.mu.Unlock()
		close(resume)
		return nil, errors.New("accept loop didn't stop")
	}
	var once sync.Once
	return func() {
		once.Do(func() {
			_ = ln.setDeadline(time.Time{})
			s.mu.Lock()
			s.acceptPause = nil
			s.mu.Unlock()
			close(resume)
		})
	}, nil
}

type acceptPause struct {
	parked chan struct{}
	resume chan struct{}
}

// acceptPaused is called by Serve after Accept failed with a timeout: if a
// restart paused accepting, it waits until it resumes and reports true.
func (s *Server) acceptPaused() bool {
	s.mu.Lock()
	ap := s.acceptPause
	s.mu.Unlock()
	if ap == nil {
		return false
	}
	select {
	case ap.parked <- struct{}{}:
	default: // already parked once
	}
	select {
	case <-ap.resume:
	case <-s.shutdownCh:
	}
	return true
}

func writeHandoff(dir string, h *Handoff) (*os.File, error) {
	f, err := os.CreateTemp(dir, ".handoff-*")
	if err != nil {
		return nil, err
	}
	name := f.Name()
	defer os.Remove(name) // the descriptor is what's handed over
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		return nil, err
	}
	enc := json.NewEncoder(f)
	if err := enc.Encode(h); err != nil {
		f.Close()
		return nil, err
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

func withoutEnv(env []string, name string) []string {
	out := env[:0:0]
	for _, kv := range env {
		if !strings.HasPrefix(kv, name+"=") {
			out = append(out, kv)
		}
	}
	return out
}

func clearCloexec(fd int) error {
	flags, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0)
	if err != nil {
		return err
	}
	_, err = unix.FcntlInt(uintptr(fd), unix.F_SETFD, flags&^unix.FD_CLOEXEC)
	return err
}

func setCloexec(fd int) error {
	flags, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0)
	if err != nil {
		return err
	}
	_, err = unix.FcntlInt(uintptr(fd), unix.F_SETFD, flags|unix.FD_CLOEXEC)
	return err
}

// ---- the new program ----

// LoadHandoff reads the handoff file the previous program passed as fdText
// (the value of HandoffEnv), and rebuilds its listener.
func LoadHandoff(fdText, socket string) (*Handoff, *Listener, error) {
	fd, err := strconv.Atoi(fdText)
	if err != nil || fd < 3 {
		return nil, nil, fmt.Errorf("bad %s %q", HandoffEnv, fdText)
	}
	f := os.NewFile(uintptr(fd), "handoff")
	defer f.Close()
	var h Handoff
	if err := json.NewDecoder(f).Decode(&h); err != nil {
		return nil, nil, fmt.Errorf("handoff file: %w", err)
	}
	if h.Version != HandoffVersion {
		return nil, nil, fmt.Errorf("handoff version %d, want %d", h.Version, HandoffVersion)
	}
	ln, err := listenerFromHandoff(h.Listener, h.Lock, socket)
	if err != nil {
		return nil, nil, err
	}
	return &h, ln, nil
}

// Adopt takes over the sessions and panes in h. Call it before Serve,
// instead of Restore.
func (s *Server) Adopt(h *Handoff) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.theme = h.Theme
	nPanes := 0
	for _, hs := range h.Sessions {
		ss := &Session{ID: hs.ID, Name: hs.Name, CreatedAt: hs.CreatedAt}
		for _, hp := range hs.Panes {
			if p := s.adoptPaneLocked(hp); p != nil {
				ss.Panes = append(ss.Panes, p)
				s.panes[p.ID] = p
				nPanes++
			}
		}
		if len(ss.Panes) > 0 {
			s.sessions = append(s.sessions, ss)
		}
	}
	now := time.Now()
	for _, hc := range h.Closed {
		meta := &Session{ID: hc.Session.ID, Name: hc.Session.Name, CreatedAt: hc.Session.CreatedAt}
		it := &closedItem{session: meta, index: -1}
		if hc.Index != nil {
			it.index = *hc.Index
		}
		if hc.Pane != nil {
			if it.pane = s.adoptPaneLocked(*hc.Pane); it.pane == nil {
				continue
			}
		} else {
			for _, hp := range hc.Session.Panes {
				if p := s.adoptPaneLocked(hp); p != nil {
					meta.Panes = append(meta.Panes, p)
				}
			}
			if len(meta.Panes) == 0 {
				continue
			}
		}
		nPanes += len(it.panes())
		// Keep the original deadline: closedAt + grace = now + remaining.
		it.grace = s.closeGrace()
		it.closedAt = now.Add(hc.Remaining - it.grace)
		s.closed = append(s.closed, it)
		it.timer = time.AfterFunc(hc.Remaining, func() { s.expireClosed(it) })
	}
	for id, hr := range h.Resumes {
		rec := hr.Record
		rec.OwnerPID = hr.OwnerPID
		s.resumes[id] = &resumeEntry{rec: &rec, goneAt: hr.GoneAt, restoredAt: hr.RestoredAt}
	}
	for id, t := range h.Titles {
		s.titles[id] = t
	}
	log.Printf("took over %d sessions, %d panes (%d closed items) from the previous program", len(s.sessions), nPanes, len(s.closed))
	s.changed()
}

// adoptPaneLocked rebuilds one pane, or ends its process if it can't.
func (s *Server) adoptPaneLocked(hp handoffPane) *pane.Pane {
	p, err := pane.Adopt(pane.Config{
		ID: hp.ID, SessionID: hp.SessionID, Command: hp.Command,
		Theme: s.theme, CreatedAt: hp.CreatedAt,
		Hooks: pane.Hooks{OnChange: s.changed, OnExit: s.paneExited},
	}, hp.State)
	if err != nil {
		log.Printf("pane %s: can't take over: %v", hp.ID, err)
		if !hp.State.Exited && hp.State.PID > 0 {
			_ = syscall.Kill(-hp.State.PID, syscall.SIGHUP)
		}
		_ = unix.Close(hp.State.Fd)
		return nil
	}
	return p
}
