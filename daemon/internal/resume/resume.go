// Package resume builds the command that starts a coding agent again in its
// pane after the daemon restarts (PROTOCOL.md "Saving and restoring").
//
// An agent's hook reports its session id with `agent_report`. The daemon does
// not take the report's word for anything else: it finds the agent's process
// above the reporting process, checks that it runs in the pane, reads the
// command line the agent was really started with, and builds the resume
// command from a fixed rule.
package resume

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// Record is what a pane needs to start its agent again.
type Record struct {
	// Agent names the rule, such as "claude".
	Agent string `json:"agent"`
	// SessionID is the agent's own session id.
	SessionID string `json:"session_id"`
	// Command is the argv a restart runs. It can hold secrets: never log it.
	Command []string `json:"command"`
	// Env holds NAME=value pairs the restart sets for Command only.
	Env []string `json:"env,omitempty"`
	// Cwd is the directory to run Command in.
	Cwd string `json:"cwd"`
	// ReportedAt is when the agent reported.
	ReportedAt time.Time `json:"reported_at"`

	// OwnerPID is the agent's process. Not saved: it means nothing after a restart.
	OwnerPID int `json:"-"`
}

// Rule describes one agent.
type Rule struct {
	// Name is the agent name used in agent_report and in records.
	Name string
	// Program is the executable's base name.
	Program string
	// IsSession reports whether id looks like one of the agent's session ids.
	IsSession func(id string) bool
	// ResumeArgs are the arguments that resume session id.
	ResumeArgs func(id string) []string
	// Keep lists the flags that come back after a restart, and whether each
	// takes values (-1 = any number of values up to the next flag).
	Keep map[string]int
	// Refuse lists flags that make a run one that can't be resumed, such as
	// print mode.
	Refuse []string
	// KeepEnv lists the environment variables that come back.
	KeepEnv []string
}

var uuidRE = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// Rules are the agents tex can resume.
var Rules = map[string]*Rule{
	"claude": {
		Name:       "claude",
		Program:    "claude",
		IsSession:  uuidRE.MatchString,
		ResumeArgs: func(id string) []string { return []string{"--resume", id} },
		Keep: map[string]int{
			"--model":                              1,
			"--permission-mode":                    1,
			"--dangerously-skip-permissions":       0,
			"--allow-dangerously-skip-permissions": 0,
			"--add-dir":                            -1,
			"--settings":                           1,
			"--setting-sources":                    1,
			"--mcp-config":                         -1,
			"--strict-mcp-config":                  0,
			"--agent":                              1,
			"--append-system-prompt":               1,
			"--system-prompt":                      1,
			"--allowedTools":                       -1,
			"--allowed-tools":                      -1,
			"--disallowedTools":                    -1,
			"--disallowed-tools":                   -1,
			"--plugin-dir":                         1,
			"--ide":                                0,
			"--chrome":                             0,
			"--no-chrome":                          0,
			"--verbose":                            0,
		},
		Refuse:  []string{"-p", "--print"},
		KeepEnv: []string{"CLAUDE_CONFIG_DIR"},
	},
}

// ErrNotResumable means the agent runs in a mode that can't be resumed.
var ErrNotResumable = errors.New("this run can't be resumed")

// interpreters can run an agent's script, as npm installs do (`node …/claude`).
var interpreters = map[string]bool{"node": true, "bun": true, "deno": true}

// AgentArgs reports whether argv is the rule's program, and returns the
// program path as it was started and the arguments after it.
func (r *Rule) AgentArgs(argv []string) (prog string, args []string, ok bool) {
	if len(argv) == 0 {
		return "", nil, false
	}
	if filepath.Base(argv[0]) == r.Program {
		return argv[0], argv[1:], true
	}
	if interpreters[filepath.Base(argv[0])] {
		// Skip the interpreter's own flags; the first other word is the script.
		for i := 1; i < len(argv); i++ {
			if strings.HasPrefix(argv[i], "-") {
				continue
			}
			if filepath.Base(argv[i]) == r.Program {
				return argv[i], argv[i+1:], true
			}
			break
		}
	}
	return "", nil, false
}

// Command builds the argv that resumes session id, keeping only the flags the
// rule names from args (the agent's real arguments).
func (r *Rule) Command(program, id string, args []string) ([]string, error) {
	if !r.IsSession(id) {
		return nil, fmt.Errorf("%q is not a %s session id", id, r.Name)
	}
	cmd := append([]string{program}, r.ResumeArgs(id)...)
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			break
		}
		name, _, hasValue := strings.Cut(a, "=")
		if slices.Contains(r.Refuse, name) {
			return nil, ErrNotResumable
		}
		n, keep := r.Keep[name]
		if !strings.HasPrefix(a, "-") || !keep {
			continue // positionals (a prompt) and flags the rule doesn't name
		}
		cmd = append(cmd, a)
		if hasValue || n == 0 {
			continue
		}
		for taken := 0; i+1 < len(args) && (n < 0 || taken < n); taken++ {
			if strings.HasPrefix(args[i+1], "-") {
				break
			}
			i++
			cmd = append(cmd, args[i])
		}
	}
	return cmd, nil
}

// Env picks the variables the rule keeps from env, sorted by the rule's order.
func (r *Rule) Env(env []string) []string {
	var out []string
	for _, k := range r.KeepEnv {
		for _, kv := range env {
			if name, _, ok := strings.Cut(kv, "="); ok && name == k {
				out = append(out, kv)
				break
			}
		}
	}
	return out
}

// ProgramPath returns the file a restart should run for prog, the program
// path the agent was started with. A bare name is looked up in the agent's own
// PATH (absolute entries only), and accepted only if it is the running
// executable, so a file planted in the project directory is never chosen. It
// returns prog unchanged when it can't be resolved; the restarted shell then
// finds it.
func ProgramPath(prog string, env []string, exe string) string {
	if strings.Contains(prog, "/") {
		if filepath.IsAbs(prog) {
			return prog
		}
		return filepath.Base(prog)
	}
	realExe, err := filepath.EvalSymlinks(exe)
	if err != nil || exe == "" {
		return prog
	}
	var path string
	for _, kv := range env {
		if strings.HasPrefix(kv, "PATH=") {
			path = kv[len("PATH="):]
		}
	}
	for _, dir := range filepath.SplitList(path) {
		if !filepath.IsAbs(dir) {
			continue
		}
		cand := filepath.Join(dir, prog)
		if fi, err := os.Stat(cand); err != nil || fi.IsDir() || fi.Mode()&0o111 == 0 {
			continue
		}
		if real, err := filepath.EvalSymlinks(cand); err == nil && real == realExe {
			return cand
		}
		return prog // the first match isn't what ran; let the shell decide
	}
	return prog
}
