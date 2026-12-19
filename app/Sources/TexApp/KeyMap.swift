import AppKit
import Carbon.HIToolbox

/// macOS virtual key codes → W3C `KeyboardEvent.code` names (physical keys).
enum KeyMap {
    static let codes: [UInt16: String] = {
        var m: [UInt16: String] = [
            UInt16(kVK_ANSI_A): "KeyA", UInt16(kVK_ANSI_B): "KeyB", UInt16(kVK_ANSI_C): "KeyC",
            UInt16(kVK_ANSI_D): "KeyD", UInt16(kVK_ANSI_E): "KeyE", UInt16(kVK_ANSI_F): "KeyF",
            UInt16(kVK_ANSI_G): "KeyG", UInt16(kVK_ANSI_H): "KeyH", UInt16(kVK_ANSI_I): "KeyI",
            UInt16(kVK_ANSI_J): "KeyJ", UInt16(kVK_ANSI_K): "KeyK", UInt16(kVK_ANSI_L): "KeyL",
            UInt16(kVK_ANSI_M): "KeyM", UInt16(kVK_ANSI_N): "KeyN", UInt16(kVK_ANSI_O): "KeyO",
            UInt16(kVK_ANSI_P): "KeyP", UInt16(kVK_ANSI_Q): "KeyQ", UInt16(kVK_ANSI_R): "KeyR",
            UInt16(kVK_ANSI_S): "KeyS", UInt16(kVK_ANSI_T): "KeyT", UInt16(kVK_ANSI_U): "KeyU",
            UInt16(kVK_ANSI_V): "KeyV", UInt16(kVK_ANSI_W): "KeyW", UInt16(kVK_ANSI_X): "KeyX",
            UInt16(kVK_ANSI_Y): "KeyY", UInt16(kVK_ANSI_Z): "KeyZ",
            UInt16(kVK_ANSI_0): "Digit0", UInt16(kVK_ANSI_1): "Digit1", UInt16(kVK_ANSI_2): "Digit2",
            UInt16(kVK_ANSI_3): "Digit3", UInt16(kVK_ANSI_4): "Digit4", UInt16(kVK_ANSI_5): "Digit5",
            UInt16(kVK_ANSI_6): "Digit6", UInt16(kVK_ANSI_7): "Digit7", UInt16(kVK_ANSI_8): "Digit8",
            UInt16(kVK_ANSI_9): "Digit9",
            UInt16(kVK_Return): "Enter", UInt16(kVK_ANSI_KeypadEnter): "Enter",
            UInt16(kVK_Tab): "Tab", UInt16(kVK_Delete): "Backspace", UInt16(kVK_Escape): "Escape",
            UInt16(kVK_Space): "Space",
            UInt16(kVK_UpArrow): "ArrowUp", UInt16(kVK_DownArrow): "ArrowDown",
            UInt16(kVK_LeftArrow): "ArrowLeft", UInt16(kVK_RightArrow): "ArrowRight",
            UInt16(kVK_Home): "Home", UInt16(kVK_End): "End",
            UInt16(kVK_PageUp): "PageUp", UInt16(kVK_PageDown): "PageDown",
            UInt16(kVK_ForwardDelete): "Delete", UInt16(kVK_Help): "Insert",
            UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
            UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
            UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
            UInt16(kVK_ANSI_Minus): "Minus", UInt16(kVK_ANSI_Equal): "Equal",
            UInt16(kVK_ANSI_LeftBracket): "BracketLeft", UInt16(kVK_ANSI_RightBracket): "BracketRight",
            UInt16(kVK_ANSI_Backslash): "Backslash", UInt16(kVK_ANSI_Semicolon): "Semicolon",
            UInt16(kVK_ANSI_Quote): "Quote", UInt16(kVK_ANSI_Grave): "Backquote",
            UInt16(kVK_ANSI_Comma): "Comma", UInt16(kVK_ANSI_Period): "Period",
            UInt16(kVK_ANSI_Slash): "Slash",
            UInt16(kVK_ISO_Section): "IntlBackslash",
        ]
        // Keypad keys map to their main-keyboard equivalents (v1 has no Numpad* names).
        let pad: [(Int, String)] = [
            (kVK_ANSI_Keypad0, "Digit0"), (kVK_ANSI_Keypad1, "Digit1"), (kVK_ANSI_Keypad2, "Digit2"),
            (kVK_ANSI_Keypad3, "Digit3"), (kVK_ANSI_Keypad4, "Digit4"), (kVK_ANSI_Keypad5, "Digit5"),
            (kVK_ANSI_Keypad6, "Digit6"), (kVK_ANSI_Keypad7, "Digit7"), (kVK_ANSI_Keypad8, "Digit8"),
            (kVK_ANSI_Keypad9, "Digit9"), (kVK_ANSI_KeypadDecimal, "Period"),
            (kVK_ANSI_KeypadMinus, "Minus"), (kVK_ANSI_KeypadDivide, "Slash"),
            (kVK_ANSI_KeypadEquals, "Equal"),
        ]
        for (k, v) in pad { m[UInt16(k)] = v }
        return m
    }()

    static func code(for event: NSEvent) -> String? { codes[event.keyCode] }

    static func mods(_ flags: NSEvent.ModifierFlags) -> [String] {
        var m: [String] = []
        if flags.contains(.shift) { m.append("shift") }
        if flags.contains(.control) { m.append("ctrl") }
        if flags.contains(.option) { m.append("alt") }
        if flags.contains(.command) { m.append("super") }
        return m
    }

    /// Drops text the daemon's encoder should derive itself: control characters and
    /// AppKit's private-use function-key characters (U+F700…).
    static func cleanText(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        for u in s.unicodeScalars {
            if u.value < 0x20 || u.value == 0x7F || (0xF700...0xF8FF).contains(u.value) { return nil }
        }
        return s
    }
}
