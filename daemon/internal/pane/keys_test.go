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

// Without modifyOtherKeys or kitty flags, ⇧↵ / ⌃↵ / ⇧⎋ / ⌥⇧↵ send legacy bytes, not
// CSI 27;m;c~ (which shells print as ";2;13~"). With either mode on, they stay distinct.
func TestShiftEnterLegacyUnlessRequested(t *testing.T) {
	term, err := ghostty.NewTerminal(ghostty.WithSize(80, 24))
	if err != nil {
		t.Fatal(err)
	}
	enc, _ := ghostty.NewKeyEncoder()
	p := &Pane{term: term, enc: enc}
	defer term.Close()
	defer enc.Close()
	enter, _ := ParseKey("Enter")
	esc, _ := ParseKey("Escape")
	for _, c := range []struct {
		key  ghostty.Key
		mods []string
		want string
	}{
		{enter, []string{"shift"}, "\r"},
		{enter, []string{"ctrl"}, "\r"},
		{enter, []string{"shift", "alt"}, "\x1b\r"},
		{esc, []string{"shift"}, "\x1b"},
	} {
		if out := p.encodeLocked(c.key, ParseMods(c.mods), "", ghostty.KeyActionPress, 0); string(out) != c.want {
			t.Errorf("legacy %v = %q, want %q", c.mods, out, c.want)
		}
	}
	shift := ParseMods([]string{"shift"})
	term.VTWrite([]byte("\x1b[>4;2m")) // modifyOtherKeys 2
	if out := p.encodeLocked(enter, shift, "", ghostty.KeyActionPress, 0); string(out) != "\x1b[27;2;13~" {
		t.Errorf("modifyOtherKeys shift-enter = %q", out)
	}
	term.VTWrite([]byte("\x1b[>4;0m\x1b[>1u")) // kitty: disambiguate
	if out := p.encodeLocked(enter, shift, "", ghostty.KeyActionPress, 0); string(out) != "\x1b[13;2u" {
		t.Errorf("kitty shift-enter = %q", out)
	}
}

func TestModifyOtherKeysFallbackParsing(t *testing.T) {
	for in, want := range map[string]string{
		"\x1b[27;2;13~": "\r", "\x1b[27;4;13~": "\x1b\r", "\x1b[27;5;9~": "\t",
	} {
		if out, ok := modifyOtherKeysFallback([]byte(in)); !ok || string(out) != want {
			t.Errorf("%q -> %q %v, want %q", in, out, ok, want)
		}
	}
	for _, in := range []string{"\x1b[A", "\x1b[13;2u", "\x1b[27;x;13~", "\x1b[27;2~", "\r"} {
		if _, ok := modifyOtherKeysFallback([]byte(in)); ok {
			t.Errorf("%q should not be rewritten", in)
		}
	}
}

// Under the kitty protocol nvim uses, ⇧; must arrive as ":" and not as "shift + ;"
// (CSI 59;2u), which nvim ignores. The same goes for characters typed with ⌥.
func TestTypedTextIsSentAsText(t *testing.T) {
	for mode, seq := range map[string]string{
		"legacy": "", "modifyOtherKeys": "\x1b[>4;2m", "kitty 1": "\x1b[>1u", "kitty 3": "\x1b[>3u",
	} {
		t.Run(mode, func(t *testing.T) {
			term, err := ghostty.NewTerminal(ghostty.WithSize(80, 24))
			if err != nil {
				t.Fatal(err)
			}
			defer term.Close()
			enc, err := ghostty.NewKeyEncoder()
			if err != nil {
				t.Fatal(err)
			}
			defer enc.Close()
			p := &Pane{term: term, enc: enc}
			term.VTWrite([]byte(seq))
			for _, c := range []struct {
				code string
				mods []string
				text string
			}{
				{"Semicolon", nil, ";"},
				{"Semicolon", []string{"shift"}, ":"},
				{"Digit1", []string{"shift"}, "!"},
				{"Quote", []string{"shift"}, "\""},
				{"Digit2", []string{"alt"}, "™"},
				{"Digit8", []string{"shift", "alt"}, "°"},
			} {
				key, _ := ParseKey(c.code)
				out := p.encodeLocked(key, ParseMods(c.mods), c.text, ghostty.KeyActionPress, unshiftedCodepoint(c.code))
				if string(out) != c.text {
					t.Errorf("%v %s = %q, want %q", c.mods, c.code, out, c.text)
				}
			}
		})
	}
}

// Shortcuts keep their modifiers under the kitty protocol: they type no text.
func TestShortcutsKeepModifiersInKittyMode(t *testing.T) {
	term, err := ghostty.NewTerminal(ghostty.WithSize(80, 24))
	if err != nil {
		t.Fatal(err)
	}
	defer term.Close()
	enc, err := ghostty.NewKeyEncoder()
	if err != nil {
		t.Fatal(err)
	}
	defer enc.Close()
	p := &Pane{term: term, enc: enc}
	term.VTWrite([]byte("\x1b[>1u"))
	for _, c := range []struct {
		code string
		mods []string
		want string
	}{
		{"KeyA", []string{"ctrl", "shift"}, "\x1b[97;6u"},
		{"Tab", []string{"shift"}, "\x1b[9;2u"},
		{"Enter", []string{"shift"}, "\x1b[13;2u"},
		{"ArrowUp", []string{"shift"}, "\x1b[1;2A"},
	} {
		key, _ := ParseKey(c.code)
		if out := p.encodeLocked(key, ParseMods(c.mods), "", ghostty.KeyActionPress, unshiftedCodepoint(c.code)); string(out) != c.want {
			t.Errorf("%v %s = %q, want %q", c.mods, c.code, out, c.want)
		}
	}
}
