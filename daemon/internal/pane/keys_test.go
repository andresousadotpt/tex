package pane

import (
	"bytes"
	"testing"

	ghostty "go.mitchellh.com/libghostty"
)

func TestParseKeyW3CNames(t *testing.T) {
	for code, want := range map[string]ghostty.Key{
		"KeyA": ghostty.KeyA, "Digit0": ghostty.KeyDigit0, "ArrowUp": ghostty.KeyArrowUp,
		"PageDown": ghostty.KeyPageDown, "F12": ghostty.KeyF12, "BracketLeft": ghostty.KeyBracketLeft,
		"Enter": ghostty.KeyEnter, "Backquote": ghostty.KeyBackquote, "Space": ghostty.KeySpace,
	} {
		if got, ok := ParseKey(code); !ok || got != want {
			t.Errorf("ParseKey(%q) = %v, %v", code, got, ok)
		}
	}
	if _, ok := ParseKey("NoSuchKey"); ok {
		t.Error("unknown key should not parse")
	}
}

// The encoder follows terminal modes: DECCKM switches arrows to SS3.
func TestKeyEncodingFollowsModes(t *testing.T) {
	term, err := ghostty.NewTerminal(ghostty.WithSize(80, 24))
	if err != nil {
		t.Fatal(err)
	}
	enc, _ := ghostty.NewKeyEncoder()
	p := &Pane{term: term, enc: enc}
	defer term.Close()
	defer enc.Close()
	up, _ := ParseKey("ArrowUp")
	if out := p.encodeLocked(up, 0, "", ghostty.KeyActionPress, 0); !bytes.Equal(out, []byte("\x1b[A")) {
		t.Fatalf("normal up = %q", out)
	}
	term.VTWrite([]byte("\x1b[?1h"))
	if out := p.encodeLocked(up, 0, "", ghostty.KeyActionPress, 0); !bytes.Equal(out, []byte("\x1bOA")) {
		t.Fatalf("app-cursor up = %q", out)
	}
	c, _ := ParseKey("KeyC")
	if out := p.encodeLocked(c, ParseMods([]string{"ctrl"}), "c", ghostty.KeyActionPress, 'c'); !bytes.Equal(out, []byte{0x03}) {
		t.Fatalf("ctrl-c = %q", out)
	}
}
