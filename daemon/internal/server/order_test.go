package server

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"tex/internal/proto"
)

func TestMovePanesReordersTabs(t *testing.T) {
	socket, _ := startDaemonCfg(t, time.Minute, 0)
	c := dial(t, socket)
	defer c.Close()
	ss := newSess(t, c, "order")
	a := ss.Panes[0].ID
	b := newPaneIn(t, c, ss.ID).ID
	cc := newPaneIn(t, c, ss.ID).ID
	d := newPaneIn(t, c, ss.ID).ID

	move := func(ids []string, before string) error {
		return c.Call(&proto.Request{Type: "move_panes", PaneIDs: ids, BeforePaneID: before}, nil)
	}
	want := func(step string, ids ...string) {
		t.Helper()
		if got := listedPanes(t, c)[ss.ID]; !reflect.DeepEqual(got, ids) {
			t.Fatalf("%s: order %v, want %v", step, got, ids)
		}
	}

	if err := move([]string{d}, a); err != nil {
		t.Fatal(err)
	}
	want("to front", d, a, b, cc)
	if err := move([]string{d}, ""); err != nil {
		t.Fatal(err)
	}
	want("to end", a, b, cc, d)
	// A split tab moves as a block, in the order given.
	if err := move([]string{cc, b}, a); err != nil {
		t.Fatal(err)
	}
	want("block", cc, b, a, d)

	// Closing and reopening a pane puts it back where it was, not by created_at.
	if err := c.Call(&proto.Request{Type: "close_pane", PaneID: b}, nil); err != nil {
		t.Fatal(err)
	}
	if pc, _ := undo(t, c); pc == nil || pc.Pane.ID != b {
		t.Fatalf("reopened %+v", pc)
	}
	want("after undo", cc, b, a, d)

	other := newSess(t, c, "other").Panes[0].ID
	for _, bad := range []struct {
		ids    []string
		before string
		msg    string
	}{
		{nil, "", "empty"},
		{[]string{"p_nope"}, "", "no pane"},
		{[]string{a, a}, "", "twice"},
		{[]string{a, other}, "", "one session"},
		{[]string{a}, a, "must not be one of"},
		{[]string{a}, other, "no pane"},
	} {
		if err := move(bad.ids, bad.before); err == nil || !strings.Contains(err.Error(), bad.msg) {
			t.Fatalf("move %v before %q: err %v, want %q", bad.ids, bad.before, err, bad.msg)
		}
	}
	want("after bad moves", cc, b, a, d)
}

func TestMovedOrderIsRestored(t *testing.T) {
	dir := t.TempDir()
	socket, srv := startStateDaemon(t, dir, Config{})
	c := dial(t, socket)
	var created proto.SessionCreated
	if err := c.Call(&proto.Request{Type: "new_session", Command: []string{"/bin/sh"}}, &created); err != nil {
		t.Fatal(err)
	}
	var second proto.PaneCreated
	if err := c.Call(&proto.Request{Type: "new_pane", SessionID: created.Session.ID, Command: []string{"/bin/sh"}}, &second); err != nil {
		t.Fatal(err)
	}
	first := created.Session.Panes[0].ID
	if err := c.Call(&proto.Request{Type: "move_panes", PaneIDs: []string{second.Pane.ID}, BeforePaneID: first}, nil); err != nil {
		t.Fatal(err)
	}
	c.Close()
	deadline := time.Now().Add(5 * time.Second)
	for {
		b, err := os.ReadFile(filepath.Join(dir, "state.json"))
		if s := string(b); err == nil && strings.Contains(s, first) && strings.Index(s, second.Pane.ID) < strings.Index(s, first) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("moved order was not saved")
		}
		time.Sleep(50 * time.Millisecond)
	}
	srv.Shutdown()

	socket2, _ := startStateDaemon(t, dir, Config{})
	c2 := dial(t, socket2)
	defer c2.Close()
	if got := listedPanes(t, c2)[created.Session.ID]; !reflect.DeepEqual(got, []string{second.Pane.ID, first}) {
		t.Fatalf("restored order %v", got)
	}
}
