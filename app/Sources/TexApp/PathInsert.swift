import Foundation

// Insert Path (⌃⌘I, Rex `pane.insert_path`): chosen paths go to the pane as one paste.

enum ShellQuote {
    private static let safe = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")

    /// The word unchanged if every character is shell-safe, otherwise single-quoted
    /// (`'` becomes `'\''`). Works in sh, bash, zsh and fish.
    static func quote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        if s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Quoted paths separated by spaces, plus a trailing space so the next word can follow
    /// (as dropping files on Terminal does). Empty for no paths.
    static func insertionText(_ paths: [String]) -> String {
        paths.isEmpty ? "" : paths.map(quote).joined(separator: " ") + " "
    }
}
