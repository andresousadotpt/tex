package cli

import (
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"tex/internal/client"
	"tex/internal/proto"
	"tex/internal/server"
)

// daemonize re-execs `tex daemon --foreground` in a new session with stdin
// from /dev/null and output appended to the log, waits for the socket to
// accept, then returns (PROTOCOL.md "Starting the daemon").
func daemonize(socket string) error {
	if c, err := net.DialTimeout("unix", socket, time.Second); err == nil {
		c.Close()
		return nil // already running
	}
	bin, err := client.Binary()
	if err != nil {
		return err
	}
	logPath := proto.LogPath()
	logf, err := openLog(logPath)
	if err != nil {
		return err
	}
	defer logf.Close()
	devnull, err := os.Open(os.DevNull)
	if err != nil {
		return err
	}
	defer devnull.Close()

	cmd := exec.Command(bin, "daemon", "--foreground")
	cmd.Stdin = devnull
	cmd.Stdout = logf
	cmd.Stderr = logf
	cmd.Env = os.Environ()
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if home, err := os.UserHomeDir(); err == nil {
		cmd.Dir = home
	}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start daemon: %w", err)
	}
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()

	deadline := time.After(5 * time.Second)
	tick := time.NewTicker(50 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case err := <-exited:
			// Lost a start race to another daemon? Then the socket works.
			if c, derr := net.DialTimeout("unix", socket, time.Second); derr == nil {
				c.Close()
				return nil
			}
			return fmt.Errorf("daemon exited during startup (%v); see %s", err, logPath)
		case <-deadline:
			return fmt.Errorf("daemon did not accept connections within 5s; see %s", logPath)
		case <-tick.C:
			if c, err := net.DialTimeout("unix", socket, 200*time.Millisecond); err == nil {
				c.Close()
				return nil // child keeps running; we just exit
			}
		}
	}
}

// openLog opens the daemon log for appending. It is private to the user: the
// log names sessions, panes and paths. A missing directory is created 0700,
// and an existing log from an older version (0644) is tightened to 0600.
func openLog(path string) (*os.File, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return nil, err
	}
	if fi, err := f.Stat(); err == nil && fi.Mode().IsRegular() && fi.Mode().Perm()&0o077 != 0 {
		_ = f.Chmod(0o600)
	}
	return f, nil
}

// restoreState restores the saved sessions, unless the file could have been
// written by someone else (it holds commands the daemon runs) or can't be
// read. Either way the daemon then starts empty, with the file moved aside
// rather than overwritten.
func restoreState(srv *server.Server, statePath string) {
	aside := ""
	if err := server.CheckPrivateFile(statePath); err != nil {
		log.Printf("not restoring saved sessions: %v", err)
		aside = statePath + ".insecure"
	} else if err := srv.Restore(); err != nil {
		log.Printf("not restoring saved sessions: %v", err)
		aside = statePath + ".unreadable"
	}
	if aside != "" {
		if err := os.Rename(statePath, aside); err != nil {
			log.Printf("moving %s aside: %v", statePath, err)
		}
	}
}

// runForeground is `tex daemon --foreground`: the daemon itself.
func runForeground(socket string) error {
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	log.SetPrefix(fmt.Sprintf("texd[%d] ", os.Getpid()))
	signal.Ignore(syscall.SIGHUP, syscall.SIGPIPE)

	// A restart execs this program in place of the previous one and hands
	// over the socket, the lock and every pane (PROTOCOL.md "Restarting texd").
	var handoff *server.Handoff
	var ln *server.Listener
	var env []string
	if fd := os.Getenv(server.HandoffEnv); fd != "" {
		_ = os.Unsetenv(server.HandoffEnv)
		h, hln, err := server.LoadHandoff(fd, socket)
		if err != nil {
			// The panes' ptys close as this process exits, which ends their
			// programs; the previous program saved them to state.json.
			log.Printf("can't take over from the previous program: %v", err)
			return err
		}
		handoff, ln, env = h, hln, h.Env
	} else {
		l, err := server.Listen(socket)
		if errors.Is(err, server.ErrAlreadyRunning) {
			log.Printf("%v (socket %s)", err, socket)
			return err
		}
		if err != nil {
			return err
		}
		ln = l
		if os.Getenv("TEX_SKIP_LOGIN_ENV") == "" {
			t0 := time.Now()
			env = server.CaptureLoginEnv(3 * time.Second)
			log.Printf("captured login environment (%d vars) in %v", len(env), time.Since(t0).Round(time.Millisecond))
		} else {
			env = os.Environ()
		}
	}
	defer ln.Close()

	self, err := os.Executable()
	if err != nil {
		return err
	}
	statePath := filepath.Join(filepath.Dir(socket), "state.json")
	srv := server.New(server.Config{
		SocketPath: socket,
		Env:        env,
		StatePath:  statePath,
		CLIPath:    self,
	})
	if handoff != nil {
		srv.Adopt(handoff)
	} else {
		restoreState(srv, statePath)
	}
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		select {
		case s := <-sigs:
			log.Printf("received %v", s)
			srv.Shutdown()
		case <-srv.Done():
		}
	}()
	log.Printf("listening on %s (version %s)", socket, proto.DaemonVersion)
	err = srv.Serve(ln)
	log.Printf("stopped")
	return err
}
