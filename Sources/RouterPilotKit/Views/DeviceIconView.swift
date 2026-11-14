import SwiftUI

/// List icon: a cached picture from that device, otherwise the SF Symbol
/// already chosen for its kind.
struct DeviceIconView: View {
    var device: LANDevice
    var identity: DeviceIdentity
    var info: DeviceInfo?
    var size: CGFloat = 22

    @State private var diskImage: Image?

    var body: some View {
        let url = info?.upnpIconURL ?? ""
        let image = !url.isEmpty ? (DeviceIconCache.cachedImage(for: url) ?? diskImage) : nil
        Group {
            if let image {
                image
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: identity.symbol)
                    .font(.system(size: size * 0.7, weight: .semibold))
                    .foregroundStyle(device.online ? Color.accentColor : Color.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard !url.isEmpty, DeviceIconCache.cachedImage(for: url) == nil else {
                diskImage = nil
                return
            }
            diskImage = await DeviceIconCache.loadCachedImage(for: url)
        }
        .accessibilityHidden(true)
    }
}
