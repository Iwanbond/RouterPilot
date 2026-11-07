import SwiftUI

/// List icon: a cached picture from that device, otherwise the SF Symbol
/// already chosen for its kind.
struct DeviceIconView: View {
    var device: LANDevice
    var identity: DeviceIdentity
    var info: DeviceInfo?
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let url = info?.upnpIconURL, !url.isEmpty, let image = DeviceIconCache.cachedImage(for: url) {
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
        .accessibilityHidden(true)
    }
}
