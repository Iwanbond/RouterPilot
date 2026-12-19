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

/// Pure row-wrapping geometry shared by `FlowRow` and unit tests.
struct FlowRowLayoutMath {
    struct Placement: Equatable {
        let index: Int
        let origin: CGPoint
        let size: CGSize
    }

    static func measure(
        sizes: [CGSize],
        maxWidth: CGFloat?,
        spacing: CGFloat
    ) -> CGSize {
        guard !sizes.isEmpty else { return .zero }
        let limit = maxWidth.map { max(0, $0) } ?? .infinity
        var rowW: CGFloat = 0
        var rowH: CGFloat = 0
        var maxRowW: CGFloat = 0
        var totalH: CGFloat = 0
        var hasRowItem = false

        for raw in sizes {
            let w = limit.isFinite ? min(raw.width, limit) : raw.width
            let h = raw.height
            let needed = hasRowItem ? (rowW + spacing + w) : w
            if hasRowItem && needed > limit {
                maxRowW = max(maxRowW, rowW)
                totalH += rowH + spacing
                rowW = w
                rowH = h
            } else {
                rowW = needed
                rowH = max(rowH, h)
                hasRowItem = true
            }
        }
        maxRowW = max(maxRowW, rowW)
        totalH += rowH
        let resolvedW = limit.isFinite ? min(maxRowW, limit) : maxRowW
        return CGSize(width: resolvedW, height: totalH)
    }

    static func place(
        sizes: [CGSize],
        in bounds: CGRect,
        spacing: CGFloat,
        alignment: HorizontalAlignment
    ) -> [Placement] {
        guard !sizes.isEmpty else { return [] }
        let limit = max(0, bounds.width)
        var rows: [[(Int, CGSize)]] = []
        var current: [(Int, CGSize)] = []
        var rowW: CGFloat = 0

        for (index, raw) in sizes.enumerated() {
            let clamped = CGSize(width: min(raw.width, limit), height: raw.height)
            let needed = current.isEmpty ? clamped.width : (rowW + spacing + clamped.width)
            if needed > limit, !current.isEmpty {
                rows.append(current)
                current = [(index, clamped)]
                rowW = clamped.width
            } else {
                current.append((index, clamped))
                rowW = needed
            }
        }
        if !current.isEmpty { rows.append(current) }

        var result: [Placement] = []
        result.reserveCapacity(sizes.count)
        var y = bounds.minY
        for row in rows {
            let totalW = row.reduce(CGFloat(0)) { $0 + $1.1.width } + spacing * CGFloat(max(0, row.count - 1))
            let rowH = row.map(\.1.height).max() ?? 0
            var x: CGFloat
            switch alignment {
            case .trailing:
                x = max(bounds.minX, bounds.maxX - totalW)
            case .center:
                x = max(bounds.minX, bounds.minX + (bounds.width - totalW) / 2)
            default:
                x = bounds.minX
            }
            for (index, sz) in row {
                let origin = CGPoint(x: x, y: y + (rowH - sz.height) / 2)
                result.append(Placement(index: index, origin: origin, size: sz))
                x += sz.width + spacing
            }
            y += rowH + spacing
        }
        return result
    }
}

/// Simple wrapping HStack for chips.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width.map { max(0, $0) }
        let childProposal = ProposedViewSize(width: limit, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(childProposal) }
        return FlowRowLayoutMath.measure(sizes: sizes, maxWidth: limit, spacing: spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let limit = max(0, bounds.width)
        let childProposal = ProposedViewSize(width: limit, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(childProposal) }
        let placements = FlowRowLayoutMath.place(
            sizes: sizes,
            in: bounds,
            spacing: spacing,
            alignment: alignment
        )
        for placement in placements {
            subviews[placement.index].place(
                at: placement.origin,
                proposal: ProposedViewSize(width: placement.size.width, height: placement.size.height)
            )
        }
    }
}

/// Compact badge shown while Demo Mode is active.
struct DemoModeBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
                .font(.caption2.weight(.semibold))
            Text(L("Демо"))
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.orange.opacity(0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.5))
        .accessibilityLabel(L("Демо-режим"))
        .accessibilityIdentifier("demo.badge")
    }
}
