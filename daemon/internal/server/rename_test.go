package server

import (
	"testing"
	"time"

	"tex/internal/proto"
)

func TestRenamePaneSetsAndClearsName(t *testing.T) {
	socket, _ := startDaemonCfg(t, time.Minute, 4)
	c := dial(t, socket)
	ss := newSess(t, c, "rn")
	pid := ss.Panes[0].ID

	name := func() string {
		t.Helper()
		sessions, err := c.List()
		if err != nil {
			t.Fatal(err)
		}
		for _, s := range sessions {
			for _, p := range s.Panes {
				if p.ID == pid {
					return p.Name
				}
			}
		}
		t.Fatalf("pane %s not listed", pid)
		return ""
	}

	var ok proto.OK
	if err := c.Call(&proto.Request{Type: "rename_pane", PaneID: pid, Name: "  server  "}, &ok); err != nil {
		t.Fatal(err)
	}
	if got := name(); got != "server" {
		t.Fatalf("name = %q, want %q", got, "server")
	}
	if err := c.Call(&proto.Request{Type: "rename_pane", PaneID: pid}, &ok); err != nil {
		t.Fatal(err)
	}
	if got := name(); got != "" {
		t.Fatalf("name after clear = %q, want empty", got)
	}
	if err := c.Call(&proto.Request{Type: "rename_pane", PaneID: "p_nope", Name: "x"}, &ok); err == nil {
		t.Fatal("rename of unknown pane succeeded")
	}
}
