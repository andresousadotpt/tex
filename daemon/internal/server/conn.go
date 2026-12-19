package server

import (
	"log"
	"net"
	"sync"
	"time"

	"tex/internal/pane"
	"tex/internal/proto"
	"tex/internal/screen"
)

const (
	// outQueue is the per-connection outgoing frame queue length.
	outQueue = 1024
	// screenHighWater: screen frames are dropped (→ full resnapshot later)
	// once this many frames are already waiting for a connection.
	screenHighWater = 32
)

// Conn is one client connection. It implements pane.Sink.
type Conn struct {
	srv     *Server
	nc      net.Conn
	out     chan []byte
	done    chan struct{}
	closer  sync.Once
	stop    chan struct{} // ask the writer to flush and close
	stopper sync.Once
	wdone   chan struct{} // writer exited
	kind    string        // "app" | "cli"
	peerPID int           // the client's pid (LOCAL_PEERPID), 0 if unknown

	stylesMu sync.Mutex
	styles   *screen.StyleTable

	mu         sync.Mutex
	attached   map[string]*pane.Pane
	subscribed bool
}

func newConn(s *Server, nc net.Conn) *Conn {
	return &Conn{
		srv:      s,
		nc:       nc,
		out:      make(chan []byte, outQueue),
		done:     make(chan struct{}),
		stop:     make(chan struct{}),
		wdone:    make(chan struct{}),
		styles:   screen.NewStyleTable(),
		attached: map[string]*pane.Pane{},
	}
}

// SendScreen encodes f with this connection's style ids and queues it, unless
// the client is behind — then the frame is dropped and the pane will send a
// full snapshot later. Never blocks.
func (c *Conn) SendScreen(f *screen.Frame) bool {
	if len(c.out) >= screenHighWater {
		return false
	}
	c.stylesMu.Lock()
	msg := c.styles.Encode(f)
	b, err := proto.Encode(msg)
	c.stylesMu.Unlock()
	if err != nil {
		log.Printf("encode screen: %v", err)
		return false
	}
	return c.enqueue(b, false)
}

// SendEvent queues a non-screen event. A client too slow to take small
// events is disconnected rather than allowed to stall the daemon.
func (c *Conn) SendEvent(v any) bool {
	b, err := proto.Encode(v)
	if err != nil {
		log.Printf("encode event: %v", err)
		return false
	}
	return c.enqueue(b, true)
}

func (c *Conn) enqueue(b []byte, mustDeliver bool) bool {
	select {
	case <-c.done:
		return false
	default:
	}
	select {
	case c.out <- b:
		return true
	default:
		if mustDeliver {
			log.Printf("client %p: outgoing queue full, disconnecting", c)
			c.close()
		}
		return false
	}
}

// reply sends a reply to a request; replies go through the same queue so
// they stay ordered with events.
func (c *Conn) reply(v any) { c.SendEvent(v) }

func (c *Conn) writeLoop() {
	defer close(c.wdone)
	for {
		select {
		case b := <-c.out:
			if err := proto.WriteFrame(c.nc, b); err != nil {
				c.close()
				return
			}
		case <-c.stop:
			// Flush whatever is queued, then hang up.
			for {
				select {
				case b := <-c.out:
					if proto.WriteFrame(c.nc, b) != nil {
						c.close()
						return
					}
				default:
					c.close()
					return
				}
			}
		case <-c.done:
			return
		}
	}
}

// closeGracefully lets the writer flush queued frames (up to a second),
// then closes the connection.
func (c *Conn) closeGracefully() {
	c.stopper.Do(func() { close(c.stop) })
	select {
	case <-c.wdone:
	case <-time.After(time.Second):
	}
	c.close()
}

func (c *Conn) close() {
	c.closer.Do(func() {
		close(c.done)
		_ = c.nc.Close()
	})
}

func (c *Conn) attach(p *pane.Pane) {
	c.mu.Lock()
	c.attached[p.ID] = p
	c.mu.Unlock()
	p.Attach(c)
}

func (c *Conn) detach(id string) {
	c.mu.Lock()
	p := c.attached[id]
	delete(c.attached, id)
	c.mu.Unlock()
	if p != nil {
		p.Detach(c)
	}
}

func (c *Conn) detachAll() {
	c.mu.Lock()
	ps := c.attached
	c.attached = map[string]*pane.Pane{}
	c.mu.Unlock()
	for _, p := range ps {
		p.Detach(c)
	}
}

func (c *Conn) isSubscribed() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.subscribed
}

func (c *Conn) attachedTo(sessionID string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, p := range c.attached {
		if p.SessionID() == sessionID {
			return true
		}
	}
	return false
}
