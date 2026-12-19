package pane

import (
	"strings"
	"unicode"

	ghostty "go.mitchellh.com/libghostty"
)

// ParseKey maps a W3C KeyboardEvent.code name ("KeyA", "ArrowUp", "F5",
// "BracketLeft") onto libghostty's key enum.
func ParseKey(code string) (ghostty.Key, bool) {
	k, err := ghostty.ParseKey(w3cToSnake(code))
	if err != nil || k == ghostty.KeyUnidentified {
		return ghostty.KeyUnidentified, false
	}
	return k, true
}

// w3cToSnake converts "ArrowUp" → "arrow_up", "Digit0" → "digit_0",
// "KeyA" → "key_a", "F12" → "f12".
func w3cToSnake(code string) string {
	if len(code) >= 2 && code[0] == 'F' && unicode.IsDigit(rune(code[1])) {
		return strings.ToLower(code)
	}
	var b strings.Builder
	prevLetter := false
	for i, r := range code {
		switch {
		case unicode.IsUpper(r):
			if i > 0 {
				b.WriteByte('_')
			}
			b.WriteRune(unicode.ToLower(r))
			prevLetter = true
		case unicode.IsDigit(r):
			if prevLetter {
				b.WriteByte('_')
			}
			b.WriteRune(r)
			prevLetter = false
		default:
			b.WriteRune(r)
			prevLetter = true
		}
	}
	return b.String()
}

// ParseMods maps protocol modifier names to libghostty mods.
func ParseMods(mods []string) ghostty.Mods {
	var m ghostty.Mods
	for _, s := range mods {
		switch strings.ToLower(s) {
		case "shift":
			m |= ghostty.ModShift
		case "ctrl", "control":
			m |= ghostty.ModCtrl
		case "alt", "option":
			m |= ghostty.ModAlt
		case "super", "cmd", "command":
			m |= ghostty.ModSuper
		}
	}
	return m
}

// ParseAction maps "press" / "repeat" / "release".
func ParseAction(s string) ghostty.KeyAction {
	switch s {
	case "release":
		return ghostty.KeyActionRelease
	case "repeat":
		return ghostty.KeyActionRepeat
	default:
		return ghostty.KeyActionPress
	}
}

var punctUnshifted = map[string]rune{
	"Minus": '-', "Equal": '=', "BracketLeft": '[', "BracketRight": ']',
	"Backslash": '\\', "Semicolon": ';', "Quote": '\'', "Backquote": '`',
	"Comma": ',', "Period": '.', "Slash": '/', "Space": ' ',
}

// unshiftedCodepoint returns the US-layout codepoint of a key with no
// modifiers, which the Kitty protocol reports.
func unshiftedCodepoint(code string) rune {
	if len(code) == 4 && strings.HasPrefix(code, "Key") {
		return unicode.ToLower(rune(code[3]))
	}
	if len(code) == 6 && strings.HasPrefix(code, "Digit") {
		return rune(code[5])
	}
	return punctUnshifted[code]
}
