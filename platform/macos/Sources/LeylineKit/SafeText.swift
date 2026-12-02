import Foundation

/// Text from a workspace is data that anyone with write access to it can set.
/// Before the shell shows it, characters that can change how other text looks
/// are made visible as U+FFFD:
///
/// - control characters (C0 and C1);
/// - the formatting characters that reorder text: bidirectional embeddings,
///   overrides, isolates and marks;
/// - invisible characters that hide text or make two names look the same:
///   zero-width space U+200B, word joiner U+2060, U+FEFF and the tag
///   characters U+E0000 to U+E007F.
///
/// Line and paragraph separators (U+2028, U+2029) break a line: they become a
/// space in one line of text and a line break in a block.
///
/// Zero-width joiner and non-joiner (U+200D, U+200C) are kept: emoji and some
/// scripts need them. Tag characters also form a few regional flag emoji,
/// which therefore show as U+FFFD.
///
/// The CLI replaces control characters and the reordering characters; this
/// list is a superset of it.
public enum SafeText {
    static let replacement: Unicode.Scalar = "\u{FFFD}"

    /// Characters that are replaced, other than control characters.
    static func isHidden(_ v: UInt32) -> Bool {
        switch v {
        case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C:  // reordering
            true
        case 0x200B, 0x2060, 0xFEFF, 0xE0000...0xE007F:  // invisible
            true
        default:
            false
        }
    }

    static func isLineBreak(_ v: UInt32) -> Bool {
        v == 0x0A || v == 0x0D || v == 0x2028 || v == 0x2029
    }

    static func isControl(_ v: UInt32) -> Bool {
        v < 0x20 || (0x7F...0x9F).contains(v)
    }

    /// Text for one line, such as a name, an address or an id. Line breaks,
    /// separators and tabs become spaces; other unsafe characters become
    /// U+FFFD.
    public static func line(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isLineBreak(v) || v == 0x09 {
                out.append(" ")
            } else if isControl(v) || isHidden(v) {
                out.append(replacement)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Text with several lines, such as a note. Line breaks and tabs stay;
    /// `\r\n`, `\r`, U+2028 and U+2029 become `\n`.
    public static func block(_ text: String) -> String {
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n")
        var out = String.UnicodeScalarView()
        for scalar in normalised.unicodeScalars {
            let v = scalar.value
            if isLineBreak(v) {
                out.append("\n")
            } else if v == 0x09 {
                out.append(scalar)
            } else if isControl(v) || isHidden(v) {
                out.append(replacement)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Whether a link in a note may be opened when a person clicks it and
    /// confirms. Only web and mail links are; anything else, such as `file:`,
    /// `ssh:` or an app's own scheme, is never opened from a note.
    public static func mayOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["https", "http", "mailto"].contains(scheme)
    }
}
