import AppKit
import LeylineFFI
import SwiftUI

/// The seven colour names of a space, location or resource as this shell
/// shows them (ADR 0033, section 4). The system colours have light, dark and
/// increased contrast variants (HIG, Color). A colour has no meaning, and
/// every place that offers or names one says it in words.
extension Colour {
    static let all: [Colour] = [.red, .orange, .yellow, .green, .blue, .purple, .grey]

    var system: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .grey: .systemGray
        }
    }

    var name: String {
        switch self {
        case .red: LO("Red")
        case .orange: LO("Orange")
        case .yellow: LO("Yellow")
        case .green: LO("Green")
        case .blue: LO("Blue")
        case .purple: LO("Purple")
        case .grey: LO("Grey")
        }
    }

    /// The name in the workspace's files, for the Debug bridge.
    var fileName: String { String(describing: self) }

    /// A square of the colour for a menu item. Not a template image, so a
    /// menu keeps its colour; not round, which in the sidebar means
    /// reachability.
    var swatch: NSImage {
        let color = system
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// The Colour pop-up of a form. `none` says what no colour of its own means
/// for this object.
struct ColourPicker: View {
    @Binding var colour: Colour?
    let none: String

    var body: some View {
        Picker(LO("Colour"), selection: $colour) {
            Text(none).tag(Colour?.none)
            Divider()
            ForEach(Colour.all, id: \.self) { c in
                Label {
                    Text(c.name)
                } icon: {
                    Image(nsImage: c.swatch)
                }
                .labelStyle(.titleAndIcon)
                .tag(Colour?.some(c))
            }
        }
    }
}
