package proto

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"testing"
)

func TestFrameRoundTrip(t *testing.T) {
	var buf bytes.Buffer
	msgs := []any{
		Request{Type: "hello", ID: Int64(1), Version: 1, Client: "cli"},
		Request{Type: "input", PaneID: "p_1", Data: []byte("echo hi\n")},
	}
	for _, m := range msgs {
		if err := WriteMsg(&buf, m); err != nil {
			t.Fatal(err)
		}
	}
	// Header is a 4-byte big-endian length.
	first := buf.Bytes()
	n := binary.BigEndian.Uint32(first[:4])
	var probe map[string]any
	if err := json.Unmarshal(first[4:4+n], &probe); err != nil || probe["type"] != "hello" {
		t.Fatalf("first frame payload: %v %v", probe, err)
	}

	p, err := ReadFrame(&buf)
	if err != nil {
		t.Fatal(err)
	}
	env, _ := PeekType(p)
	if env.Type != "hello" || env.ID == nil || *env.ID != 1 {
		t.Fatalf("envelope %+v", env)
	}
	p, err = ReadFrame(&buf)
	if err != nil {
		t.Fatal(err)
	}
	var r Request
	if err := Decode(p, &r); err != nil {
		t.Fatal(err)
	}
	if string(r.Data) != "echo hi\n" || r.PaneID != "p_1" {
		t.Fatalf("decoded %+v", r)
	}
	// data is base64 on the wire.
	if !bytes.Contains(p, []byte(`"data":"ZWNobyBoaQo="`)) {
		t.Fatalf("data not base64: %s", p)
	}
	if _, err := ReadFrame(&buf); err != io.EOF {
		t.Fatalf("want EOF, got %v", err)
	}
}

func TestFrameLimits(t *testing.T) {
	var hdr [4]byte
	binary.BigEndian.PutUint32(hdr[:], MaxFrame+1)
	if _, err := ReadFrame(bytes.NewReader(hdr[:])); !errors.Is(err, ErrFrameTooLarge) {
		t.Fatalf("want ErrFrameTooLarge, got %v", err)
	}
	binary.BigEndian.PutUint32(hdr[:], 10)
	if _, err := ReadFrame(bytes.NewReader(append(hdr[:], 'x'))); !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Fatalf("want ErrUnexpectedEOF, got %v", err)
	}
	if err := WriteFrame(io.Discard, make([]byte, MaxFrame+1)); !errors.Is(err, ErrFrameTooLarge) {
		t.Fatalf("want ErrFrameTooLarge on write, got %v", err)
	}
}

func TestUnknownFieldsIgnoredAndNullExitCode(t *testing.T) {
	var r Request
	if err := Decode([]byte(`{"type":"list","id":3,"future_field":{"x":1}}`), &r); err != nil {
		t.Fatal(err)
	}
	if r.Type != "list" || *r.ID != 3 {
		t.Fatalf("%+v", r)
	}
	b, _ := json.Marshal(Pane{ID: "p_1"})
	if !bytes.Contains(b, []byte(`"exit_code":null`)) {
		t.Fatalf("exit_code must be present as null: %s", b)
	}
}
