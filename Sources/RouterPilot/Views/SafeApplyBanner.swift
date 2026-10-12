import SwiftUI

/// Countdown for changes the router will undo unless the user keeps them.
struct SafeApplyBanner: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        if let p = service.pendingConfirm {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(Int(p.deadline.timeIntervalSince(ctx.date).rounded(.up)), 0)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.title3)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Всё работает? Подтвердите изменения")
                                .font(.headline)
                            Text(p.titles.joined(separator: "\n"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(left > 0
                                 ? "Без подтверждения роутер вернёт прежние настройки через \(left) с."
                                 : "Роутер возвращает прежние настройки…")
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 10) {
                        Button("Вернуть как было") {
                            Task { await service.revertPending() }
                        }
                        Button("Оставить") {
                            Task { await service.confirmPending() }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }
                    .disabled(service.isBusy || left == 0)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(14)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.5), lineWidth: 1)
                )
                .frame(maxWidth: 560)
            }
        }
    }
}
