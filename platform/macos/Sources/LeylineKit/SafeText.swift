import Foundation

/// Text from a workspace is data that anyone with write access to it can set.
/// Before the shell shows it, characters that can change how other text looks
/// are made visible: control characters and the Unicode formatting characters
/// that reorder text (bidirectional overrides and isolates). The CLI does the
/// same for the terminal.
public enum SafeText {
    /// Characters that reorder the text around them.
    static let bidiControls: Set<UInt32> = [
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,  // embeddings and overrides
        0x2066, 0x2067, 0x2068, 0x2069,  // isolates
        0x200E, 0x200F, 0x061C,  // marks
    ]

    static let replacement: Unicode.Scalar = "\u{FFFD}"

    private static func isUnsafe(_ scalar: Unicode.Scalar, keepLines: Bool) -> Bool {
        let v = scalar.value
        if keepLines, v == 0x0A || v == 0x09 { return false }
        if v < 0x20 || (0x7F...0x9F).contains(v) { return true }
        return bidiControls.contains(v)
    }

    /// Text for one line, such as a name, an address or an id. Line breaks and
    /// tabs become spaces; other control and reordering characters become
    /// U+FFFD.
    public static func line(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0D, 0x09: out.append(" ")
            default: out.append(isUnsafe(scalar, keepLines: false) ? replacement : scalar)
            }
        }
        return String(out)
    }

    /// Text with several lines, such as a note. Line breaks and tabs stay;
    /// `\r\n` and `\r` become `\n`.
    public static func block(_ text: String) -> String {
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out = String.UnicodeScalarView()
        for scalar in normalised.unicodeScalars {
            out.append(isUnsafe(scalar, keepLines: true) ? replacement : scalar)
        }
        return String(out)
    }

    /// Whether a link in a note may be opened when a person clicks it. Only
    /// web and mail links are; anything else, such as `file:`, `ssh:` or an
    /// app's own scheme, is never opened from a note.
    public static func mayOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["https", "http", "mailto"].contains(scheme)
    }
}
