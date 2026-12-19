package resume

/*
#include <libproc.h>
*/
import "C"

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"unsafe"

	"golang.org/x/sys/unix"
)

// Proc reads facts about processes. Tests replace it.
type Proc interface {
	Parent(pid int) int
	// Args returns the process's argv and environment.
	Args(pid int) (argv, env []string, err error)
	// Exe returns the path of the process's executable.
	Exe(pid int) string
}

// System is the real process table.
type System struct{}

// Parent returns pid's parent pid, or 0.
func (System) Parent(pid int) int {
	kp, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if err != nil {
		return 0
	}
	return int(kp.Eproc.Ppid)
}

// Args reads kern.procargs2 (same uid only).
func (System) Args(pid int) ([]string, []string, error) {
	b, err := unix.SysctlRaw("kern.procargs2", pid)
	if err != nil {
		return nil, nil, err
	}
	return ParseProcArgs2(b)
}

// Exe returns the executable path via proc_pidpath.
func (System) Exe(pid int) string {
	buf := make([]byte, C.PROC_PIDPATHINFO_MAXSIZE)
	n := C.proc_pidpath(C.int(pid), unsafe.Pointer(&buf[0]), C.uint32_t(len(buf)))
	if n <= 0 {
		return ""
	}
	return string(buf[:n])
}

// ParseProcArgs2 parses the kern.procargs2 layout: argc (int32), the
// executable path, NUL padding, argc arguments, then the environment.
func ParseProcArgs2(b []byte) (argv, env []string, err error) {
	if len(b) < 4 {
		return nil, nil, errors.New("procargs2: short")
	}
	argc := int(binary.LittleEndian.Uint32(b[:4]))
	b = b[4:]
	i := bytes.IndexByte(b, 0)
	if i < 0 {
		return nil, nil, errors.New("procargs2: no executable path")
	}
	b = b[i:]
	for len(b) > 0 && b[0] == 0 {
		b = b[1:]
	}
	for len(b) > 0 {
		j := bytes.IndexByte(b, 0)
		if j < 0 {
			j = len(b)
		}
		s := string(b[:j])
		if j < len(b) {
			b = b[j+1:]
		} else {
			b = nil
		}
		if len(argv) < argc {
			argv = append(argv, s)
			continue
		}
		if s == "" {
			break
		}
		env = append(env, s)
	}
	if len(argv) != argc {
		return nil, nil, fmt.Errorf("procargs2: %d of %d arguments", len(argv), argc)
	}
	return argv, env, nil
}

// Alive reports whether pid still exists.
func Alive(pid int) bool {
	if pid <= 0 {
		return false
	}
	err := unix.Kill(pid, 0)
	return err == nil || errors.Is(err, unix.EPERM)
}

// maxDepth bounds walks up the process tree.
const maxDepth = 64

// Find builds the record for an agent that reported from process `from`
// (normally its hook). It walks up from `from` to the rule's program, checks
// that `root` (the pane's process) is that program or one of its ancestors,
// and builds the command from the program's real command line.
func Find(p Proc, rule *Rule, from, root int, sessionID, cwd string) (*Record, error) {
	owner, prog, args, env := 0, "", []string(nil), []string(nil)
	for pid, n := from, 0; pid > 1 && n < maxDepth; pid, n = p.Parent(pid), n+1 {
		argv, e, err := p.Args(pid)
		if err != nil {
			continue
		}
		if pr, a, ok := rule.AgentArgs(argv); ok {
			owner, prog, args, env = pid, pr, a, e
			break
		}
	}
	if owner == 0 {
		return nil, fmt.Errorf("no %s process above the reporting process", rule.Program)
	}
	inPane := false
	for pid, n := owner, 0; pid > 1 && n < maxDepth; pid, n = p.Parent(pid), n+1 {
		if pid == root {
			inPane = true
			break
		}
	}
	if !inPane {
		return nil, fmt.Errorf("the %s process doesn't run in this pane", rule.Program)
	}
	prog = ProgramPath(prog, env, p.Exe(owner))
	cmd, err := rule.Command(prog, sessionID, args)
	if err != nil {
		return nil, err
	}
	return &Record{Agent: rule.Name, SessionID: sessionID, Command: cmd, Env: rule.Env(env), Cwd: cwd, OwnerPID: owner}, nil
}
