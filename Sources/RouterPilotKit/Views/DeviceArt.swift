import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Product pictures of Apple devices. On Mac the live CoreTypes icon is
/// preferred (`DeviceIdentity.productImage`); both platforms also ship PNGs
/// exported by `scripts/export-device-art.swift` into `Resources/DeviceArt/`
/// so the iPhone build has the same look without a public model-code API.
enum DeviceArt {
    #if os(iOS)
    private static let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 64
        return c
    }()
    #else
    private static let imageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()
    #endif

    /// Same lookup as `RouterArt`: the Mac app is packaged by hand, so
    /// `Bundle.module` may be missing; prefer the embedded kit bundle.
    private static let bundle: Bundle? = {
        let name = "RouterPilot_RouterPilotKit.bundle"
        let bases = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent()]
        for base in bases.compactMap({ $0 }) {
            if let b = Bundle(url: base.appendingPathComponent(name)) { return b }
        }
        return Bundle.module
    }()

    /// Bundled picture for a model code (`Mac16,10`) or family alias (`macmini`).
    static func image(named name: String) -> Image? {
        let key = name.replacingOccurrences(of: ",", with: "_")
        return load(key) ?? load(name.lowercased())
    }

    /// Best picture for a resolved identity: exact code, then family alias.
    static func image(for identity: DeviceIdentity) -> Image? {
        if let code = identity.modelCode, let img = image(named: code) { return img }
        if let alias = familyAlias(identity) { return image(named: alias) }
        // Model text alone (no code yet): still try the family PNG.
        if let model = identity.model {
            if model.hasPrefix("Mac mini") { return image(named: "macmini") }
            if model.hasPrefix("MacBook Air") { return image(named: "macbookair") }
            if model.hasPrefix("MacBook Pro") { return image(named: "macbookpro") }
            if model.hasPrefix("iMac") { return image(named: "imac") }
            if model.hasPrefix("Apple TV") { return image(named: "appletv") }
            if model.hasPrefix("HomePod mini") { return image(named: "homepodmini") }
            if model.hasPrefix("HomePod") { return image(named: "homepod") }
            if model.hasPrefix("iPhone") { return image(named: "iphone") }
            if model.hasPrefix("iPad") { return image(named: "ipad") }
        }
        return nil
    }

    private static func familyAlias(_ id: DeviceIdentity) -> String? {
        if let code = id.modelCode {
            if code.hasPrefix("iPhone") || code.hasPrefix("iPod") { return "iphone" }
            if code.hasPrefix("iPad") { return "ipad" }
            if code.hasPrefix("Watch") { return "applewatch" }
            if code.hasPrefix("AppleTV") { return "appletv" }
            if code.hasPrefix("AudioAccessory") {
                return (id.model?.localizedCaseInsensitiveContains("mini") == true) ? "homepodmini" : "homepod"
            }
            if code.hasPrefix("RealityDevice") { return "visionpro" }
            if code.hasPrefix("MacBookAir") || (id.model?.hasPrefix("MacBook Air") == true) { return "macbookair" }
            if code.hasPrefix("MacBookPro") || (id.model?.hasPrefix("MacBook Pro") == true) { return "macbookpro" }
            if code.hasPrefix("MacBook") { return "macbookair" }
            if code.hasPrefix("Macmini") || (id.model?.hasPrefix("Mac mini") == true) { return "macmini" }
            if code.hasPrefix("iMac") || (id.model?.hasPrefix("iMac") == true) { return "imac" }
            if id.model?.hasPrefix("Mac Studio") == true { return "macstudio" }
            if code.hasPrefix("MacPro") || (id.model?.hasPrefix("Mac Pro") == true) { return "macpro" }
            // New Mac* codes (Mac16,10…): use the readable model name.
            if code.hasPrefix("Mac") {
                if id.model?.hasPrefix("Mac mini") == true { return "macmini" }
                if id.model?.hasPrefix("MacBook Air") == true { return "macbookair" }
                if id.model?.hasPrefix("MacBook Pro") == true { return "macbookpro" }
                if id.model?.hasPrefix("Mac Studio") == true { return "macstudio" }
                if id.model?.hasPrefix("iMac") == true { return "imac" }
            }
        }
        guard id.manufacturer == "Apple" else { return nil }
        switch id.kind {
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .watch: return "applewatch"
        case .streamer: return "appletv"
        case .speaker: return id.model?.localizedCaseInsensitiveContains("mini") == true ? "homepodmini" : "homepod"
        case .laptop: return "macbookpro"
        case .desktop: return id.model?.hasPrefix("Mac mini") == true ? "macmini" : nil
        default: return nil
        }
    }

    private static func load(_ name: String) -> Image? {
        let key = name as NSString
        #if os(iOS)
        if let cached = imageCache.object(forKey: key) {
            return Image(uiImage: cached)
        }
        #else
        if let cached = imageCache.object(forKey: key) {
            return Image(nsImage: cached)
        }
        #endif

        // `.process("Resources")` flattens DeviceArt/ into the kit bundle root.
        guard let url = bundle?.url(forResource: name, withExtension: "png")
                ?? Bundle.module.url(forResource: name, withExtension: "png") else { return nil }
        #if os(iOS)
        guard let ui = UIImage(contentsOfFile: url.path) else { return nil }
        imageCache.setObject(ui, forKey: key)
        return Image(uiImage: ui)
        #else
        guard let ns = NSImage(contentsOf: url) else { return nil }
        imageCache.setObject(ns, forKey: key)
        return Image(nsImage: ns)
        #endif
    }
}

extension DeviceIdentity {
    /// Cross-platform product picture: live CoreTypes icon on Mac when
    /// available, otherwise a PNG from `DeviceArt`. Nil → show the SF Symbol.
    var productPicture: Image? {
        #if os(macOS)
        if let ns = productImage { return Image(nsImage: ns) }
        #endif
        return DeviceArt.image(for: self)
    }
}

/// Product PNG (or CoreTypes image) sized so the full silhouette stays visible —
/// side buttons, Action Button, stands, etc. Never use `scaledToFill` here.
struct ProductPicture: View {
    let image: Image
    var maxWidth: CGFloat = 168
    var maxHeight: CGFloat = 120

    var body: some View {
        image
            .resizable()
            .scaledToFit()
            .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            .accessibilityHidden(true)
    }
}
