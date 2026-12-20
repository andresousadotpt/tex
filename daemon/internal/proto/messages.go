package proto

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"
)

// Version is the protocol version spoken by this build.
const Version = 1

// DaemonVersion is the release version, overridable with -ldflags -X.
var DaemonVersion = "0.1.0-dev"

// Request is the union of every client → daemon message. Fields that a given
// type does not use are simply absent on the wire.
type Request struct {
	Type    string `json:"type"`
	ID      *int64 `json:"id,omitempty"`
	Version int    `json:"version,omitempty"`
	Client  string `json:"client,omitempty"`

	SessionID string   `json:"session_id,omitempty"`
	PaneID    string   `json:"pane_id,omitempty"`
	Name      string   `json:"name,omitempty"`
	Cwd       string   `json:"cwd,omitempty"`
	Command   []string `json:"command,omitempty"`
	Cols      int      `json:"cols,omitempty"`
	Rows      int      `json:"rows,omitempty"`

	Data   []byte   `json:"data,omitempty"` // base64 on the wire
	Key    string   `json:"key,omitempty"`
	Mods   []string `json:"mods,omitempty"`
	Text   string   `json:"text,omitempty"`
	Action string   `json:"action,omitempty"`
	Lines  int      `json:"lines,omitempty"`

	// scroll: To is "top" or "bottom"; Prompts moves by shell prompts (OSC 133).
	To      string `json:"to,omitempty"`
	Prompts int    `json:"prompts,omitempty"`
	// scroll: Wheel marks Lines as coming from a mouse wheel, so the program may
	// get them instead of the viewport; X/Y is the cell under the pointer.
	Wheel bool `json:"wheel,omitempty"`
	X     int  `json:"x,omitempty"`
	Y     int  `json:"y,omitempty"`
	// find: Query is the text to find ("" ends find); Step is "next" or "previous".
	Query string `json:"query,omitempty"`
	Step  string `json:"step,omitempty"`
	// find: Index (1-based, newest first) selects that match instead of stepping.
	Index int `json:"index,omitempty"`
	// set_theme: the terminal colours to use from now on.
	Theme *ThemeColors `json:"theme,omitempty"`
	// agent_report: the agent ("claude") and its own session id. The pane is
	// PaneID and the agent's project directory is Cwd.
	Agent          string `json:"agent,omitempty"`
	AgentSessionID string `json:"agent_session_id,omitempty"`
	// shutdown: delete the saved sessions instead of keeping them for the next start.
	Discard bool `json:"discard,omitempty"`
	// restart: the tex binary to run as the daemon from now on (absolute
	// path; "" = the daemon's own executable).
	Binary string `json:"binary,omitempty"`
	// move_panes: the panes to move, in their new order, and the pane they go
	// just before ("" = the end of the session).
	PaneIDs      []string `json:"pane_ids,omitempty"`
	BeforePaneID string   `json:"before_pane_id,omitempty"`
}

// ThemeColors is the terminal theme a client sends with set_theme.
type ThemeColors struct {
	Fg      string   `json:"fg"`
	Bg      string   `json:"bg"`
	Cursor  string   `json:"cursor"`
	Palette []string `json:"palette"` // exactly 16 "#RRGGBB" entries, ANSI 0–15
}

// Pane mirrors the Pane object in PROTOCOL.md.
type Pane struct {
	ID           string    `json:"id"`
	SessionID    string    `json:"session_id"`
	Title        string    `json:"title"`
	Name         string    `json:"name,omitempty"` // set by rename_pane; clients show it instead of Title
	Cwd          string    `json:"cwd"`
	Command      []string  `json:"command"`
	PID          int       `json:"pid"`
	Status       string    `json:"status"`
	ExitCode     *int      `json:"exit_code"`
	BellCount    int       `json:"bell_count"`
	Cols         int       `json:"cols"`
	Rows         int       `json:"rows"`
	CreatedAt    time.Time `json:"created_at"`
	LastActivity time.Time `json:"last_activity"`
	// Resume is set when a restart of the daemon would start an agent again
	// in this pane. It never holds the command, which can hold secrets.
	Resume *PaneResume `json:"resume,omitempty"`
}

// PaneResume names the agent a restart resumes in a pane.
type PaneResume struct {
	Agent      string    `json:"agent"`
	ReportedAt time.Time `json:"reported_at"`
}

// Session mirrors the Session object in PROTOCOL.md.
type Session struct {
	ID        string    `json:"id"`
	Name      string    `json:"name"`
	CreatedAt time.Time `json:"created_at"`
	Clients   int       `json:"clients"`
	Panes     []Pane    `json:"panes"`
}

// Pane status values.
const (
	StatusRunning = "running"
	StatusExited  = "exited"
)

// HelloOK is the handshake reply.
type HelloOK struct {
	Type          string    `json:"type"`
	Re            *int64    `json:"re,omitempty"`
	Version       int       `json:"version"`
	PID           int       `json:"pid"`
	StartedAt     time.Time `json:"started_at"`
	Engine        string    `json:"engine"`
	DaemonVersion string    `json:"daemon_version"`
}

// Status is the reply to `status`.
type Status struct {
	Type         string    `json:"type"`
	Re           *int64    `json:"re,omitempty"`
	PID          int       `json:"pid"`
	Version      string    `json:"version"`
	StartedAt    time.Time `json:"started_at"`
	Socket       string    `json:"socket"`
	Engine       string    `json:"engine"`
	PanesRunning int       `json:"panes_running"`
	PanesExited  int       `json:"panes_exited"`
	Sessions     int       `json:"sessions"`
}

// Sessions is both the reply to `list` and the pushed `sessions` event.
type Sessions struct {
	Type     string    `json:"type"`
	Re       *int64    `json:"re,omitempty"`
	Sessions []Session `json:"sessions"`
}

// SessionCreated is the reply to `new_session`.
type SessionCreated struct {
	Type    string  `json:"type"`
	Re      *int64  `json:"re,omitempty"`
	Session Session `json:"session"`
}

// PaneCreated is the reply to `new_pane`.
type PaneCreated struct {
	Type string `json:"type"`
	Re   *int64 `json:"re,omitempty"`
	Pane Pane   `json:"pane"`
}

// OK is the generic success reply.
type OK struct {
	Type string `json:"type"`
	Re   *int64 `json:"re,omitempty"`
}

// Error is the generic failure reply.
type Error struct {
	Type    string `json:"type"`
	Re      *int64 `json:"re,omitempty"`
	Message string `json:"message"`
}

// PaneEvent covers the small per-pane events: title, bell, pane_exited, cwd.
type PaneEvent struct {
	Type      string  `json:"type"`
	PaneID    string  `json:"pane_id"`
	Title     *string `json:"title,omitempty"`
	BellCount *int    `json:"bell_count,omitempty"`
	ExitCode  *int    `json:"exit_code,omitempty"`
	Cwd       *string `json:"cwd,omitempty"`
}

// PaneExited is the pane_exited event. exit_code is always present.
type PaneExited struct {
	Type     string `json:"type"`
	PaneID   string `json:"pane_id"`
	ExitCode int    `json:"exit_code"`
}

// Screen is the `screen` event.
type Screen struct {
	Type       string                `json:"type"`
	PaneID     string                `json:"pane_id"`
	Full       bool                  `json:"full"`
	Cols       int                   `json:"cols"`
	Rows       int                   `json:"rows"`
	Colors     Colors                `json:"colors"`
	Cursor     Cursor                `json:"cursor"`
	Scrollback Scrollback            `json:"scrollback"`
	Styles     map[string]StyleAttrs `json:"styles"`
	Lines      []Line                `json:"lines"`
	Find       *Find                 `json:"find,omitempty"`
}

// Find is the pane's find state, present in every screen event while find is active.
// Selected is 1-based (0 = no match selected); Matches are the visible matches as
// viewport row segments.
type Find struct {
	Query    string      `json:"query"`
	Total    int         `json:"total"`
	Selected int         `json:"selected"`
	Matches  []FindMatch `json:"matches"`
}

// FindResults is the reply to find_all: every pane with at least one match, in
// session and pane order.
type FindResults struct {
	Type    string          `json:"type"`
	Re      *int64          `json:"re,omitempty"`
	Query   string          `json:"query"`
	Results []FindPaneMatch `json:"results"`
}

// FindPaneMatch is one pane's matches: the total and the lines of its newest few.
type FindPaneMatch struct {
	PaneID    string     `json:"pane_id"`
	SessionID string     `json:"session_id"`
	Total     int        `json:"total"`
	Lines     []FindLine `json:"lines"`
}

// FindLine is the line a match is on. Index is the match's 1-based position, newest
// first (pass it to find as index); the match covers W cells from column X of Text.
type FindLine struct {
	Index int    `json:"index"`
	Text  string `json:"text"`
	X     int    `json:"x"`
	W     int    `json:"w"`
}

// FindMatch is one row segment of a match: W cells starting at column X of row Y.
// Sel marks segments of the selected match.
type FindMatch struct {
	Y   int  `json:"y"`
	X   int  `json:"x"`
	W   int  `json:"w"`
	Sel bool `json:"sel,omitempty"`
}

// Colors are the pane's current default colours.
type Colors struct {
	Fg     string `json:"fg"`
	Bg     string `json:"bg"`
	Cursor string `json:"cursor"`
}

// Cursor describes the cursor in viewport coordinates.
type Cursor struct {
	X       int    `json:"x"`
	Y       int    `json:"y"`
	Visible bool   `json:"visible"`
	Style   string `json:"style"`
	Blink   bool   `json:"blink"`
}

// Scrollback describes the viewport position. Offset is how many lines the
// viewport is scrolled up; Total is how many lines of scrollback exist.
type Scrollback struct {
	Offset int `json:"offset"`
	Total  int `json:"total"`
}

// StyleAttrs is one entry of the `styles` table. Every field is optional.
type StyleAttrs struct {
	Fg    string `json:"fg,omitempty"`
	Bg    string `json:"bg,omitempty"`
	B     bool   `json:"b,omitempty"`
	D     bool   `json:"d,omitempty"`
	I     bool   `json:"i,omitempty"`
	U     int    `json:"u,omitempty"`
	X     bool   `json:"x,omitempty"`
	Inv   bool   `json:"inv,omitempty"`
	Blink bool   `json:"blink,omitempty"`
}

// Line replaces one viewport row.
type Line struct {
	Y    int   `json:"y"`
	Runs []Run `json:"runs"`
}

// Run is text in a single style whose graphemes all have cell width W.
type Run struct {
	T string `json:"t"`
	S int    `json:"s"`
	W int    `json:"w"`
	// L is the OSC 8 hyperlink target of every cell in the run, if any.
	L string `json:"l,omitempty"`
}

// Decode parses a payload into v.
func Decode(payload []byte, v any) error { return json.Unmarshal(payload, v) }

// Int64 returns a pointer to v (handy for request ids).
func Int64(v int64) *int64 { return &v }

// SocketPath returns $TEX_SOCKET or the default socket location.
func SocketPath() string {
	if p := os.Getenv("TEX_SOCKET"); p != "" {
		return p
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Application Support", "tex", "tex.sock")
}

// LockPath returns the single-instance lock file next to the socket.
func LockPath(socket string) string {
	return filepath.Join(filepath.Dir(socket), "tex.lock")
}

// LogPath returns $TEX_LOG or the default daemon log file location.
func LogPath() string {
	if p := os.Getenv("TEX_LOG"); p != "" {
		return p
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Logs", "tex", "texd.log")
}
