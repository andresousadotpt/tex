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
	if err := os.MkdirAll(filepath.Dir(logPath), 0o755); err != nil {
		return err
	}
	logf, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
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

// runForeground is `tex daemon --foreground`: the daemon itself.
func runForeground(socket string) error {
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	log.SetPrefix(fmt.Sprintf("texd[%d] ", os.Getpid()))
	signal.Ignore(syscall.SIGHUP, syscall.SIGPIPE)

	ln, err := server.Listen(socket)
	if errors.Is(err, server.ErrAlreadyRunning) {
		log.Printf("%v (socket %s)", err, socket)
		return err
	}
	if err != nil {
		return err
	}
	defer ln.Close()

	var env []string
	if os.Getenv("TEX_SKIP_LOGIN_ENV") == "" {
		t0 := time.Now()
		env = server.CaptureLoginEnv(3 * time.Second)
		log.Printf("captured login environment (%d vars) in %v", len(env), time.Since(t0).Round(time.Millisecond))
	} else {
		env = os.Environ()
	}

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
	if err := srv.Restore(); err != nil {
		// Start empty, but keep the file out of the way rather than overwrite it.
		log.Printf("not restoring saved sessions: %v", err)
		if err := os.Rename(statePath, statePath+".unreadable"); err != nil {
			log.Printf("moving %s aside: %v", statePath, err)
		}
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
