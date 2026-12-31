// Package pane owns one pty + child process + libghostty terminal, and turns
// terminal changes into coalesced screen frames for attached clients.
package pane

import (
	"errors"
	"fmt"
	"log"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"

	"github.com/creack/pty"
	ghostty "go.mitchellh.com/libghostty"

	"tex/internal/proto"
	"tex/internal/screen"
)

// FrameInterval is the minimum time between two screen frames of a pane.
const FrameInterval = 16 * time.Millisecond

// resyncDelay is how soon a pane retries a full frame for a client whose
// queue was full.
const resyncDelay = 50 * time.Millisecond

// Cell pixel size reported to programs (TIOCGWINSZ / XTWINOPS). Clients don't
// tell us their real metrics in v1, so use a plausible constant.
const cellW, cellH = 8, 16

// Sink receives a pane's output. Implementations must never block: return
// false when the message could not be queued.
type Sink interface {
	SendScreen(f *screen.Frame) bool
	SendEvent(v any) bool
}

// Hooks notify the owner about changes. They must not block or call back
// into the pane synchronously.
type Hooks struct {
	// OnChange fires when anything in the pane's listing changes.
	OnChange func()
	// OnExit fires once, from the pane's own goroutine, after the process
	// exited and its final output was processed.
	OnExit func(p *Pane, code int)
}

// Config describes a pane to start.
type Config struct {
	ID, SessionID   string
	Command         []string
	Cwd             string
	Env             []string
	Cols, Rows      int
	Theme           screen.Theme
	ScrollbackLines uint
	Hooks           Hooks
	// Launch, when set, is the argv actually started; Command is still what the
	// pane lists. A restored pane uses it to resume an agent first.
	Launch []string
	// CreatedAt and Name restore a saved pane; zero values mean now and none.
	CreatedAt time.Time
	Name      string
	// Replay is terminal output (a saved screen, see SavedScreen) written to
	// the terminal before the program starts, so a restored pane shows what
	// it showed before.
	Replay []byte
}

type sub struct {
	needFull bool
	gen      uint64
}

// Pane is a running (or exited) program in a pty.
type Pane struct {
	ID        string
	Command   []string
	CreatedAt time.Time

	cfg   Config
	theme screen.Theme
	ptmx  *os.File
	fd    int // ptmx's descriptor, for select and for a handoff
	pid   int
	// wait blocks until the process exits and returns its exit code; nil
	// for a pane adopted after its process had already exited.
	wait func() int

	// The reader waits for the pty with select(2) on ptmx and wakeR, so a
	// handoff can park it between reads (see Freeze). Closing wakeW (Close)
	// wakes it for good.
	wakeR, wakeW *os.File
	wakeFd       int
	parked       chan struct{}
	resume       chan struct{}
	flushReq     chan chan struct{}
	frozenReader bool // Freeze parked a running reader

	mu           sync.Mutex // guards everything below plus the native handles
	closed       bool
	replaying    bool // writing saved output: drop the terminal's replies
	term         *ghostty.Terminal
	rd           *screen.Reader
	enc          *ghostty.KeyEncoder
	search       *ghostty.Search // non-nil while find is active
	findQuery    string
	oscTitle     string
	name         string // user-given name (rename_pane); "" = none
	sessionID    string // session it is listed in; guarded by mu (see SessionID)
	oscCwd       string
	bellCount    int
	cols, rows   int
	lastActivity time.Time
	exited       bool
	exitCode     int

	subMu sync.Mutex
	subs  map[Sink]*sub
	gen   uint64

	writeCh   chan []byte
	kick      chan struct{}
	done      chan struct{}
	readDone  chan struct{}
	closeOnce sync.Once

	// Coalescer-only state.
	lastCursor proto.Cursor
	lastScroll proto.Scrollback
}

// Start spawns cfg.Command in a new pty.
func Start(cfg Config) (*Pane, error) {
	p, err := newPane(cfg)
	if err != nil {
		return nil, err
	}
	if len(cfg.Replay) > 0 {
		p.replay(cfg.Replay)
		p.replay([]byte("\r\n")) // the program starts on a fresh line below
	}
	cfg = p.cfg

	argv := cfg.Command
	if len(cfg.Launch) > 0 {
		argv = cfg.Launch
	}
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Dir = cfg.Cwd
	cmd.Env = cfg.Env
	ptmx, err := pty.StartWithSize(cmd, &pty.Winsize{
		Cols: uint16(cfg.Cols), Rows: uint16(cfg.Rows),
		X: uint16(cfg.Cols * cellW), Y: uint16(cfg.Rows * cellH),
	})
	if err != nil {
		p.freeNative()
		return nil, fmt.Errorf("pane: start %q: %w", argv[0], err)
	}
	p.pid = cmd.Process.Pid
	p.wait = func() int {
		_ = cmd.Wait()
		return exitCode(cmd.ProcessState)
	}
	if err := p.run(ptmx); err != nil {
		_ = syscall.Kill(-p.pid, syscall.SIGHUP)
		_ = ptmx.Close()
		p.freeNative()
		go func() { _ = cmd.Wait() }()
		return nil, err
	}
	return p, nil
}

// exitCode is a process's exit code, or 128+signal if a signal ended it.
func exitCode(st *os.ProcessState) int {
	if st == nil {
		return -1
	}
	if ws, ok := st.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal())
	}
	return st.ExitCode()
}

// newPane sets up everything but the pty and the process.
func newPane(cfg Config) (*Pane, error) {
	if len(cfg.Command) == 0 {
		return nil, errors.New("pane: empty command")
	}
	if cfg.Cols <= 0 {
		cfg.Cols = 80
	}
	if cfg.Rows <= 0 {
		cfg.Rows = 24
	}
	if cfg.ScrollbackLines == 0 {
		cfg.ScrollbackLines = 10000
	}
	p := &Pane{
		ID:           cfg.ID,
		sessionID:    cfg.SessionID,
		Command:      append([]string(nil), cfg.Command...),
		CreatedAt:    time.Now().UTC(),
		name:         cfg.Name,
		cfg:          cfg,
		theme:        cfg.Theme,
		cols:         cfg.Cols,
		rows:         cfg.Rows,
		lastActivity: time.Now().UTC(),
		subs:         map[Sink]*sub{},
		writeCh:      make(chan []byte, 1024),
		kick:         make(chan struct{}, 1),
		done:         make(chan struct{}),
		readDone:     make(chan struct{}),
		parked:       make(chan struct{}),
		resume:       make(chan struct{}),
		flushReq:     make(chan chan struct{}),
	}

	term, err := ghostty.NewTerminal(
		ghostty.WithSize(uint16(cfg.Cols), uint16(cfg.Rows)),
		ghostty.WithMaxScrollbackLines(cfg.ScrollbackLines),
		ghostty.WithWritePty(p.onWritePty),
		ghostty.WithBell(p.onBell),
		ghostty.WithTitleChanged(p.onTitle),
		ghostty.WithPwdChanged(p.onPwd),
	)
	if err != nil {
		return nil, fmt.Errorf("pane: terminal: %w", err)
	}
	if err := cfg.Theme.Apply(term); err != nil {
		term.Close()
		return nil, fmt.Errorf("pane: theme: %w", err)
	}
	_ = term.Resize(uint16(cfg.Cols), uint16(cfg.Rows), cellW, cellH)
	rd, err := screen.NewReader()
	if err != nil {
		term.Close()
		return nil, err
	}
	enc, err := ghostty.NewKeyEncoder()
	if err != nil {
		term.Close()
		rd.Close()
		return nil, err
	}
	p.term, p.rd, p.enc = term, rd, enc
	if !cfg.CreatedAt.IsZero() {
		p.CreatedAt = cfg.CreatedAt
	}

	return p, nil
}

// run takes over ptmx and starts the pane's goroutines.
func (p *Pane) run(ptmx *os.File) error {
	r, w, err := os.Pipe()
	if err != nil {
		return fmt.Errorf("pane: wake pipe: %w", err)
	}
	p.ptmx, p.wakeR, p.wakeW = ptmx, r, w
	p.fd = int(ptmx.Fd())
	p.wakeFd = int(r.Fd())
	go p.readLoop()
	go p.writeLoop()
	go p.coalesceLoop()
	if p.wait != nil {
		go p.waitLoop()
	}
	return nil
}

func (p *Pane) freeNative() {
	if p.search != nil {
		p.search.Close()
		p.search = nil
	}
	p.enc.Close()
	p.rd.Close()
	p.term.Close()
}

// ---- goroutines ----

func (p *Pane) readLoop() {
	defer close(p.readDone)
	buf := make([]byte, 64*1024)
	for {
		switch p.waitReadable() {
		case waitDone:
			return
		case waitPause:
			select {
			case p.parked <- struct{}{}:
			case <-p.done:
				return
			}
			select {
			case <-p.resume:
			case <-p.done:
				return
			}
			continue
		}
		n, err := p.ptmx.Read(buf)
		if n > 0 {
			p.mu.Lock()
			if p.closed {
				p.mu.Unlock()
				return
			}
			p.term.VTWrite(buf[:n])
			p.lastActivity = time.Now().UTC()
			p.mu.Unlock()
			p.kickNow()
		}
		if err != nil {
			return
		}
	}
}

func (p *Pane) writeLoop() {
	for {
		select {
		case b := <-p.writeCh:
			p.writePty(b)
		case ack := <-p.flushReq:
			for drained := false; !drained; {
				select {
				case b := <-p.writeCh:
					p.writePty(b)
				default:
					drained = true
				}
			}
			close(ack)
		case <-p.done:
			return
		}
	}
}

func (p *Pane) writePty(b []byte) {
	if _, err := p.ptmx.Write(b); err != nil && !errors.Is(err, os.ErrClosed) {
		log.Printf("pane %s: write: %v", p.ID, err)
	}
}

func (p *Pane) waitLoop() {
	code := p.wait()
	// Let the reader drain whatever the program printed last. A background
	// process can keep the slave open, so don't wait forever.
	select {
	case <-p.readDone:
	case <-time.After(500 * time.Millisecond):
	case <-p.done:
	}
	p.mu.Lock()
	p.exited = true
	p.exitCode = code
	p.mu.Unlock()
	p.kickNow()
	if p.cfg.Hooks.OnChange != nil {
		p.cfg.Hooks.OnChange()
	}
	if p.cfg.Hooks.OnExit != nil {
		p.cfg.Hooks.OnExit(p, code)
	}
}

func (p *Pane) kickNow() {
	select {
	case p.kick <- struct{}{}:
	default:
	}
}

func (p *Pane) coalesceLoop() {
	var last time.Time
	for {
		select {
		case <-p.kick:
		case <-p.done:
			return
		}
		if d := FrameInterval - time.Since(last); d > 0 {
			t := time.NewTimer(d)
			select {
			case <-t.C:
			case <-p.done:
				t.Stop()
				return
			}
		}
		last = time.Now()
		p.flush()
	}
}

type target struct {
	sink Sink
	full bool
	gen  uint64
}

// flush reads the render state once and sends full or partial frames to
// every attached sink.
func (p *Pane) flush() {
	p.subMu.Lock()
	targets := make([]target, 0, len(p.subs))
	anyFull := false
	for s, st := range p.subs {
		targets = append(targets, target{s, st.needFull, st.gen})
		anyFull = anyFull || st.needFull
	}
	p.subMu.Unlock()
	if len(targets) == 0 {
		return
	}

	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	snap, err := p.rd.Read(p.term, anyFull, p.theme)
	var sb ghostty.Scrollbar
	var find *proto.Find
	if err == nil {
		sb, _ = p.term.Scrollbar()
		find = p.findStateLocked()
	}
	p.mu.Unlock()
	if err != nil {
		log.Printf("pane %s: render: %v", p.ID, err)
		return
	}

	sbk := scrollbackOf(sb)
	var full, partial *screen.Frame
	if anyFull || snap.AllRows {
		full = snap.Frame(p.ID, sbk, true)
	}
	if snap.AllRows {
		partial = full // globally dirty: everyone gets the whole screen
	} else if f := snap.Frame(p.ID, sbk, false); len(f.Lines) > 0 || f.Cursor != p.lastCursor || f.Scrollback != p.lastScroll {
		partial = f
	}
	for _, f := range []*screen.Frame{full, partial} {
		if f != nil {
			f.Find = find
		}
	}
	cur := snap.Frame(p.ID, sbk, false)
	p.lastCursor, p.lastScroll = cur.Cursor, cur.Scrollback

	type result struct {
		t  target
		ok bool
	}
	results := make([]result, 0, len(targets))
	for _, t := range targets {
		f := partial
		if t.full {
			f = full
		}
		if f == nil {
			continue
		}
		results = append(results, result{t, t.sink.SendScreen(f)})
	}

	retry := false
	p.subMu.Lock()
	for _, r := range results {
		st, ok := p.subs[r.t.sink]
		if !ok {
			continue
		}
		switch {
		case !r.ok:
			st.needFull = true
			retry = true
		case r.t.full && st.gen == r.t.gen:
			st.needFull = false
		}
		if st.needFull {
			retry = true
		}
	}
	p.subMu.Unlock()
	if retry {
		time.AfterFunc(resyncDelay, p.kickNow)
	}
}

func scrollbackOf(sb ghostty.Scrollbar) proto.Scrollback {
	total := int(sb.Total) - int(sb.Len)
	if total < 0 {
		total = 0
	}
	off := int(sb.Total) - int(sb.Offset) - int(sb.Len)
	if off < 0 {
		off = 0
	}
	return proto.Scrollback{Offset: off, Total: total}
}

// ---- terminal effects (run inside VTWrite, p.mu held) ----

func (p *Pane) onWritePty(_ *ghostty.Terminal, data []byte) {
	if p.replaying {
		return
	}
	b := append([]byte(nil), data...)
	select {
	case p.writeCh <- b:
	default:
		log.Printf("pane %s: dropped %d-byte terminal reply (pty write queue full)", p.ID, len(b))
	}
}

func (p *Pane) onBell(_ *ghostty.Terminal) {
	p.bellCount++
	n := p.bellCount
	p.broadcast(proto.PaneEvent{Type: "bell", PaneID: p.ID, BellCount: &n})
	p.changed()
}

func (p *Pane) onTitle(t *ghostty.Terminal) {
	title, err := t.Title()
	if err != nil {
		return
	}
	p.oscTitle = title
	shown := title
	if shown == "" {
		shown = p.defaultTitleLocked()
	}
	p.broadcast(proto.PaneEvent{Type: "title", PaneID: p.ID, Title: &shown})
	p.changed()
}

func (p *Pane) onPwd(t *ghostty.Terminal) {
	raw, err := t.Pwd()
	if err != nil {
		return
	}
	cwd := parseOSC7(raw)
	if cwd == "" || cwd == p.oscCwd {
		return
	}
	p.oscCwd = cwd
	p.broadcast(proto.PaneEvent{Type: "cwd", PaneID: p.ID, Cwd: &cwd})
	p.changed()
}

// parseOSC7 accepts "file://host/path" (percent-encoded) or a bare path.
func parseOSC7(raw string) string {
	if strings.HasPrefix(raw, "file://") || strings.HasPrefix(raw, "kitty-shell-cwd://") {
		if u, err := url.Parse(raw); err == nil && u.Path != "" {
			return u.Path
		}
		return ""
	}
	if strings.HasPrefix(raw, "/") {
		return raw
	}
	return ""
}

func (p *Pane) changed() {
	if p.cfg.Hooks.OnChange != nil {
		p.cfg.Hooks.OnChange()
	}
}

func (p *Pane) broadcast(v any) {
	p.subMu.Lock()
	defer p.subMu.Unlock()
	for s := range p.subs {
		s.SendEvent(v)
	}
}

// ---- client operations ----

// Attach subscribes s; it receives a full frame next, then live updates.
func (p *Pane) Attach(s Sink) {
	p.subMu.Lock()
	p.gen++
	p.subs[s] = &sub{needFull: true, gen: p.gen}
	p.subMu.Unlock()
	p.kickNow()
}

// Detach unsubscribes s.
func (p *Pane) Detach(s Sink) {
	p.subMu.Lock()
	delete(p.subs, s)
	p.subMu.Unlock()
}

// Attached reports whether s is attached.
func (p *Pane) Attached(s Sink) bool {
	p.subMu.Lock()
	defer p.subMu.Unlock()
	_, ok := p.subs[s]
	return ok
}

// SinkCount returns the number of attached sinks.
func (p *Pane) Sinks() []Sink {
	p.subMu.Lock()
	defer p.subMu.Unlock()
	out := make([]Sink, 0, len(p.subs))
	for s := range p.subs {
		out = append(out, s)
	}
	return out
}

// markAllFull makes every sink receive a full frame next.
func (p *Pane) markAllFull() {
	p.subMu.Lock()
	p.gen++
	for _, st := range p.subs {
		st.needFull = true
		st.gen = p.gen
	}
	p.subMu.Unlock()
	p.kickNow()
}

// write queues bytes for the pty, blocking if the queue is full.
func (p *Pane) write(b []byte) {
	if len(b) == 0 {
		return
	}
	select {
	case p.writeCh <- b:
	case <-p.done:
	}
}

// snapToBottom returns the viewport to the active area (typing while
// scrolled back should show what you type). Caller must not hold p.mu.
func (p *Pane) snapToBottom() {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	active, err := p.term.ViewportActive()
	moved := false
	if err == nil && !active {
		moved = p.term.ScrollViewportBottom() == nil
	}
	p.mu.Unlock()
	if moved {
		p.markAllFull()
	}
}

// Input writes raw bytes to the pty.
func (p *Pane) Input(data []byte) {
	if p.isExited() {
		return
	}
	p.snapToBottom()
	p.write(append([]byte(nil), data...))
}

// Key encodes a key event with libghostty's encoder using the terminal's
// current modes and writes the result. Falls back to text.
func (p *Pane) Key(code string, mods []string, text, action string) {
	if p.isExited() {
		return
	}
	key, known := ParseKey(code)
	act := ParseAction(action)
	var out []byte
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	if known {
		out = p.encodeLocked(key, ParseMods(mods), text, act, unshiftedCodepoint(code))
	}
	p.mu.Unlock()
	if out == nil && text != "" && act != ghostty.KeyActionRelease {
		out = []byte(text)
	}
	if len(out) > 0 {
		if act != ghostty.KeyActionRelease {
			p.snapToBottom()
		}
		p.write(out)
	}
}

func (p *Pane) encodeLocked(key ghostty.Key, mods ghostty.Mods, text string, act ghostty.KeyAction, unshifted rune) []byte {
	if err := p.enc.SetFromTerminal(p.term); err != nil {
		return nil
	}
	ev, err := ghostty.NewKeyEvent()
	if err != nil {
		return nil
	}
	defer ev.Close()
	_ = ev.SetAction(act)
	_ = ev.SetKey(key)
	_ = ev.SetMods(mods)
	// Control/alt combinations carry no useful text; the encoder derives the
	// bytes from key + mods.
	if mods&(ghostty.ModCtrl|ghostty.ModSuper) != 0 && len(text) == 1 && text[0] < 0x20 {
		text = ""
	}
	_ = ev.SetUTF8(text)
	if text != "" {
		// Shift and option already did their work by typing text. Without this the
		// kitty protocol reports ⇧; as "shift + ;" instead of ":".
		_ = ev.SetConsumedMods(mods & (ghostty.ModShift | ghostty.ModAlt))
	}
	if unshifted != 0 {
		_ = ev.SetUnshiftedCodepoint(unshifted)
	}
	out, err := p.enc.Encode(ev)
	if err != nil {
		return nil
	}
	if legacy, ok := modifyOtherKeysFallback(out); ok && !p.extendedKeysLocked() {
		return legacy
	}
	return out
}

// extendedKeysLocked reports whether the program asked for extended key reports
// (xterm modifyOtherKeys state 2 or any kitty keyboard flag).
func (p *Pane) extendedKeysLocked() bool {
	if on, err := p.term.ModifyOtherKeysState2(); err == nil && on {
		return true
	}
	if f, err := p.term.KittyKeyboardFlags(); err == nil && f != 0 {
		return true
	}
	return false
}

// modifyOtherKeysFallback turns `CSI 27 ; mods ; code ~` into the bytes a legacy
// terminal sends for that key: the code point itself, ESC-prefixed when alt is held.
// libghostty emits that form for ⇧↵, ⌃↵, ⇧⎋… even when the program never enabled
// modifyOtherKeys, and shells then print its tail (";2;13~").
func modifyOtherKeysFallback(b []byte) ([]byte, bool) {
	s := string(b)
	if !strings.HasPrefix(s, "\x1b[27;") || !strings.HasSuffix(s, "~") {
		return nil, false
	}
	parts := strings.Split(s[len("\x1b[27;"):len(s)-1], ";")
	if len(parts) != 2 {
		return nil, false
	}
	mods, err1 := strconv.Atoi(parts[0])
	code, err2 := strconv.Atoi(parts[1])
	if err1 != nil || err2 != nil || mods < 1 || code <= 0 || code > unicode.MaxRune {
		return nil, false
	}
	out := string(rune(code))
	if (mods-1)&2 != 0 { // xterm modifier parameter: 1 + shift(1) + alt(2) + ctrl(4) + …
		out = "\x1b" + out
	}
	return []byte(out), true
}

// Paste writes text, wrapped in bracketed-paste markers if the program
// enabled them (newlines become CR otherwise).
func (p *Pane) Paste(text string) {
	if p.isExited() || text == "" {
		return
	}
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	bracketed, _ := p.term.Mode(ghostty.ModeBracketedPaste)
	p.mu.Unlock()
	out, err := ghostty.PasteEncode([]byte(text), bracketed)
	if err != nil {
		log.Printf("pane %s: paste encode: %v", p.ID, err)
		return
	}
	p.snapToBottom()
	p.write(out)
}

// Resize changes the pty window size and the terminal grid.
func (p *Pane) Resize(cols, rows int) error {
	if cols <= 0 || rows <= 0 || cols > 4096 || rows > 4096 {
		return fmt.Errorf("invalid size %dx%d", cols, rows)
	}
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return errors.New("pane closed")
	}
	if cols != p.cols || rows != p.rows {
		if err := p.term.Resize(uint16(cols), uint16(rows), cellW, cellH); err != nil {
			p.mu.Unlock()
			return err
		}
		if !p.exited {
			_ = pty.Setsize(p.ptmx, &pty.Winsize{
				Cols: uint16(cols), Rows: uint16(rows),
				X: uint16(cols * cellW), Y: uint16(rows * cellH),
			})
		}
		p.cols, p.rows = cols, rows
	}
	p.mu.Unlock()
	p.markAllFull()
	p.changed()
	return nil
}

// SetTheme recolours the terminal (default colours and palette 0–15) and redraws it.
func (p *Pane) SetTheme(t screen.Theme) error {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return nil
	}
	err := t.Apply(p.term)
	if err == nil {
		p.theme = t
	}
	p.mu.Unlock()
	p.markAllFull()
	return err
}

// Scroll moves the viewport: to "top" or "bottom", by prompts (OSC 133 marks;
// negative = earlier), or by lines (negative = up into scrollback, 0 = bottom).
func (p *Pane) Scroll(lines int, to string, prompts int) {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	switch {
	case to == "top":
		_ = p.term.ScrollViewportTop()
	case to == "bottom":
		_ = p.term.ScrollViewportBottom()
	case prompts != 0:
		_ = p.term.ScrollViewportPrompt(prompts)
	case lines == 0:
		_ = p.term.ScrollViewportBottom()
	default:
		_ = p.term.ScrollViewportDelta(lines)
	}
	p.mu.Unlock()
	p.markAllFull()
}

// Kill sends SIGHUP to the process group and releases the pane.
func (p *Pane) Kill() {
	if !p.isExited() && p.pid > 0 {
		_ = syscall.Kill(-p.pid, syscall.SIGHUP)
		_ = syscall.Kill(p.pid, syscall.SIGHUP)
	}
	p.Close()
}

// Close releases the pty and terminal. Safe to call more than once.
func (p *Pane) Close() {
	p.closeOnce.Do(func() {
		close(p.done)
		_ = p.wakeW.Close() // wakes a reader waiting in select
		_ = p.ptmx.Close()
		go func() {
			<-p.readDone
			_ = p.wakeR.Close()
		}()
		p.mu.Lock()
		p.closed = true
		p.freeNative()
		p.mu.Unlock()
		p.subMu.Lock()
		p.subs = map[Sink]*sub{}
		p.subMu.Unlock()
	})
}

func (p *Pane) isExited() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.exited || p.closed
}

// Running reports whether the process is still alive.
func (p *Pane) Running() bool { return !p.isExited() }

// PID returns the child's pid.
func (p *Pane) PID() int { return p.pid }

// ---- listing ----

// SetName sets the user-given name; "" clears it.
// SessionID is the session the pane is listed in. It changes when the pane is
// moved to another session (move_panes); the program keeps the TEX_SESSION it
// started with.
func (p *Pane) SessionID() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.sessionID
}

// SetSessionID records that the pane now belongs to session id.
func (p *Pane) SetSessionID(id string) {
	p.mu.Lock()
	p.sessionID = id
	p.mu.Unlock()
}

func (p *Pane) SetName(name string) {
	p.mu.Lock()
	p.name = name
	p.mu.Unlock()
}

// Info returns the protocol Pane object.
func (p *Pane) Info() proto.Pane {
	p.mu.Lock()
	defer p.mu.Unlock()
	cwd := p.cwdLocked()
	title := p.oscTitle
	if title == "" {
		title = p.defaultTitleLocked()
	}
	info := proto.Pane{
		ID:           p.ID,
		SessionID:    p.sessionID,
		Title:        title,
		Name:         p.name,
		Cwd:          cwd,
		Command:      p.Command,
		PID:          p.pid,
		Status:       proto.StatusRunning,
		BellCount:    p.bellCount,
		Cols:         p.cols,
		Rows:         p.rows,
		CreatedAt:    p.CreatedAt,
		LastActivity: p.lastActivity,
	}
	if p.exited || p.closed {
		info.Status = proto.StatusExited
		code := p.exitCode
		info.ExitCode = &code
	}
	return info
}

func (p *Pane) procPidLocked() int {
	if p.exited || p.closed {
		return 0
	}
	if pg := foregroundPgrp(p.ptmx); pg > 0 {
		return pg
	}
	return p.pid
}

func (p *Pane) cwdLocked() string {
	if p.oscCwd != "" {
		return p.oscCwd
	}
	if pid := p.procPidLocked(); pid > 0 {
		if c := processCwd(pid); c != "" {
			return c
		}
		if c := processCwd(p.pid); c != "" {
			return c
		}
	}
	return p.cfg.Cwd
}

func (p *Pane) defaultTitleLocked() string {
	name := ""
	if pid := p.procPidLocked(); pid > 0 {
		name = processName(pid)
	}
	if name == "" {
		name = strings.TrimPrefix(filepath.Base(p.Command[0]), "-")
	}
	return name + " " + Tildify(p.cwdLocked())
}

// Tildify replaces the home directory prefix with "~".
func Tildify(path string) string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return path
	}
	if path == home {
		return "~"
	}
	if strings.HasPrefix(path, home+"/") {
		return "~" + path[len(home):]
	}
	return path
}
