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
	// Resume returns the arguments (after the program) that resume session
	// id with the kept flags.
	Resume func(id string, flags []string) []string
	// Keep lists the flags that come back after a restart, and whether each
	// takes values (-1 = any number of values up to the next flag).
	Keep map[string]int
	// Drop lists flags that don't come back but take values, so their values
	// aren't read as positionals.
	Drop map[string]int
	// OneShot reports whether a run answers and quits (`claude -p`,
	// `codex exec`), given the agent's arguments and the first positional
	// argument. Such a run has hooks too, but nothing to resume.
	OneShot func(args []string, first string) bool
	// KeepEnv lists the environment variables that come back.
	KeepEnv []string
}

var uuidRE = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// Rules are the agents tex can resume.
var Rules = map[string]*Rule{
	"claude": {
		Name:      "claude",
		Program:   "claude",
		IsSession: uuidRE.MatchString,
		Resume:    func(id string, flags []string) []string { return append([]string{"--resume", id}, flags...) },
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
		OneShot: func(args []string, _ string) bool { return hasFlag(args, "-p", "--print") },
		KeepEnv: []string{"CLAUDE_CONFIG_DIR"},
	},
	// Codex: `codex resume [flags] <id>`. Its SessionStart hook is in
	// $CODEX_HOME/hooks.json. The id is a UUIDv7.
	"codex": {
		Name:      "codex",
		Program:   "codex",
		IsSession: uuidRE.MatchString,
		Resume: func(id string, flags []string) []string {
			return append(append([]string{"resume"}, flags...), id)
		},
		Keep: map[string]int{
			"-c": 1, "--config": 1, "--enable": 1, "--disable": 1,
			"-m": 1, "--model": 1, "-p": 1, "--profile": 1,
			"-s": 1, "--sandbox": 1, "-a": 1, "--ask-for-approval": 1,
			"--dangerously-bypass-approvals-and-sandbox": 0, "--yolo": 0, "--full-auto": 0,
			"--approve-for-me": 0, "--search": 0, "--oss": 0, "--local-provider": 1,
			"--add-dir": 1, "--no-alt-screen": 0, "--no-daemon": 0,
		},
		Drop: map[string]int{
			"-C": 1, "--cd": 1, "--remote": 1, "--remote-auth-token-env": 1, "-i": -1, "--image": -1,
		},
		// Everything but the interactive TUI (`codex`, `codex resume`, `codex fork`).
		OneShot: func(_ []string, first string) bool { return codexCommands[first] },
		KeepEnv: []string{"CODEX_HOME"},
	},
}

// opencodeID matches opencode's session ids ("ses_" + 12 hex + 14 base62).
var opencodeID = regexp.MustCompile(`^ses_[0-9A-Za-z]{8,64}$`)

func init() {
	// opencode 2: `opencode -s <id> [flags]`. Its TUI plugin (installed by
	// `tex integrations install opencode`) reports the session shown in the TUI.
	Rules["opencode"] = &Rule{
		Name:      "opencode",
		Program:   "opencode",
		IsSession: opencodeID.MatchString,
		Resume:    func(id string, flags []string) []string { return append([]string{"-s", id}, flags...) },
		Keep: map[string]int{
			"--auto": 0, "--standalone": 0, "--server": 1, "--yolo": 0, "--dangerously-skip-permissions": 0,
			"-m": 1, "--model": 1, "--agent": 1, // opencode 1
		},
		Drop: map[string]int{
			"-s": 1, "--session": 1, "-p": 1, "--prompt": 1, "--log-level": 1, "--completions": 1,
		},
		// Every subcommand: the TUI is `opencode [dir]`.
		OneShot: func(_ []string, first string) bool { return opencodeCommands[first] },
		KeepEnv: []string{"OPENCODE_CONFIG_DIR"},
	}
}

// opencodeCommands are opencode's subcommands; none runs the TUI.
var opencodeCommands = map[string]bool{
	"upgrade": true, "update": true, "uninstall": true, "acp": true, "api": true, "debug": true,
	"auth": true, "mcp": true, "plugin": true, "models": true, "stats": true, "mini": true,
	"run": true, "session": true, "service": true, "reload": true, "machine": true, "pair": true,
	"serve": true, "attach": true, "web": true, "export": true, "import": true, "github": true,
	"agent": true,
}

// codexCommands are codex's subcommands that don't run the interactive TUI.
var codexCommands = map[string]bool{
	"exec": true, "e": true, "review": true, "login": true, "logout": true, "mcp": true,
	"plugin": true, "app-server": true, "remote-control": true, "app": true, "agents": true,
	"completion": true, "update": true, "doctor": true, "sandbox": true, "debug": true,
	"apply": true, "a": true, "queue": true, "archive": true, "delete": true,
	"migrate-rollouts": true, "unarchive": true, "cloud": true, "exec-server": true,
	"features": true, "help": true, "mcp-server": true,
}

func hasFlag(args []string, names ...string) bool {
	for _, a := range args {
		if a == "--" {
			return false
		}
		name, _, _ := strings.Cut(a, "=")
		if slices.Contains(names, name) {
			return true
		}
	}
	return false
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
	var flags []string
	first := ""
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" {
			break
		}
		if !strings.HasPrefix(a, "-") {
			if first == "" {
				first = a
			}
			continue // positionals: a prompt, a subcommand, an old session id
		}
		name, _, hasValue := strings.Cut(a, "=")
		n, keep := r.Keep[name]
		if !keep {
			// A flag the rule doesn't name. Its values are skipped if the rule
			// knows it takes some; otherwise they read as positionals.
			n = r.Drop[name]
		} else {
			flags = append(flags, a)
		}
		if hasValue || n == 0 {
			continue
		}
		for taken := 0; i+1 < len(args) && (n < 0 || taken < n); taken++ {
			if strings.HasPrefix(args[i+1], "-") {
				break
			}
			i++
			if keep {
				flags = append(flags, args[i])
			}
		}
	}
	if r.OneShot != nil && r.OneShot(args, first) {
		return nil, ErrNotResumable
	}
	return append([]string{program}, r.Resume(id, flags)...), nil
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
