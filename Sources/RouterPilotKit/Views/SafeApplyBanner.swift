import SwiftUI

/// Countdown for changes the router will undo unless the user keeps them.
public struct SafeApplyBanner: View {
    @Environment(RouterService.self) private var service

    public init() {}

    public var body: some View {
        if let p = service.pendingConfirm {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(Int(p.deadline.timeIntervalSince(ctx.date).rounded(.up)), 0)
                let pendingId = p.id
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.title3)
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Всё работает? Подтвердите изменения")
                                .font(.headline)
                                .foregroundStyle(.primary)

                            if !p.titles.isEmpty {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(p.titles, id: \.self) { title in
                                        Text("• \(title)")
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }

                            Text(left > 0
                                 ? "Без подтверждения роутер вернёт прежние настройки через \(left) с."
                                 : "Роутер возвращает прежние настройки…")
                                .font(.footnote.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        Button("Вернуть как было") {
                            Task { await service.revertPending(id: pendingId) }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("safeApply.revert")

                        Button("Всё работает") {
                            Task { await service.confirmPending(id: pendingId) }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("safeApply.confirm")
                    }
                    .disabled(service.isBusy || left == 0)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
                .frame(maxWidth: 560)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Подтверждение изменений Safe Apply")
                .accessibilityValue("Осталось \(left) с. Изменения: \(p.titles.joined(separator: ", "))")
            }
        }
    }
}
