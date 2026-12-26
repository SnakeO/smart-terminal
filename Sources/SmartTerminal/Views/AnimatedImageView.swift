import AppKit
import SwiftUI

/// Plays an animated `NSImage` (an APNG) — SwiftUI's `Image` shows only the first frame, so
/// the themed "working" clips are hosted in an `NSImageView` with `animates = true`.
struct AnimatedImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.image = image
        // Let the SwiftUI .frame drive the size, not the image's intrinsic one.
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentHuggingPriority(.init(1), for: .vertical)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
        view.animates = true
    }
}
