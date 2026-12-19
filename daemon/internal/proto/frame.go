// Package proto implements the tex wire protocol (see PROTOCOL.md): length-
// prefixed JSON frames over a Unix socket, plus the message types shared by
// the daemon and the CLI.
package proto

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
)

// MaxFrame is the largest frame either side accepts (16 MiB).
const MaxFrame = 16 << 20

// ErrFrameTooLarge is returned when a frame header announces more than MaxFrame bytes.
var ErrFrameTooLarge = errors.New("proto: frame too large")

// WriteFrame writes one frame: a 4-byte big-endian length followed by payload.
// The header and payload go out in a single Write so concurrent writers on
// different connections never interleave partial frames.
func WriteFrame(w io.Writer, payload []byte) error {
	if len(payload) > MaxFrame {
		return ErrFrameTooLarge
	}
	buf := make([]byte, 4+len(payload))
	binary.BigEndian.PutUint32(buf, uint32(len(payload)))
	copy(buf[4:], payload)
	_, err := w.Write(buf)
	return err
}

// ReadFrame reads one frame and returns its payload.
func ReadFrame(r io.Reader) ([]byte, error) {
	var hdr [4]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return nil, err
	}
	n := binary.BigEndian.Uint32(hdr[:])
	if n > MaxFrame {
		return nil, ErrFrameTooLarge
	}
	buf := make([]byte, n)
	if _, err := io.ReadFull(r, buf); err != nil {
		if err == io.EOF {
			err = io.ErrUnexpectedEOF
		}
		return nil, err
	}
	return buf, nil
}

// Encode marshals v as JSON for use as a frame payload.
func Encode(v any) ([]byte, error) {
	b, err := json.Marshal(v)
	if err != nil {
		return nil, fmt.Errorf("proto: encode: %w", err)
	}
	return b, nil
}

// WriteMsg encodes v and writes it as one frame.
func WriteMsg(w io.Writer, v any) error {
	b, err := Encode(v)
	if err != nil {
		return err
	}
	return WriteFrame(w, b)
}

// Envelope is the part of every message needed to route it.
type Envelope struct {
	Type string `json:"type"`
	ID   *int64 `json:"id,omitempty"`
	Re   *int64 `json:"re,omitempty"`
}

// PeekType decodes only the routing fields of a frame payload.
func PeekType(payload []byte) (Envelope, error) {
	var e Envelope
	err := json.Unmarshal(payload, &e)
	return e, err
}
