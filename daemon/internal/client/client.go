// Package client is the protocol client used by the tex CLI: it connects
// (auto-starting the daemon), performs the handshake, and matches replies to
// requests.
package client

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"sync"
	"syscall"
	"time"

	"tex/internal/proto"
)

// Client is a connection to texd.
type Client struct {
	nc      net.Conn
	wmu     sync.Mutex
	mu      sync.Mutex
	nextID  int64
	pending map[int64]chan []byte
	events  chan []byte
	done    chan struct{}
	err     error
	Hello   proto.HelloOK
}

// Dial connects to socket and performs the hello handshake.
func Dial(socket, kind string) (*Client, error) {
	nc, err := net.DialTimeout("unix", socket, 2*time.Second)
	if err != nil {
		return nil, err
	}
	c := &Client{
		nc:      nc,
		pending: map[int64]chan []byte{},
		events:  make(chan []byte, 4096),
		done:    make(chan struct{}),
	}
	go c.readLoop()
	reply, err := c.Request(&proto.Request{Type: "hello", Version: proto.Version, Client: kind})
	if err != nil {
		nc.Close()
		return nil, fmt.Errorf("handshake: %w", err)
	}
	if err := proto.Decode(reply, &c.Hello); err != nil {
		nc.Close()
		return nil, err
	}
	return c, nil
}

// IsNotRunning reports whether a dial error means no daemon is listening.
func IsNotRunning(err error) bool {
	return errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED)
}

// Connect dials the daemon, starting it first if nothing is listening
// (PROTOCOL.md "Starting the daemon").
func Connect(socket, kind string) (*Client, error) {
	c, err := Dial(socket, kind)
	if err == nil {
		return c, nil
	}
	if !IsNotRunning(err) {
		return nil, err
	}
	if err := StartDaemon(); err != nil {
		return nil, err
	}
	deadline := time.Now().Add(5 * time.Second)
	for {
		c, err := Dial(socket, kind)
		if err == nil {
			return c, nil
		}
		if time.Now().After(deadline) {
			return nil, fmt.Errorf("daemon did not start: %w", err)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// Binary returns the tex binary used to start the daemon. The CLI always
// re-executes itself (never `tex` on PATH, which is often TeX).
func Binary() (string, error) {
	return os.Executable()
}

// StartDaemon runs `tex daemon`, which daemonises and returns once the socket
// accepts connections.
func StartDaemon() error {
	bin, err := Binary()
	if err != nil {
		return err
	}
	cmd := exec.Command(bin, "daemon")
	cmd.Stdin, cmd.Stdout = nil, nil
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("starting daemon (%s daemon): %w", bin, err)
	}
	return nil
}

func (c *Client) readLoop() {
	defer func() {
		close(c.done)
		c.mu.Lock()
		for id, ch := range c.pending {
			close(ch)
			delete(c.pending, id)
		}
		c.mu.Unlock()
		close(c.events)
	}()
	for {
		payload, err := proto.ReadFrame(c.nc)
		if err != nil {
			c.mu.Lock()
			c.err = err
			c.mu.Unlock()
			return
		}
		env, err := proto.PeekType(payload)
		if err != nil {
			continue
		}
		if env.Re != nil {
			c.mu.Lock()
			ch, ok := c.pending[*env.Re]
			delete(c.pending, *env.Re)
			c.mu.Unlock()
			if ok {
				ch <- payload
				continue
			}
		}
		select {
		case c.events <- payload:
		case <-time.After(5 * time.Second):
			// Consumer is stuck; drop rather than wedge the connection.
		}
	}
}

// Events returns pushed events (and unmatched replies). Closed on disconnect.
func (c *Client) Events() <-chan []byte { return c.events }

// Done is closed when the connection ends.
func (c *Client) Done() <-chan struct{} { return c.done }

// RemoteError is an `error` reply from the daemon.
type RemoteError struct{ Message string }

func (e *RemoteError) Error() string { return e.Message }

// Request sends r with a fresh id and waits for the matching reply payload.
// An `error` reply is returned as *RemoteError.
func (c *Client) Request(r *proto.Request) ([]byte, error) {
	c.mu.Lock()
	c.nextID++
	id := c.nextID
	ch := make(chan []byte, 1)
	c.pending[id] = ch
	c.mu.Unlock()
	r.ID = proto.Int64(id)
	if err := c.Send(r); err != nil {
		return nil, err
	}
	select {
	case payload, ok := <-ch:
		if !ok {
			return nil, c.closedErr()
		}
		var e proto.Error
		if proto.Decode(payload, &e) == nil && e.Type == "error" {
			return nil, &RemoteError{Message: e.Message}
		}
		return payload, nil
	case <-time.After(30 * time.Second):
		return nil, errors.New("timed out waiting for daemon reply")
	}
}

// Call is Request + decode into out.
func (c *Client) Call(r *proto.Request, out any) error {
	payload, err := c.Request(r)
	if err != nil {
		return err
	}
	if out == nil {
		return nil
	}
	return proto.Decode(payload, out)
}

func (c *Client) closedErr() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.err != nil {
		return fmt.Errorf("connection closed: %w", c.err)
	}
	return errors.New("connection closed")
}

// Send writes r without waiting for a reply.
func (c *Client) Send(r *proto.Request) error {
	b, err := proto.Encode(r)
	if err != nil {
		return err
	}
	c.wmu.Lock()
	defer c.wmu.Unlock()
	return proto.WriteFrame(c.nc, b)
}

// Close closes the connection.
func (c *Client) Close() error { return c.nc.Close() }

// List returns all sessions.
func (c *Client) List() ([]proto.Session, error) {
	var out proto.Sessions
	if err := c.Call(&proto.Request{Type: "list"}, &out); err != nil {
		return nil, err
	}
	return out.Sessions, nil
}
