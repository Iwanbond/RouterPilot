import SwiftUI

/// Bottom sheet ("curtain") shown before creating/editing an Xray interface with
/// inappropriate parameters or on repeated `xray-apply` when router UCI has drifted (#71).
public struct XrayParameterFixSheet: View {
    public let audit: XrayParameterAudit
    public let onCancel: () -> Void
    public let onApply: (XrayCorrectParameters) -> Void

    public init(
        audit: XrayParameterAudit,
        onCancel: @escaping () -> Void,
        onApply: @escaping (XrayCorrectParameters) -> Void
    ) {
        self.audit = audit
        self.onCancel = onCancel
        self.onApply = onApply
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L("Неподходящие параметры Xray"), systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text(L("С текущими параметрами интерфейс «\(audit.interfaceName)» не будет работать. Его можно применить только с корректными настройками Xray через Safe Apply."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let overlap = audit.overlap {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(L("Пересечение подсети /30"), systemImage: "network.slash")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.red)
                            Text(L("Интерфейсы «\(overlap.xrayInterface)» (\(overlap.xraySubnet)) и «\(overlap.otherInterface)» (\(overlap.otherSubnet)) пересекаются. Будет предложен свободный адрес \(audit.proposed.cidr)."))
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if !audit.issues.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("Что не подходит"))
                                .font(.subheadline.weight(.semibold))
                            ForEach(Array(audit.issues.enumerated()), id: \.offset) { _, issue in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.red)
                                        .font(.caption)
                                        .padding(.top, 2)
                                    Text(issue.localizedDescription)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Будут применены корректные параметры"))
                            .font(.subheadline.weight(.semibold))
                        paramRow(L("Протокол"), audit.proposed.proto)
                        paramRow(L("Устройство"), audit.proposed.device)
                        paramRow(L("Адрес"), "\(audit.proposed.cidr) (\(audit.proposed.netmask)), \(L("без шлюза"))")
                        paramRow(L("Маршрутизация"), "defaultroute=0, peerdns=0, \(L("таблица")) \(audit.proposed.table)")
                        paramRow(L("Файрвол"), "\(L("зона")) \(audit.proposed.zone) (masq, mtu_fix), lan → vpn")
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
            }
            .navigationTitle(L("Параметры Xray"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .inlineToolbarTitleAlignment()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена"), role: .cancel) {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if #available(iOS 26.0, macOS 26.0, *) {
                        Button(role: .confirm) {
                            onApply(audit.proposed)
                        }
                    } else {
                        Button(L("Применить")) {
                            onApply(audit.proposed)
                        }
                        .primaryActionButtonStyle()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
    }

    private func paramRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .multilineTextAlignment(.trailing)
        }
    }
}
