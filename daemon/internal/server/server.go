// Package server implements texd: it accepts protocol connections and owns
// sessions and panes.
package server

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	ghostty "go.mitchellh.com/libghostty"
	"golang.org/x/sys/unix"

	"tex/internal/pane"
	"tex/internal/proto"
	"tex/internal/resume"
	"tex/internal/screen"
)

// Config configures a Server.
type Config struct {
	// SocketPath is reported in `status` and given to panes as TEX_SOCKET.
	SocketPath string
	// Env is the base environment for panes (normally the login-shell env).
	Env []string
	// Theme is the colour theme; zero value means screen.DefaultTheme().
	Theme *screen.Theme
	// CloseGrace is how long closed panes/sessions stay reopenable
	// (0 = DefaultCloseGrace).
	CloseGrace time.Duration
	// ClosedMax bounds the closed stack (0 = DefaultClosedMax).
	ClosedMax int
	// StatePath is where sessions are saved for the next start ("" = not
	// saved). See state.go.
	StatePath string
	// Proc reads the process table for agent_report (nil = the real one).
	Proc resume.Proc
	// CLIPath is given to panes as TEX_CLI, so an agent's hook can run
	// `tex __internal agent-report` ("" = not set).
	CLIPath string
}

// Session is a named group of panes.
type Session struct {
	ID        string
	Name      string
	CreatedAt time.Time
	Panes     []*pane.Pane
}

// Server is the daemon core.
type Server struct {
	cfg       Config
	theme     screen.Theme
	startedAt time.Time
	engine    string

	mu       sync.Mutex
	sessions []*Session // ordered by CreatedAt
	panes    map[string]*pane.Pane
	conns    map[*Conn]struct{}
	ln       net.Listener
	titles   map[string]string       // last title seen by the poller
	closed   []*closedItem           // closed, reopenable items; newest last
	resumes  map[string]*resumeEntry // pane id → how to resume its agent

	saveCh      chan struct{}
	saveMu      sync.Mutex // serialises writes of the state file
	saveStopped bool       // guarded by mu; set once shutdown has saved

	restarting  bool         // guarded by mu; a restart is handing over
	acceptPause *acceptPause // guarded by mu; set while a restart holds Accept

	changeCh     chan struct{}
	shutdownCh   chan struct{}
	shutdownOnce sync.Once
	wg           sync.WaitGroup
}

// New creates a server. Call Serve to accept connections.
func New(cfg Config) *Server {
	theme := screen.DefaultTheme()
	if cfg.Theme != nil {
		theme = *cfg.Theme
	}
	if cfg.Env == nil {
		cfg.Env = os.Environ()
	}
	return &Server{
		cfg:        cfg,
		theme:      theme,
		startedAt:  time.Now().UTC().Truncate(time.Second),
		engine:     engineName(),
		panes:      map[string]*pane.Pane{},
		conns:      map[*Conn]struct{}{},
		titles:     map[string]string{},
		resumes:    map[string]*resumeEntry{},
		saveCh:     make(chan struct{}, 1),
		changeCh:   make(chan struct{}, 1),
		shutdownCh: make(chan struct{}),
	}
}

func engineName() string {
	if bi, err := ghostty.GetBuildInfo(); err == nil && bi.VersionString != "" {
		return "libghostty-vt " + bi.VersionString
	}
	return "libghostty-vt"
}

// Done is closed once shutdown begins.
func (s *Server) Done() <-chan struct{} { return s.shutdownCh }

// Serve accepts connections on ln until Shutdown. It returns nil after a
// requested shutdown.
func (s *Server) Serve(ln net.Listener) error {
	s.mu.Lock()
	s.ln = ln
	s.mu.Unlock()
	go s.debounceLoop()
	go s.pollLoop()
	go s.saveLoop()
	for {
		nc, err := ln.Accept()
		if err != nil {
			select {
			case <-s.shutdownCh:
				s.wg.Wait()
				return nil
			default:
			}
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				s.acceptPaused() // a restart stopped Accept; wait for it
				continue
			}
			return err
		}
		if !peerAllowed(nc) {
			log.Printf("rejecting connection from a different uid")
			_ = nc.Close()
			continue
		}
		c := newConn(s, nc)
		c.peerPID = peerPID(nc)
		s.mu.Lock()
		s.conns[c] = struct{}{}
		s.mu.Unlock()
		s.wg.Add(1)
		go func() {
			defer s.wg.Done()
			s.handleConn(c)
		}()
	}
}

// peerAllowed checks the peer uid (getpeereid / LOCAL_PEERCRED).
func peerAllowed(nc net.Conn) bool {
	uc, ok := nc.(*net.UnixConn)
	if !ok {
		return false
	}
	raw, err := uc.SyscallConn()
	if err != nil {
		return false
	}
	allowed := false
	_ = raw.Control(func(fd uintptr) {
		cred, err := unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
		allowed = err == nil && int(cred.Uid) == os.Getuid()
	})
	return allowed
}

// Shutdown saves the sessions for the next start, SIGHUPs every pane and
// stops accepting connections.
func (s *Server) Shutdown() { s.shutdown(false) }

// shutdown is Shutdown; with discard it deletes the saved sessions instead.
func (s *Server) shutdown(discard bool) {
	s.shutdownOnce.Do(func() {
		log.Printf("shutting down")
		close(s.shutdownCh)
		s.stopSaving(discard)
		s.mu.Lock()
		panes := make([]*pane.Pane, 0, len(s.panes))
		for _, p := range s.panes {
			panes = append(panes, p)
		}
		panes = append(panes, s.takeAllClosedLocked()...)
		conns := make([]*Conn, 0, len(s.conns))
		for c := range s.conns {
			conns = append(conns, c)
		}
		ln := s.ln
		s.mu.Unlock()
		for _, p := range panes {
			p.Kill()
		}
		// Give queued replies (the shutdown "ok") a moment to go out.
		var wg sync.WaitGroup
		for _, c := range conns {
			wg.Add(1)
			go func() {
				defer wg.Done()
				c.closeGracefully()
			}()
		}
		wg.Wait()
		if ln != nil {
			_ = ln.Close()
		}
	})
}

// changed schedules a debounced `sessions` push. Never blocks.
func (s *Server) changed() {
	s.requestSave()
	select {
	case s.changeCh <- struct{}{}:
	default:
	}
}

func (s *Server) debounceLoop() {
	for {
		select {
		case <-s.changeCh:
		case <-s.shutdownCh:
			return
		}
		select {
		case <-time.After(100 * time.Millisecond):
		case <-s.shutdownCh:
			return
		}
		// Coalesce anything that arrived during the window.
		select {
		case <-s.changeCh:
		default:
		}
		msg := proto.Sessions{Type: "sessions", Sessions: s.list()}
		s.mu.Lock()
		var subs []*Conn
		for c := range s.conns {
			if c.isSubscribed() {
				subs = append(subs, c)
			}
		}
		s.mu.Unlock()
		for _, c := range subs {
			c.SendEvent(msg)
		}
	}
}

// pollLoop notices title/cwd changes that don't come from escape sequences
// (e.g. `cd` in a shell without OSC 7, or a new foreground program).
func (s *Server) pollLoop() {
	t := time.NewTicker(time.Second)
	defer t.Stop()
	for {
		select {
		case <-t.C:
		case <-s.shutdownCh:
			return
		}
		s.expireResumes(time.Now())
		s.mu.Lock()
		panes := make([]*pane.Pane, 0, len(s.panes))
		for _, p := range s.panes {
			panes = append(panes, p)
		}
		s.mu.Unlock()
		dirty := false
		for _, p := range panes {
			info := p.Info()
			key := info.Title + "\x00" + info.Cwd
			s.mu.Lock()
			prev, seen := s.titles[p.ID]
			s.titles[p.ID] = key
			s.mu.Unlock()
			if seen && prev != key {
				dirty = true
				if prevTitle, _, _ := cut0(prev); prevTitle != info.Title {
					title := info.Title
					for _, sink := range p.Sinks() {
						sink.SendEvent(proto.PaneEvent{Type: "title", PaneID: p.ID, Title: &title})
					}
				}
			}
		}
		if dirty {
			s.changed()
		}
	}
}

func cut0(s string) (string, string, bool) {
	for i := 0; i < len(s); i++ {
		if s[i] == 0 {
			return s[:i], s[i+1:], true
		}
	}
	return s, "", false
}

// ---- model ----

func newID(prefix string, taken func(string) bool) string {
	for {
		var b [2]byte
		_, _ = rand.Read(b[:])
		id := prefix + hex.EncodeToString(b[:])
		if !taken(id) {
			return id
		}
	}
}

func (s *Server) sessionByID(id string) *Session {
	for _, ss := range s.sessions {
		if ss.ID == id {
			return ss
		}
	}
	return nil
}

func (s *Server) list() []proto.Session {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]proto.Session, 0, len(s.sessions))
	for _, ss := range s.sessions {
		ps := proto.Session{ID: ss.ID, Name: ss.Name, CreatedAt: ss.CreatedAt, Panes: []proto.Pane{}}
		for _, p := range ss.Panes {
			ps.Panes = append(ps.Panes, s.paneInfoLocked(p))
		}
		for c := range s.conns {
			if c.attachedTo(ss.ID) {
				ps.Clients++
			}
		}
		out = append(out, ps)
	}
	return out
}

// findAllLines is how many match lines find_all returns per pane.
const findAllLines = 5

// findAll searches every pane's screen and scrollback for query.
func (s *Server) findAll(query string) []proto.FindPaneMatch {
	type ref struct {
		sid string
		p   *pane.Pane
	}
	s.mu.Lock()
	var panes []ref
	for _, ss := range s.sessions {
		for _, p := range ss.Panes {
			panes = append(panes, ref{ss.ID, p})
		}
	}
	s.mu.Unlock()
	out := []proto.FindPaneMatch{}
	for _, r := range panes {
		if n, lines := r.p.FindAll(query, findAllLines); n > 0 {
			out = append(out, proto.FindPaneMatch{PaneID: r.p.ID, SessionID: r.sid, Total: n, Lines: lines})
		}
	}
	return out
}

type paneSpec struct {
	cwd        string
	command    []string
	cols, rows int
}

func (s *Server) defaults(spec *paneSpec) error {
	if spec.cwd == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return err
		}
		spec.cwd = home
	}
	spec.cwd = expandHome(spec.cwd)
	if fi, err := os.Stat(spec.cwd); err != nil || !fi.IsDir() {
		return fmt.Errorf("cwd %q is not a directory", spec.cwd)
	}
	if len(spec.command) == 0 {
		shell := lookupEnv(s.cfg.Env, "SHELL")
		if shell == "" {
			shell = os.Getenv("SHELL")
		}
		if shell == "" {
			shell = "/bin/zsh"
		}
		spec.command = []string{shell, "-l"}
	}
	if spec.cols <= 0 {
		spec.cols = 80
	}
	if spec.rows <= 0 {
		spec.rows = 24
	}
	return nil
}

func expandHome(p string) string {
	if p == "~" || len(p) > 1 && p[:2] == "~/" {
		if home, err := os.UserHomeDir(); err == nil {
			return filepath.Join(home, p[1:])
		}
	}
	return p
}

// startPaneLocked spawns a new pane; caller holds s.mu.
func (s *Server) startPaneLocked(sessionID string, spec paneSpec) (*pane.Pane, error) {
	id := newID("p_", func(id string) bool { _, ok := s.panes[id]; return ok || s.closedPaneIDLocked(id) })
	return s.startPaneWithLocked(id, sessionID, spec, pane.Config{})
}

// startPaneWithLocked spawns pane id. extra carries Launch, CreatedAt and Name
// for a restored pane. Caller holds s.mu.
func (s *Server) startPaneWithLocked(id, sessionID string, spec paneSpec, extra pane.Config) (*pane.Pane, error) {
	p, err := pane.Start(pane.Config{
		ID:        id,
		SessionID: sessionID,
		Command:   spec.command,
		Cwd:       spec.cwd,
		Env:       s.paneEnv(id, sessionID, spec.cwd),
		Cols:      spec.cols,
		Rows:      spec.rows,
		Theme:     s.theme,
		Hooks: pane.Hooks{
			OnChange: s.changed,
			OnExit:   s.paneExited,
		},
		Launch:    extra.Launch,
		CreatedAt: extra.CreatedAt,
		Name:      extra.Name,
		Replay:    extra.Replay,
	})
	if err != nil {
		return nil, err
	}
	s.panes[id] = p
	// Only the listed command is logged: a resume launch argv can hold secrets.
	log.Printf("pane %s started: %v (pid %d) in %s", id, spec.command, p.PID(), spec.cwd)
	return p, nil
}

func (s *Server) newSession(name string, spec paneSpec) (*Session, error) {
	if err := s.defaults(&spec); err != nil {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if name == "" {
		name = RandomSessionName()
	}
	name = UniqueName(name, func(n string) bool {
		for _, ss := range s.sessions {
			if ss.Name == n {
				return true
			}
		}
		return false
	})
	id := newID("s_", func(id string) bool { return s.sessionByID(id) != nil || s.closedSessionIDLocked(id) })
	p, err := s.startPaneLocked(id, spec)
	if err != nil {
		return nil, err
	}
	ss := &Session{ID: id, Name: name, CreatedAt: p.CreatedAt, Panes: []*pane.Pane{p}}
	s.sessions = append(s.sessions, ss)
	sort.SliceStable(s.sessions, func(i, j int) bool { return s.sessions[i].CreatedAt.Before(s.sessions[j].CreatedAt) })
	s.changed()
	return ss, nil
}

func (s *Server) newPane(sessionID string, spec paneSpec) (*pane.Pane, error) {
	if err := s.defaults(&spec); err != nil {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	ss := s.sessionByID(sessionID)
	if ss == nil {
		return nil, fmt.Errorf("no session %q", sessionID)
	}
	p, err := s.startPaneLocked(sessionID, spec)
	if err != nil {
		return nil, err
	}
	ss.Panes = append(ss.Panes, p)
	s.changed()
	return p, nil
}

// setTheme makes t the terminal theme for new panes and recolours every
// existing one, including closed panes that can still be reopened.
func (s *Server) setTheme(t screen.Theme) {
	s.mu.Lock()
	s.theme = t
	var all []*pane.Pane
	for _, p := range s.panes {
		all = append(all, p)
	}
	for _, it := range s.closed {
		all = append(all, it.panes()...)
	}
	s.mu.Unlock()
	for _, p := range all {
		if err := p.SetTheme(t); err != nil {
			log.Printf("pane %s: theme: %v", p.ID, err)
		}
	}
}

func (s *Server) pane(id string) (*pane.Pane, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	p, ok := s.panes[id]
	if !ok {
		return nil, fmt.Errorf("no pane %q", id)
	}
	return p, nil
}

// removePaneLocked unlinks a pane (and its session if it becomes empty).
func (s *Server) removePaneLocked(p *pane.Pane) {
	delete(s.panes, p.ID)
	delete(s.titles, p.ID)
	for i, ss := range s.sessions {
		if ss.ID != p.SessionID() {
			continue
		}
		for j, q := range ss.Panes {
			if q == p {
				ss.Panes = append(ss.Panes[:j], ss.Panes[j+1:]...)
				break
			}
		}
		if len(ss.Panes) == 0 {
			s.sessions = append(s.sessions[:i], s.sessions[i+1:]...)
		}
		break
	}
}

func (s *Server) killPane(id string) error {
	s.mu.Lock()
	p, ok := s.panes[id]
	if ok {
		s.removePaneLocked(p)
		delete(s.resumes, id)
	}
	conns := s.connList()
	s.mu.Unlock()
	if !ok {
		return fmt.Errorf("no pane %q", id)
	}
	for _, c := range conns {
		c.detach(id)
	}
	p.Kill()
	log.Printf("pane %s killed", id)
	s.changed()
	return nil
}

func (s *Server) killSession(id string) error {
	s.mu.Lock()
	ss := s.sessionByID(id)
	if ss == nil {
		s.mu.Unlock()
		return fmt.Errorf("no session %q", id)
	}
	ids := make([]string, 0, len(ss.Panes))
	for _, p := range ss.Panes {
		ids = append(ids, p.ID)
	}
	s.mu.Unlock()
	for _, pid := range ids {
		_ = s.killPane(pid)
	}
	// A session with no panes left is already gone; make sure.
	s.mu.Lock()
	for i, x := range s.sessions {
		if x.ID == id {
			s.sessions = append(s.sessions[:i], s.sessions[i+1:]...)
			break
		}
	}
	s.mu.Unlock()
	s.changed()
	return nil
}

func (s *Server) connList() []*Conn {
	out := make([]*Conn, 0, len(s.conns))
	for c := range s.conns {
		out = append(out, c)
	}
	return out
}

// paneExited is the pane OnExit hook: tell attached clients and subscribers.
func (s *Server) paneExited(p *pane.Pane, code int) {
	log.Printf("pane %s exited with code %d", p.ID, code)
	ev := proto.PaneExited{Type: "pane_exited", PaneID: p.ID, ExitCode: code}
	sent := map[pane.Sink]bool{}
	for _, sink := range p.Sinks() {
		sink.SendEvent(ev)
		sent[sink] = true
	}
	s.mu.Lock()
	if s.closedPaneIDLocked(p.ID) {
		// Hidden: subscribers don't know this pane.
		s.mu.Unlock()
		return
	}
	var subs []*Conn
	for c := range s.conns {
		if c.isSubscribed() && !sent[c] {
			subs = append(subs, c)
		}
	}
	s.mu.Unlock()
	for _, c := range subs {
		c.SendEvent(ev)
	}
}

func (s *Server) status() proto.Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := proto.Status{
		Type:      "status",
		PID:       os.Getpid(),
		Version:   proto.DaemonVersion,
		StartedAt: s.startedAt,
		Socket:    s.cfg.SocketPath,
		Engine:    s.engine,
		Sessions:  len(s.sessions),
	}
	for _, p := range s.panes {
		if p.Running() {
			st.PanesRunning++
		} else {
			st.PanesExited++
		}
	}
	return st
}

func (s *Server) sessionInfo(ss *Session) proto.Session {
	for _, x := range s.list() {
		if x.ID == ss.ID {
			return x
		}
	}
	return proto.Session{ID: ss.ID, Name: ss.Name, CreatedAt: ss.CreatedAt, Panes: []proto.Pane{}}
}
