package server

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"syscall"
)

// Ownership and permission checks for the daemon's own files: the socket
// directory, the socket path and the saved sessions. The socket directory is
// the trust boundary (PROTOCOL.md "Transport"), and state.json holds
// commands the daemon runs at start, so a file someone else could have
// written must never be used.

// ErrInsecure marks a path that is not private to the daemon's user.
var ErrInsecure = errors.New("not private to this user")

// PrepareDir creates dir with mode 0700 if it is missing. An existing dir must
// be a real directory (not a symlink) owned by this user. Its mode is
// tightened to 0700 if it is looser.
func PrepareDir(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	fi, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if fi.Mode()&fs.ModeSymlink != 0 {
		return fmt.Errorf("%s: is a symlink: %w", dir, ErrInsecure)
	}
	if !fi.IsDir() {
		return fmt.Errorf("%s: not a directory", dir)
	}
	if uid, ok := ownerUID(fi); !ok || uid != os.Getuid() {
		return fmt.Errorf("%s: owned by uid %d: %w", dir, uid, ErrInsecure)
	}
	if fi.Mode().Perm() != 0o700 {
		if err := os.Chmod(dir, 0o700); err != nil {
			return fmt.Errorf("%s: setting mode 0700: %w", dir, err)
		}
	}
	return nil
}

// CheckPrivateFile reports an error wrapping ErrInsecure unless path is a
// regular file (not a symlink) owned by this user that no other user can read
// or write. A missing file is no error.
func CheckPrivateFile(path string) error {
	fi, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if !fi.Mode().IsRegular() {
		return fmt.Errorf("%s: not a regular file (%v): %w", path, fi.Mode().Type(), ErrInsecure)
	}
	if uid, ok := ownerUID(fi); !ok || uid != os.Getuid() {
		return fmt.Errorf("%s: owned by uid %d: %w", path, uid, ErrInsecure)
	}
	if perm := fi.Mode().Perm(); perm&0o077 != 0 {
		return fmt.Errorf("%s: mode %#o lets other users in: %w", path, perm, ErrInsecure)
	}
	return nil
}

// removeStaleSocket removes a socket file left at path by a daemon that is
// gone. It refuses to remove anything that is not a socket.
func removeStaleSocket(path string) error {
	fi, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if fi.Mode().Type() != fs.ModeSocket {
		return fmt.Errorf("%s: exists and is not a socket (%v); not replacing it", path, fi.Mode().Type())
	}
	return os.Remove(path)
}

func ownerUID(fi fs.FileInfo) (int, bool) {
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return -1, false
	}
	return int(st.Uid), true
}
