import SwiftUI

/// Creates a new UCI `network` interface section via `iface-set` with `create=1`.
public struct InterfaceCreateView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss

    private let onCreated: (String) -> Void

    @State private var name = ""
    @State private var proto = "static"
    @State private var zone = "lan"
    @State private var enabled = false
    @State private var validationError: String?
    @State private var isSaving = false
    @State private var isClosing = false

    private static let protocolOrder = ["dhcp", "static", "dhcpv6", "pppoe"]

    public init(onCreated: @escaping (String) -> Void = { _ in }) {
        self.onCreated = onCreated
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedZone: String {
        zone.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameTaken: Bool {
        let existing = service.status?.interfaces ?? []
        return existing.contains { $0.name == trimmedName }
    }

    private var canSubmit: Bool {
        guard !isSaving,
              service.connection == .connected,
              !service.isBusy,
              Self.canCreate(
                name: trimmedName,
                proto: proto,
                zone: trimmedZone,
                existingNames: (service.status?.interfaces ?? []).map(\.name)
              ) else {
            return false
        }
        return true
    }

    static func canCreate(name: String, proto: String, zone: String, existingNames: [String]) -> Bool {
        guard InterfaceStateRow.isOnePort(name),
              !name.hasPrefix("-"),
              !existingNames.contains(name),
              isValidZone(zone),
              InterfaceEditView.supportedProtocols.contains(proto) else {
            return false
        }
        return true
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Имя интерфейса"), text: $name)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    Picker(L("Протокол"), selection: $proto) {
                        ForEach(Self.protocolOrder, id: \.self) { value in
                            Text(protoLabel(value)).tag(value)
                        }
                    }
                    TextField(L("Зона firewall"), text: $zone)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    Toggle(L("Включён"), isOn: $enabled)
                } footer: {
                    Text(L("После создания интерфейс появится в списке. Параметры адресов и PPPoE можно задать в редакторе."))
                }
                if let validationError {
                    Section {
                        Text(validationError)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(L("Новый интерфейс"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Создать")) { Task { await performCreate() } }
                        .disabled(!canSubmit)
                }
            }
        }
        .commandStatusAlerts(inSheet: true, deferConfirm: isSaving || isClosing)
    }

    private func protoLabel(_ value: String) -> String {
        switch value {
        case "dhcp": return "DHCP (IPv4)"
        case "dhcpv6": return "DHCPv6"
        case "static": return L("Статический IPv4")
        case "pppoe": return "PPPoE"
        default: return value
        }
    }

    static func isValidZone(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        return raw.range(of: "^[a-zA-Z0-9_]{1,16}$", options: .regularExpression) != nil
    }

    @MainActor
    private func performCreate() async {
        validationError = nil
        guard canSubmit else {
            validationError = L("Проверьте имя, протокол и зону.")
            return
        }
        let asked = await service.askToApply(
            description: L("Интерфейс \(trimmedName): новый интерфейс. \(service.applyRollbackNote)")
        )
        guard asked else { return }

        isSaving = true
        defer { isSaving = false }

        let params: [String: String] = [
            "proto": proto,
            "zone": trimmedZone,
            "enabled": enabled ? "1" : "0",
        ]
        let ok = await service.createInterface(name: trimmedName, params: params)
        guard ok else {
            validationError = service.lastError ?? L("Не удалось создать интерфейс")
            return
        }
        await service.loadInterfaces()
        isClosing = true
        onCreated(trimmedName)
        dismiss()
    }
}