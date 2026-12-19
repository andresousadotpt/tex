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

// Listen creates the socket directory (0700; an existing one must be ours and
// not a symlink, see PrepareDir), takes the flock on tex.lock, replaces a
// stale socket (never any other kind of file), binds, and chmods the socket
// to 0600.
func Listen(socket string) (*Listener, error) {
	if err := PrepareDir(filepath.Dir(socket)); err != nil {
		return nil, err
	}
	lock, err := os.OpenFile(proto.LockPath(socket), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0o600)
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
	if err := removeStaleSocket(socket); err != nil {
		lock.Close()
		return nil, err
	}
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

// descriptors returns the socket's and the lock's descriptor numbers, for a
// restart that keeps both open across exec (handoff.go).
func (l *Listener) descriptors() (ln, lock int, err error) {
	ul, ok := l.Listener.(*net.UnixListener)
	if !ok {
		return 0, 0, errors.New("not a unix listener")
	}
	raw, err := ul.SyscallConn()
	if err != nil {
		return 0, 0, err
	}
	ln = -1
	if err := raw.Control(func(fd uintptr) { ln = int(fd) }); err != nil {
		return 0, 0, err
	}
	return ln, int(l.lock.Fd()), nil
}

// setDeadline makes a blocked Accept return (zero time: no deadline).
func (l *Listener) setDeadline(t time.Time) error {
	ul, ok := l.Listener.(*net.UnixListener)
	if !ok {
		return errors.New("not a unix listener")
	}
	return ul.SetDeadline(t)
}

// listenerFromHandoff rebuilds the Listener that the previous daemon program
// kept open across exec: the same bound socket (still 0600 in its 0700
// directory) and the same open file holding the flock.
func listenerFromHandoff(lnFd, lockFd int, socket string) (*Listener, error) {
	for _, fd := range []int{lnFd, lockFd} {
		if err := setCloexec(fd); err != nil {
			return nil, fmt.Errorf("handoff descriptor %d: %w", fd, err)
		}
	}
	lf := os.NewFile(uintptr(lnFd), socket)
	ln, err := net.FileListener(lf)
	lf.Close() // FileListener made its own copy
	if err != nil {
		return nil, fmt.Errorf("handoff listener: %w", err)
	}
	ul, ok := ln.(*net.UnixListener)
	if !ok {
		ln.Close()
		return nil, errors.New("handoff listener is not a unix socket")
	}
	ul.SetUnlinkOnClose(false)
	lock := os.NewFile(uintptr(lockFd), proto.LockPath(socket))
	return &Listener{Listener: ul, lock: lock, path: socket}, nil
}
