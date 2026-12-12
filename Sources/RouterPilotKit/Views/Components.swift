import SwiftUI

/// "Label ........ value" line used on every page.
struct InfoRow: View {
    @Environment(\.appDesignTheme) private var theme
    let key: String
    let value: String
    var monospaced: Bool = false
    var sensitive: Bool = false

    init(_ key: String, _ value: String, monospaced: Bool = false, sensitive: Bool = false) {
        self.key = key
        self.value = value
        self.monospaced = monospaced
        self.sensitive = sensitive
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            // Wraps instead of truncating when a live value grows longer.
            valueView
        }
        .font(theme.font(.callout))
        .accessibilityElement(children: sensitive ? .contain : .combine)
    }

    @ViewBuilder private var valueView: some View {
        let display = value.isEmpty ? "—" : value
        let base = Text(display)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        if sensitive {
            if monospaced {
                base.monospacedDigit().sensitiveAddress(value)
            } else {
                base.sensitiveAddress(value)
            }
        } else {
            if monospaced {
                base.monospacedDigit().textSelection(.enabled)
            } else {
                base.textSelection(.enabled)
            }
        }
    }
}

struct Bullet: View {
    @Environment(\.appDesignTheme) private var theme
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
            Text(text)
        }
        .font(theme.font(.callout))
    }
}

/// An orange note and the Cancel/Apply buttons: one line when it fits, the
/// note above the buttons on a narrow screen.
struct ApplyBar<Buttons: View>: View {
    var note: String?
    @ViewBuilder var buttons: Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                noteText
                Spacer()
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                noteText
                HStack {
                    Spacer()
                    buttons
                }
            }
        }
    }

    @ViewBuilder private var noteText: some View {
        if let note {
            Text(note).font(.callout).foregroundStyle(.orange)
        }
    }
}

/// Small caption above a control.
struct FieldLabel: View {
    @Environment(\.appDesignTheme) private var theme
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(theme.font(.caption)).foregroundStyle(.secondary)
    }
}

/// Shown instead of a page body while there is nothing loaded yet.
struct PagePlaceholder: View {
    @Environment(RouterService.self) private var service
    let icon: String

    var body: some View {
        ContentUnavailableView(
            service.connection == .connected ? L("Загружаю…") : L("Нет данных"),
            systemImage: icon,
            description: Text(service.connection == .connected ? "" : PagePlaceholder.connectHint)
        )
        .padding(40)
    }

    #if os(iOS)
    static var connectHint: String { L("Подключитесь к Wi‑Fi роутеру: кнопка состояния вверху справа.") }
    #else
    static var connectHint: String { L("Подключитесь к Wi‑Fi роутеру в разделе «Подключение».") }
    #endif
}

private struct ScreenRefreshKey: EnvironmentKey {
    static let defaultValue: (@Sendable @MainActor () async -> Void)? = nil
}

extension EnvironmentValues {
    var screenRefresh: (@Sendable @MainActor () async -> Void)? {
        get { self[ScreenRefreshKey.self] }
        set { self[ScreenRefreshKey.self] = newValue }
    }
}

private struct ScrollRefreshableModifier: ViewModifier {
    @Environment(\.screenRefresh) private var action

    @ViewBuilder
    func body(content: Content) -> some View {
        if let action {
            content.refreshable {
                await action()
            }
        } else {
            content
        }
    }
}

extension View {
    /// Attaches `.refreshable` directly to a scrollable container (`ScrollView` / `List`)
    /// using the enclosing screen's `screenRefresh` action.
    func screenRefreshable() -> some View {
        modifier(ScrollRefreshableModifier())
    }

    /// Runs `load` when the page appears connected, and once more the first
    /// time the connection comes up if it was down when the page opened.
    func loadWhenConnected(_ load: @escaping () async -> Void) -> some View {
        modifier(LoadWhenConnected(load: load))
    }
}

private struct LoadWhenConnected: ViewModifier {
    @Environment(RouterService.self) private var service
    @State private var loaded = false
    let load: () async -> Void

    func body(content: Content) -> some View {
        content
            .task(id: service.connection) {
                if service.connection == .connected && !loaded {
                    await load()
                    loaded = true
                }
            }
    }
}

/// Simple wrapping HStack for chips.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(LayoutSubview, CGSize)]] = []
        var current: [(LayoutSubview, CGSize)] = []
        var rowW: CGFloat = 0

        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            let needed = current.isEmpty ? sz.width : rowW + spacing + sz.width
            if needed > bounds.width, !current.isEmpty {
                rows.append(current)
                current = [(s, sz)]
                rowW = sz.width
            } else {
                current.append((s, sz))
                rowW = needed
            }
        }
        if !current.isEmpty { rows.append(current) }

        var y = bounds.minY
        for row in rows {
            let totalW = row.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(max(0, row.count - 1))
            let rowH = row.map(\.1.height).max() ?? 0
            var x: CGFloat
            switch alignment {
            case .trailing:
                x = bounds.maxX - totalW
            case .center:
                x = bounds.minX + (bounds.width - totalW) / 2
            default:
                x = bounds.minX
            }
            for (s, sz) in row {
                s.place(at: CGPoint(x: x, y: y + (rowH - sz.height) / 2), proposal: .unspecified)
                x += sz.width + spacing
            }
            y += rowH + spacing
        }
    }
}
