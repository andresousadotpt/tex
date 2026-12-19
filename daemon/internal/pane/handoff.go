package pane

import (
	"errors"
	"fmt"
	"os"
	"time"

	ghostty "go.mitchellh.com/libghostty"
	"golang.org/x/sys/unix"
)

// Handing a pane to the next daemon (PROTOCOL.md "Restarting texd").
//
// A restart replaces the daemon's program in place (execve, same pid), so
// every pane process stays the daemon's child and every pty stays open. The
// old program parks each pane's reader between two reads (Freeze), records
// the pane's screen as VT sequences, and leaves the pty descriptor open
// across exec. The new program rebuilds the pane from that (Adopt).

// freezeTimeout bounds each step of Freeze.
const freezeTimeout = 2 * time.Second

// HandoffState is everything the next daemon needs to take over a pane.
// Screen and Alt hold the pane's contents: never log them.
type HandoffState struct {
	// Fd is the pty master's descriptor number, open across exec.
	Fd           int       `json:"fd"`
	PID          int       `json:"pid"`
	Exited       bool      `json:"exited,omitempty"`
	ExitCode     int       `json:"exit_code,omitempty"`
	Cwd          string    `json:"cwd"` // the directory the pane started in
	Name         string    `json:"name,omitempty"`
	Title        string    `json:"title,omitempty"`   // OSC title
	OSCCwd       string    `json:"osc_cwd,omitempty"` // OSC 7 directory
	BellCount    int       `json:"bell_count,omitempty"`
	LastActivity time.Time `json:"last_activity"`
	Cols         int       `json:"cols"`
	Rows         int       `json:"rows"`
	// Screen is the primary screen with its scrollback, and Alt the
	// alternate screen when a full-screen program shows it, both as VT
	// sequences that rebuild them (modes, cursor, styles included).
	Screen []byte `json:"screen"`
	Alt    []byte `json:"alt,omitempty"`
}

type waitResult int

const (
	waitData  waitResult = iota // ptmx is readable (or can't be waited for)
	waitPause                   // Freeze asked the reader to park
	waitDone                    // the pane is closing
)

// waitReadable blocks until ptmx can be read or the wake pipe is written.
// It uses select(2) because macOS poll(2) doesn't support ptys.
func (p *Pane) waitReadable() waitResult {
	fd, wfd := p.fd, p.wakeFd
	if fd >= unix.FD_SETSIZE || wfd >= unix.FD_SETSIZE {
		return waitData // can't select; Read blocks instead, and Freeze refuses
	}
	for {
		var set unix.FdSet
		set.Set(fd)
		set.Set(wfd)
		_, err := unix.Select(max(fd, wfd)+1, &set, nil, nil, nil)
		if errors.Is(err, unix.EINTR) {
			continue
		}
		if err != nil {
			return waitData // let Read report it
		}
		if set.IsSet(wfd) {
			select {
			case <-p.done:
				return waitDone
			default:
				return waitPause
			}
		}
		return waitData
	}
}

// replay writes saved output to the terminal. Replies the terminal would
// send to the program (none are expected) are dropped.
func (p *Pane) replay(b []byte) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.replaying = true
	p.term.VTWrite(b)
	p.replaying = false
}

// Freeze parks the pane's reader between two reads, sends whatever is
// queued for the pty, and returns the pane's state, with the pty descriptor
// left open across exec. Until Thaw, the pane reads nothing. On error the
// pane is left running.
func (p *Pane) Freeze() (HandoffState, error) {
	var st HandoffState
	if p.fd >= unix.FD_SETSIZE || p.wakeFd >= unix.FD_SETSIZE {
		return st, fmt.Errorf("pane %s: descriptor %d is too high to hand over", p.ID, p.fd)
	}
	readerRunning := true
	if _, err := p.wakeW.Write([]byte{0}); err != nil {
		return st, fmt.Errorf("pane %s: %w", p.ID, err)
	}
	select {
	case <-p.parked:
	case <-p.readDone:
		readerRunning = false // the program closed the pty; nothing left to read
		p.drainWake()
	case <-time.After(freezeTimeout):
		p.drainWake()
		return st, fmt.Errorf("pane %s: reader didn't stop", p.ID)
	}
	ack := make(chan struct{})
	select {
	case p.flushReq <- ack:
		select {
		case <-ack:
		case <-time.After(freezeTimeout):
			p.thaw(readerRunning)
			return st, fmt.Errorf("pane %s: pty writes didn't finish", p.ID)
		}
	case <-time.After(freezeTimeout):
		p.thaw(readerRunning)
		return st, fmt.Errorf("pane %s: pty writer didn't answer", p.ID)
	}

	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return st, fmt.Errorf("pane %s is closed", p.ID)
	}
	screen, alt, err := p.dumpLocked(ghostty.FormatterExtrasAll&^ghostty.FormatterExtraPalette, false)
	st = HandoffState{
		Fd: p.fd, PID: p.pid, Exited: p.exited, ExitCode: p.exitCode,
		Cwd: p.cfg.Cwd, Name: p.name, Title: p.oscTitle, OSCCwd: p.oscCwd,
		BellCount: p.bellCount, LastActivity: p.lastActivity,
		Cols: p.cols, Rows: p.rows, Screen: screen, Alt: alt,
	}
	p.mu.Unlock()
	if err == nil {
		err = setCloexec(p.fd, false)
	}
	if err != nil {
		p.thaw(readerRunning)
		return HandoffState{}, fmt.Errorf("pane %s: %w", p.ID, err)
	}
	p.frozenReader = readerRunning
	return st, nil
}

// Thaw undoes Freeze after a handoff that didn't happen.
func (p *Pane) Thaw() {
	_ = setCloexec(p.fd, true)
	p.thaw(p.frozenReader)
}

func (p *Pane) thaw(readerRunning bool) {
	p.drainWake()
	if readerRunning {
		select {
		case p.resume <- struct{}{}:
		case <-p.done:
		}
	}
}

// drainWake empties the wake pipe so the reader's select blocks again.
func (p *Pane) drainWake() {
	var b [16]byte
	_ = unix.SetNonblock(p.wakeFd, true)
	for {
		if n, err := unix.Read(p.wakeFd, b[:]); n <= 0 || err != nil {
			break
		}
	}
	_ = unix.SetNonblock(p.wakeFd, false)
}

// dumpLocked formats the primary screen (with scrollback) and, if it is
// showing, the alternate screen, as VT sequences. Caller holds p.mu.
func (p *Pane) dumpLocked(extras ghostty.FormatterExtras, trim bool) (primary, alt []byte, err error) {
	f, err := ghostty.NewFormatter(p.term,
		ghostty.WithFormatterFormat(ghostty.FormatterFormatVT),
		ghostty.WithFormatterExtras(extras),
		ghostty.WithFormatterTrim(trim))
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	scr, err := p.term.ActiveScreen()
	if err != nil {
		return nil, nil, err
	}
	if scr != ghostty.ScreenAlternate {
		primary, err = f.Format()
		return primary, nil, err
	}
	if alt, err = f.Format(); err != nil {
		return nil, nil, err
	}
	// The formatter reads the active screen only, and the cursor is shared
	// by both screens: the primary screen's position is the one saved when
	// the program switched (mode 1049). Leaving with 1049 restores it, so the
	// primary screen reads as it will look when the program exits. Then the
	// alternate screen is rebuilt from a full dump.
	back := alt
	if full := ghostty.FormatterExtrasAll &^ ghostty.FormatterExtraPalette; extras != full {
		if err := f.SetExtras(full); err != nil {
			return nil, nil, err
		}
		if back, err = f.Format(); err != nil {
			return nil, nil, err
		}
	}
	// The modes are the terminal's, not a screen's, and the alternate dump
	// carries them (with the switch to the alternate screen). Left in the
	// primary dump, they would switch screens before its text.
	if err := f.SetExtras(extras &^ ghostty.FormatterExtraModes); err != nil {
		return nil, nil, err
	}
	p.replaying = true
	p.term.VTWrite([]byte("\x1b[?1049l"))
	primary, err = f.Format()
	p.term.VTWrite(back)
	p.replaying = false
	if err != nil {
		return nil, nil, err
	}
	return primary, alt, nil
}

// SavedScreen returns the pane's primary screen and scrollback as text with
// styles (no modes or cursor), for a restored pane to show above its new
// program (Config.Replay). It holds the pane's contents: never log it.
func (p *Pane) SavedScreen() []byte {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return nil
	}
	b, _, err := p.dumpLocked(ghostty.FormatterExtrasNone, true)
	if err != nil {
		return nil
	}
	// Leave the cursor where a program would expect a fresh line, and the
	// pen in its default style.
	return append(b, "\x1b[0m"...)
}

// Adopt rebuilds a pane that a previous daemon program handed over. The
// process keeps running; the pane reads its pty again.
func Adopt(cfg Config, st HandoffState) (*Pane, error) {
	cfg.Cols, cfg.Rows, cfg.Cwd, cfg.Name = st.Cols, st.Rows, st.Cwd, st.Name
	cfg.Replay = nil
	p, err := newPane(cfg)
	if err != nil {
		return nil, err
	}
	p.replay(st.Screen)
	if len(st.Alt) > 0 {
		p.replay(st.Alt)
	}
	p.mu.Lock()
	p.pid = st.PID
	p.oscTitle, p.oscCwd = st.Title, st.OSCCwd
	p.bellCount = st.BellCount
	if !st.LastActivity.IsZero() {
		p.lastActivity = st.LastActivity
	}
	p.exited, p.exitCode = st.Exited, st.ExitCode
	p.mu.Unlock()

	if err := setCloexec(st.Fd, true); err != nil {
		p.freeNative()
		return nil, fmt.Errorf("pane %s: descriptor %d: %w", cfg.ID, st.Fd, err)
	}
	ptmx := os.NewFile(uintptr(st.Fd), "/dev/ptmx")
	if !st.Exited {
		p.wait = adoptWait(st.PID)
	}
	if err := p.run(ptmx); err != nil {
		_ = ptmx.Close()
		p.freeNative()
		return nil, err
	}
	return p, nil
}

// adoptWait waits for an adopted pane's process, which is still this
// program's child. A variable so tests can stand in for it.
var adoptWait = func(pid int) func() int {
	return func() int {
		proc, err := os.FindProcess(pid)
		if err != nil {
			return -1
		}
		ps, err := proc.Wait()
		if err != nil {
			// The previous program reaped it in the moment before exec.
			return -1
		}
		return exitCode(ps)
	}
}

func setCloexec(fd int, on bool) error {
	flags, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0)
	if err != nil {
		return err
	}
	if on {
		flags |= unix.FD_CLOEXEC
	} else {
		flags &^= unix.FD_CLOEXEC
	}
	_, err = unix.FcntlInt(uintptr(fd), unix.F_SETFD, flags)
	return err
}
