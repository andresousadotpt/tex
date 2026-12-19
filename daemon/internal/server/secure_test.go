package server

import (
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPrepareDir(t *testing.T) {
	base := t.TempDir()

	fresh := filepath.Join(base, "a", "b")
	if err := PrepareDir(fresh); err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(fresh); fi.Mode().Perm() != 0o700 {
		t.Fatalf("new dir mode %v", fi.Mode().Perm())
	}

	loose := filepath.Join(base, "loose")
	if err := os.Mkdir(loose, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(loose, 0o777); err != nil {
		t.Fatal(err)
	}
	if err := PrepareDir(loose); err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(loose); fi.Mode().Perm() != 0o700 {
		t.Fatalf("loose dir not tightened: %v", fi.Mode().Perm())
	}

	link := filepath.Join(base, "link")
	if err := os.Symlink(fresh, link); err != nil {
		t.Fatal(err)
	}
	if err := PrepareDir(link); !errors.Is(err, ErrInsecure) {
		t.Fatalf("symlinked dir: got %v, want ErrInsecure", err)
	}

	file := filepath.Join(base, "file")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := PrepareDir(file); err == nil {
		t.Fatal("a regular file was accepted as the socket dir")
	}
}

func TestCheckPrivateFile(t *testing.T) {
	dir := t.TempDir()
	write := func(name string, mode os.FileMode) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte("{}"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(p, mode); err != nil {
			t.Fatal(err)
		}
		return p
	}

	if err := CheckPrivateFile(filepath.Join(dir, "missing")); err != nil {
		t.Fatalf("missing file: %v", err)
	}
	if err := CheckPrivateFile(write("ok", 0o600)); err != nil {
		t.Fatalf("0600 file: %v", err)
	}
	for _, mode := range []os.FileMode{0o644, 0o640, 0o620, 0o602} {
		if err := CheckPrivateFile(write("m"+mode.String(), mode)); !errors.Is(err, ErrInsecure) {
			t.Fatalf("mode %v: got %v, want ErrInsecure", mode, err)
		}
	}
	link := filepath.Join(dir, "link")
	if err := os.Symlink(filepath.Join(dir, "ok"), link); err != nil {
		t.Fatal(err)
	}
	if err := CheckPrivateFile(link); !errors.Is(err, ErrInsecure) {
		t.Fatalf("symlink: got %v, want ErrInsecure", err)
	}
	if err := CheckPrivateFile(dir); !errors.Is(err, ErrInsecure) {
		t.Fatalf("directory: got %v, want ErrInsecure", err)
	}
}

func TestListenRefusesNonSocket(t *testing.T) {
	dir, err := os.MkdirTemp("", "tsec")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	sock := filepath.Join(dir, "s")
	if err := os.WriteFile(sock, []byte("keep me"), 0o600); err != nil {
		t.Fatal(err)
	}
	if ln, err := Listen(sock); err == nil {
		ln.Close()
		t.Fatal("Listen replaced a regular file")
	} else if !strings.Contains(err.Error(), "not a socket") {
		t.Fatalf("unexpected error: %v", err)
	}
	if b, _ := os.ReadFile(sock); string(b) != "keep me" {
		t.Fatalf("file was changed: %q", b)
	}

	// A stale socket (left behind, nothing listening) is still replaced.
	os.Remove(sock)
	stale, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	stale.(*net.UnixListener).SetUnlinkOnClose(false)
	stale.Close()
	ln, err := Listen(sock)
	if err != nil {
		t.Fatalf("stale socket: %v", err)
	}
	defer ln.Close()
	if fi, _ := os.Lstat(sock); fi.Mode().Perm() != 0o600 {
		t.Fatalf("socket mode %v", fi.Mode().Perm())
	}
}
