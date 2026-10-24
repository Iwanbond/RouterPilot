import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Product pictures of supported routers, shipped in the package bundle.
public enum RouterArt {
    /// `Bundle.module` traps when the bundle is missing, and the Mac app is
    /// packaged by hand; look it up so a missing picture is only a fallback.
    private static let bundle: Bundle? = {
        let name = "RouterPilot_RouterPilotKit.bundle"
        let bases = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent()]
        for base in bases.compactMap({ $0 }) {
            if let b = Bundle(url: base.appendingPathComponent(name)) { return b }
        }
        return nil
    }()

    private static let ax6000: Image? = load("RouterAX6000")

    /// The picture for a model string from the router, nil when we have none.
    public static func image(for model: String) -> Image? {
        let m = model.lowercased()
        if m.contains("ax6000"), !m.contains("redmi") { return ax6000 }
        return nil
    }

    private static func load(_ name: String) -> Image? {
        guard let url = bundle?.url(forResource: name, withExtension: "png") else { return nil }
        #if os(iOS)
        return UIImage(contentsOfFile: url.path).map { Image(uiImage: $0) }
        #else
        return NSImage(contentsOf: url).map { Image(nsImage: $0) }
        #endif
    }
}
