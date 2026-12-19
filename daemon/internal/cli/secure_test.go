package cli

import (
	"os"
	"path/filepath"
	"testing"

	"tex/internal/server"
)

func TestOpenLogIsPrivate(t *testing.T) {
	dir := t.TempDir()

	fresh := filepath.Join(dir, "new", "texd.log")
	f, err := openLog(fresh)
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	if fi, _ := os.Stat(fresh); fi.Mode().Perm() != 0o600 {
		t.Fatalf("new log mode %v", fi.Mode().Perm())
	}
	if fi, _ := os.Stat(filepath.Dir(fresh)); fi.Mode().Perm() != 0o700 {
		t.Fatalf("new log dir mode %v", fi.Mode().Perm())
	}

	old := filepath.Join(dir, "old.log")
	if err := os.WriteFile(old, []byte("x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(old, 0o644); err != nil {
		t.Fatal(err)
	}
	f, err = openLog(old)
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	if fi, _ := os.Stat(old); fi.Mode().Perm() != 0o600 {
		t.Fatalf("old log not tightened: %v", fi.Mode().Perm())
	}
}

func TestRestoreStateRefusesSharedFile(t *testing.T) {
	dir := t.TempDir()
	statePath := filepath.Join(dir, "state.json")
	if err := os.WriteFile(statePath, []byte(`{"version":1}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(statePath, 0o666); err != nil {
		t.Fatal(err)
	}
	srv := server.New(server.Config{SocketPath: filepath.Join(dir, "s"), Env: []string{}, StatePath: statePath})
	restoreState(srv, statePath)
	if _, err := os.Stat(statePath + ".insecure"); err != nil {
		t.Fatalf("shared state.json was not moved aside: %v", err)
	}
	if _, err := os.Stat(statePath); !os.IsNotExist(err) {
		t.Fatalf("state.json still in place: %v", err)
	}
}
