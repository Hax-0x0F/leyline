// A window that shows a helper's IOSurface as a layer's contents, and a
// line of status under it. Main thread only.
import AppKit
import IOSurface
import QuartzCore

@MainActor
final class SessionWindow {
    let window: NSWindow
    private let picture = NSView()
    private let status = NSTextField(labelWithString: "Connecting")
    private var surfaces: [IOSurface] = []
    private(set) var shownFrames = 0
    private(set) var firstFrameAt: Double?
    var onInput: ((String) -> Void)?

    init(title: String) {
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1024, height: 800),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        let root = NSView()
        picture.wantsLayer = true
        picture.layer?.backgroundColor = NSColor.black.cgColor
        picture.layer?.contentsGravity = .resizeAspect
        picture.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        status.lineBreakMode = .byTruncatingTail
        root.addSubview(picture)
        root.addSubview(status)
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            picture.topAnchor.constraint(equalTo: root.topAnchor),
            status.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 8),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
    }

    func setSurfaces(_ s: [IOSurface]) { surfaces = s }

    /// Shows surface `index`. The helper writes the two in turn, so a new
    /// object is set each time and Core Animation draws it.
    func show(surface index: Int, at t: Double) {
        guard index < surfaces.count else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.layer?.contents = surfaces[index]
        CATransaction.commit()
        shownFrames += 1
        if firstFrameAt == nil { firstFrameAt = t }
    }

    var hasPicture: Bool { picture.layer?.contents != nil }

    func setStatus(_ text: String) { status.stringValue = text }
    var statusText: String { status.stringValue }

    func close() { window.close() }
}

/// Reads one BGRA pixel of a surface, for checks.
func pixel(_ s: IOSurface, x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let p = s.baseAddress.advanced(by: y * s.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
    return (p[0], p[1], p[2], p[3])
}
