package server

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"tex/internal/proto"
)

func pidSelf() int { return os.Getpid() }

// ErrAlreadyRunning means another daemon holds the lock.
var ErrAlreadyRunning = errors.New("another tex daemon is already running")

// Listener is a bound socket plus the single-instance lock.
type Listener struct {
	net.Listener
	lock *os.File
	path string
	once sync.Once
	err  error
}

// Close closes the socket, removes it, and releases the lock.
func (l *Listener) Close() error {
	l.once.Do(func() {
		l.err = l.Listener.Close()
		_ = os.Remove(l.path)
		_ = syscall.Flock(int(l.lock.Fd()), syscall.LOCK_UN)
		_ = l.lock.Close()
	})
	return l.err
}

// Listen creates the socket directory (0700), takes the flock on tex.lock,
// replaces any stale socket, binds, and chmods the socket to 0600.
func Listen(socket string) (*Listener, error) {
	dir := filepath.Dir(socket)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	_ = os.Chmod(dir, 0o700)
	lock, err := os.OpenFile(proto.LockPath(socket), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		lock.Close()
		return nil, ErrAlreadyRunning
	}
	// We own the lock, so any existing socket file is stale.
	if c, err := net.DialTimeout("unix", socket, 200*time.Millisecond); err == nil {
		c.Close()
		lock.Close()
		return nil, ErrAlreadyRunning
	}
	_ = os.Remove(socket)
	ln, err := net.Listen("unix", socket)
	if err != nil {
		lock.Close()
		return nil, fmt.Errorf("listen %s: %w", socket, err)
	}
	ln.(*net.UnixListener).SetUnlinkOnClose(false)
	if err := os.Chmod(socket, 0o600); err != nil {
		ln.Close()
		lock.Close()
		return nil, err
	}
	_ = lock.Truncate(0)
	_, _ = fmt.Fprintf(lock, "%d\n", os.Getpid())
	return &Listener{Listener: ln, lock: lock, path: socket}, nil
}
