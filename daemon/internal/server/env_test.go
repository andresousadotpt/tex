package server

import (
	"strings"
	"testing"
)

func TestRandomSessionNameAndDedupe(t *testing.T) {
	for range 50 {
		a, n, ok := strings.Cut(RandomSessionName(), "-")
		if !ok || a == "" || n == "" || strings.Contains(n, "-") {
			t.Fatalf("not adjective-noun: %q-%q", a, n)
		}
	}
	taken := map[string]bool{"tex": true, "tex-2": true}
	if got := UniqueName("tex", func(n string) bool { return taken[n] }); got != "tex-3" {
		t.Fatalf("dedupe: %q", got)
	}
	if got := UniqueName("other", func(n string) bool { return taken[n] }); got != "other" {
		t.Fatalf("free name: %q", got)
	}
	if got := UniqueName("/", func(string) bool { return false }); got != "tex" {
		t.Fatalf("root fallback: %q", got)
	}
}

func TestParseEnv0SkipsProfileNoise(t *testing.T) {
	out := []byte("welcome!\n" + envMarker + "\x00PATH=/a:/b\x00HOME=/h\x00MULTI=x\ny\x00")
	env := ParseEnv0(out)
	want := []string{"PATH=/a:/b", "HOME=/h", "MULTI=x\ny"}
	if strings.Join(env, "|") != strings.Join(want, "|") {
		t.Fatalf("got %q", env)
	}
}

func TestPaneEnv(t *testing.T) {
	env := PaneEnv([]string{"PATH=/bin", "TERM=dumb", "TMUX=x", "SHLVL=3"}, "/s.sock", "p_1", "s_1", "/w")
	got := map[string]string{}
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		got[k] = v
	}
	for k, v := range map[string]string{"PATH": "/bin", "TERM": "xterm-256color", "COLORTERM": "truecolor",
		"TERM_PROGRAM": "tex", "TEX_SOCKET": "/s.sock", "TEX_PANE": "p_1", "TEX_SESSION": "s_1"} {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	if _, ok := got["TMUX"]; ok {
		t.Error("TMUX should be dropped")
	}
}
