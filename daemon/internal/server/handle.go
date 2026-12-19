package server

import (
	"errors"
	"io"
	"log"
	"strings"

	"tex/internal/proto"
	"tex/internal/screen"
)

func (s *Server) handleConn(c *Conn) {
	go c.writeLoop()
	defer func() {
		c.detachAll()
		c.close()
		s.mu.Lock()
		delete(s.conns, c)
		s.mu.Unlock()
		s.changed()
	}()

	// Handshake.
	payload, err := proto.ReadFrame(c.nc)
	if err != nil {
		return
	}
	var hello proto.Request
	if err := proto.Decode(payload, &hello); err != nil || hello.Type != "hello" {
		c.reply(proto.Error{Type: "error", Re: hello.ID, Message: "expected hello"})
		c.closeGracefully()
		return
	}
	c.kind = hello.Client
	c.reply(proto.HelloOK{
		Type: "hello_ok", Re: hello.ID, Version: proto.Version,
		PID: pidSelf(), StartedAt: s.startedAt, Engine: s.engine,
		DaemonVersion: proto.DaemonVersion,
	})

	for {
		payload, err := proto.ReadFrame(c.nc)
		if err != nil {
			if !errors.Is(err, io.EOF) {
				select {
				case <-c.done:
				default:
					log.Printf("client read: %v", err)
				}
			}
			return
		}
		var req proto.Request
		if err := proto.Decode(payload, &req); err != nil {
			c.reply(proto.Error{Type: "error", Message: "bad json: " + err.Error()})
			continue
		}
		s.dispatch(c, &req)
	}
}

func ok(re *int64) proto.OK { return proto.OK{Type: "ok", Re: re} }

func errReply(re *int64, err error) proto.Error {
	return proto.Error{Type: "error", Re: re, Message: err.Error()}
}

func (s *Server) dispatch(c *Conn, r *proto.Request) {
	// fail replies with an error. For fire-and-forget requests (no id) errors
	// are still reported, just without `re`.
	fail := func(err error) { c.reply(errReply(r.ID, err)) }

	if r.Type != "hello" && s.isRestarting() {
		fail(errors.New("texd is restarting"))
		return
	}
	switch r.Type {
	case "hello":
		c.reply(proto.HelloOK{
			Type: "hello_ok", Re: r.ID, Version: proto.Version,
			PID: pidSelf(), StartedAt: s.startedAt, Engine: s.engine,
			DaemonVersion: proto.DaemonVersion,
		})

	case "list":
		c.reply(proto.Sessions{Type: "sessions", Re: r.ID, Sessions: s.list()})

	case "status":
		st := s.status()
		st.Re = r.ID
		c.reply(st)

	case "new_session":
		ss, err := s.newSession(r.Name, paneSpec{cwd: r.Cwd, command: r.Command, cols: r.Cols, rows: r.Rows})
		if err != nil {
			fail(err)
			return
		}
		c.reply(proto.SessionCreated{Type: "session_created", Re: r.ID, Session: s.sessionInfo(ss)})

	case "new_pane":
		p, err := s.newPane(r.SessionID, paneSpec{cwd: r.Cwd, command: r.Command, cols: r.Cols, rows: r.Rows})
		if err != nil {
			fail(err)
			return
		}
		c.reply(proto.PaneCreated{Type: "pane_created", Re: r.ID, Pane: p.Info()})

	case "rename_session":
		if r.Name == "" {
			fail(errors.New("name must not be empty"))
			return
		}
		s.mu.Lock()
		ss := s.sessionByID(r.SessionID)
		if ss != nil {
			ss.Name = r.Name
		}
		s.mu.Unlock()
		if ss == nil {
			fail(errors.New("no session " + r.SessionID))
			return
		}
		s.changed()
		c.reply(ok(r.ID))

	case "rename_pane":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		p.SetName(strings.TrimSpace(r.Name))
		s.changed()
		c.reply(ok(r.ID))

	case "move_panes":
		if err := s.movePanes(r.PaneIDs, r.SessionID, r.BeforePaneID); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "kill_pane":
		if err := s.killPane(r.PaneID); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "kill_session":
		if err := s.killSession(r.SessionID); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "close_pane":
		if err := s.closePane(r.PaneID); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "close_session":
		if err := s.closeSession(r.SessionID); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "undo_close":
		p, ss, err := s.undoClose()
		if err != nil {
			fail(err)
			return
		}
		if ss != nil {
			c.reply(proto.SessionCreated{Type: "session_created", Re: r.ID, Session: s.sessionInfo(ss)})
			return
		}
		c.reply(proto.PaneCreated{Type: "pane_created", Re: r.ID, Pane: p.Info()})

	case "attach":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		if r.Cols > 0 && r.Rows > 0 {
			if err := p.Resize(r.Cols, r.Rows); err != nil {
				fail(err)
				return
			}
		}
		c.reply(ok(r.ID))
		c.attach(p) // full snapshot follows the ok
		s.changed()

	case "detach":
		c.detach(r.PaneID)
		c.reply(ok(r.ID))
		s.changed()

	case "resize":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		if err := p.Resize(r.Cols, r.Rows); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "input":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		p.Input(r.Data)

	case "key":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		p.Key(r.Key, r.Mods, r.Text, r.Action)

	case "paste":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		p.Paste(r.Text)

	case "scroll":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		if r.Wheel && r.To == "" && r.Prompts == 0 && r.Lines != 0 {
			p.Wheel(r.Lines, r.X, r.Y, r.Mods)
		} else {
			p.Scroll(r.Lines, r.To, r.Prompts)
		}

	case "find":
		p, err := s.pane(r.PaneID)
		if err != nil {
			fail(err)
			return
		}
		p.Find(r.Query, r.Step, r.Index)

	case "find_all":
		c.reply(proto.FindResults{Type: "find_results", Re: r.ID, Query: r.Query, Results: s.findAll(r.Query)})

	case "set_theme":
		if r.Theme == nil {
			fail(errors.New("theme is required"))
			return
		}
		t, err := screen.ThemeFrom(*r.Theme)
		if err != nil {
			fail(err)
			return
		}
		s.setTheme(t)
		c.reply(ok(r.ID))

	case "subscribe":
		c.mu.Lock()
		c.subscribed = true
		c.mu.Unlock()
		c.reply(ok(r.ID))
		c.SendEvent(proto.Sessions{Type: "sessions", Sessions: s.list()})

	case "agent_report":
		if err := s.agentReport(c.peerPID, r.PaneID, r.Agent, r.AgentSessionID, r.Cwd); err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))

	case "restart":
		bin, err := s.checkRestart(r.Binary)
		if err != nil {
			fail(err)
			return
		}
		c.reply(ok(r.ID))
		go s.restart(bin)

	case "shutdown":
		c.reply(ok(r.ID))
		go s.shutdown(r.Discard)

	default:
		c.reply(proto.Error{Type: "error", Re: r.ID, Message: "unknown type " + r.Type})
	}
}
