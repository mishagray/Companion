import Foundation

/// Quotes strings for `/bin/sh`.
///
/// Companion launches stdio servers with `/bin/sh -c "<command> <args joined by spaces>"`,
/// so an argument with a space or a shell character changes meaning unless it is quoted.
/// Other clients pass each argument exactly as written, so import quotes them.
enum ShellQuoting {
    private static let safeCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")

    /// Returns `text` unchanged when it is non-empty and uses only safe characters.
    /// Otherwise wraps it in single quotes, replacing each embedded `'` with `'\''`.
    static func quote(_ text: String) -> String {
        if !text.isEmpty, text.unicodeScalars.allSatisfy(safeCharacters.contains) {
            return text
        }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
