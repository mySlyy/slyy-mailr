#if os(macOS)
import SwiftUI
import AppKit

/// A mail's image at full resolution in its own window (one click on it in a mail): ⌘+ / ⌘− zoom, ⌘0 back to 100 %,
/// Esc closes.
enum ImageViewer {
    @MainActor private static var windows: [NSWindow] = []

    /// Shows the image at `src`: a data: URL (inline images), or http(s) for a mail whose images are allowed.
    @MainActor static func open(_ src: String) {
        guard let url = URL(string: src), let scheme = url.scheme?.lowercased(), ["data", "http", "https"].contains(scheme) else { return }
        Task { @MainActor in
            let data = scheme == "data" ? try? Data(contentsOf: url) : try? await URLSession(configuration: .ephemeral).data(from: url).0
            if let data, let image = NSImage(data: data) { show(image) }
        }
    }

    @MainActor static func show(_ image: NSImage) {
        // Full resolution: one image pixel per point at 100 %.
        let rep = image.representations.first
        let size = rep.map { $0.pixelsWide > 0 ? NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) : image.size } ?? image.size
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let frame = NSRect(x: 0, y: 0, width: min(max(size.width, 320), screen.width * 0.9), height: min(max(size.height, 240), screen.height * 0.9))
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Image")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ImageViewerView(image: image, size: size) { [weak window] in window?.close() })
        window.center()
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated { windows.removeAll { $0 === window } }
        }
        window.makeKeyAndOrderFront(nil)
    }
}

struct ImageViewerView: View {
    let image: NSImage
    let size: NSSize
    let close: () -> Void
    @State private var zoom: CGFloat = 1
    static let steps: [CGFloat] = [0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8]

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Image(nsImage: image).resizable().interpolation(zoom > 1 ? .none : .high).frame(width: size.width * zoom, height: size.height * zoom)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottomTrailing) {
            Text(verbatim: "\(Int((zoom * 100).rounded())) %").font(Slyy.font(12)).padding(6).background(.regularMaterial).padding(10)
        }
        .background { // the keys, without visible buttons
            Group {
                Button("Zoom In") { step(up: true) }.keyboardShortcut("+", modifiers: .command)
                Button("Zoom In") { step(up: true) }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { step(up: false) }.keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { zoom = 1 }.keyboardShortcut("0", modifiers: .command)
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    func step(up: Bool) {
        zoom = up ? Self.steps.first(where: { $0 > zoom + 0.001 }) ?? zoom : Self.steps.last(where: { $0 < zoom - 0.001 }) ?? zoom
    }
}
#endif
