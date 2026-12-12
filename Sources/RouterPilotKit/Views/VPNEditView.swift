import SwiftUI

public struct VPNEditView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public let vpn: String

    @State private var addressValue: String
    @State private var endpointValue: String
    @State private var privateKeyValue: String
    @State private var privateKeyRevealed = false
    @State private var presharedKeyValue: String
    @State private var presharedKeyRevealed = false
    @State private var peerPublicKeyValue: String

    // Obfuscation parameters
    @State private var jcValue: String
    @State private var jminValue: String
    @State private var jmaxValue: String
    @State private var s1Value: String
    @State private var s2Value: String
    @State private var h1Value: String
    @State private var h2Value: String
    @State private var h3Value: String
    @State private var h4Value: String

    @State private var copiedKey = false
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isClosing = false

    public var address: String { addressValue }
    public var endpoint: String { endpointValue }
    public var privateKey: String { privateKeyValue }
    public var presharedKey: String { presharedKeyValue }
    public var peerPublicKey: String { peerPublicKeyValue }
    public var jc: String { jcValue }
    public var jmin: String { jminValue }
    public var jmax: String { jmaxValue }
    public var s1: String { s1Value }
    public var s2: String { s2Value }
    public var h1: String { h1Value }
    public var h2: String { h2Value }
    public var h3: String { h3Value }
    public var h4: String { h4Value }

    public init(
        vpn: String,
        initialConfig: AWGConfig? = nil,
        address: String? = nil,
        endpoint: String? = nil,
        privateKey: String? = nil,
        presharedKey: String? = nil,
        peerPublicKey: String? = nil,
        jc: String? = nil,
        jmin: String? = nil,
        jmax: String? = nil,
        s1: String? = nil,
        s2: String? = nil,
        h1: String? = nil,
        h2: String? = nil,
        h3: String? = nil,
        h4: String? = nil
    ) {
        self.vpn = vpn
        _addressValue = State(initialValue: address ?? initialConfig?.address ?? "")
        _endpointValue = State(initialValue: endpoint ?? initialConfig?.endpoint ?? "")
        _privateKeyValue = State(initialValue: privateKey ?? "")
        _presharedKeyValue = State(initialValue: presharedKey ?? "")
        _peerPublicKeyValue = State(initialValue: peerPublicKey ?? initialConfig?.publicKey ?? "")
        _jcValue = State(initialValue: jc ?? initialConfig?.jc ?? "4")
        _jminValue = State(initialValue: jmin ?? "40")
        _jmaxValue = State(initialValue: jmax ?? "70")
        _s1Value = State(initialValue: s1 ?? "15")
        _s2Value = State(initialValue: s2 ?? "20")
        _h1Value = State(initialValue: h1 ?? "1")
        _h2Value = State(initialValue: h2 ?? "2")
        _h3Value = State(initialValue: h3 ?? "3")
        _h4Value = State(initialValue: h4 ?? "4")
    }

    public var derivedPublicKey: String? {
        AWGConfig.derivePublicKey(fromPrivateKeyBase64: privateKey)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let err = errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(err)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    connectionSection
                    keysSection
                    obfuscationSection
                }
                .pagePadding()
            }
            .pageBackground()
            .navigationTitle(L("Настройки VPN \(vpn)"))
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) {
                        requestDismiss()
                    }
                    .tint(.red)
                    .disabled(isSaving || isClosing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Group {
                        if #available(iOS 26.0, macOS 26.0, *) {
                            Button(role: .confirm) {
                                Task { await apply() }
                            }
                        } else {
                            Button(L("Применить")) {
                                Task { await apply() }
                            }
                            .primaryActionButtonStyle()
                        }
                    }
                    .disabled(isSaving || isClosing)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
        .task {
            seedFromActiveVPN()
        }
        #if os(iOS)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                privateKeyRevealed = false
                presharedKeyRevealed = false
            }
        }
        #endif
        .onChange(of: service.connection) { _, newValue in
            guard isSaving else { return }
            if case .connected = newValue { return }
            requestDismiss()
        }
        .interactiveDismissDisabled(isSaving || isClosing)
        .commandStatusAlerts(
            inSheet: true,
            deferConfirm: isSaving || isClosing,
            isClosing: isClosing,
            onReadyToDismiss: { dismiss() }
        )
    }

    private func requestDismiss() {
        guard !isClosing else { return }
        isSaving = false
        isClosing = true
    }

    private func seedFromActiveVPN() {
        if let t = service.status?.vpns.first(where: { $0.id == vpn }) {
            if addressValue.isEmpty && !t.address.isEmpty { addressValue = t.address }
            if endpointValue.isEmpty && !t.endpoint.isEmpty { endpointValue = t.endpoint }
            if peerPublicKeyValue.isEmpty && !t.peerPublicKey.isEmpty { peerPublicKeyValue = t.peerPublicKey }
        }
        if let key = service.savedKeys.first(where: { $0.activeOn.contains(vpn) }) {
            if addressValue.isEmpty && !key.address.isEmpty { addressValue = key.address }
            if endpointValue.isEmpty && !key.endpoint.isEmpty { endpointValue = key.endpoint }
            if peerPublicKeyValue.isEmpty && !key.peerPublicKey.isEmpty { peerPublicKeyValue = key.peerPublicKey }
        }
    }

    // MARK: - Sections

    private var connectionSection: some View {
        Card(title: L("Параметры соединения")) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Адрес в VPN"))
                    TextField("", text: $addressValue)
                        .inputField(.address)
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Сервер VPN (Endpoint)"))
                    TextField("", text: $endpointValue)
                        .inputField(.address)
                        .privacySensitive()
                }
            }
        }
    }

    private var keysSection: some View {
        Card(title: L("Ключи VPN")) {
            VStack(alignment: .leading, spacing: 12) {
                // First: Публичный ключ роутера
                publicKeyBlock

                // Second: Приватный ключ роутера
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Приватный ключ Wi‑Fi роутера"))
                    SecretField(
                        prompt: L("Ключ формата Base64"),
                        text: $privateKeyValue,
                        kind: .password,
                        revealed: $privateKeyRevealed,
                        id: "vpn.privatekey"
                    )
                }

                // Third: Публичный ключ сервера
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Публичный ключ сервера"))
                    TextField("", text: $peerPublicKeyValue)
                        .inputField(.address)
                        .privacySensitive()
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                // Fourth: Симметричный ключ (PSK)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(L("Симметричный ключ (PSK)"))
                    SecretField(
                        prompt: L("Симметричный ключ пира (опционально)"),
                        text: $presharedKeyValue,
                        kind: .password,
                        revealed: $presharedKeyRevealed,
                        id: "vpn.presharedkey"
                    )
                }
            }
        }
    }

    private var publicKeyBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(L("Публичный ключ Wi‑Fi роутера"))

            HStack {
                if let key = derivedPublicKey, !key.isEmpty {
                    Text(key)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .privacySensitive()

                    Spacer()

                    Button {
                        _ = copyDerivedPublicKey()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedKey ? "checkmark" : "doc.on.doc")
                            Text(copiedKey ? L("Скопировано") : L("Скопировать"))
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L("Скопировать публичный ключ"))
                } else {
                    Text(L("Будет вычислен автоматически из приватного ключа"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    #if os(iOS)
                    .fill(Color(uiColor: .secondarySystemFill))
                    #else
                    .fill(Color.primary.opacity(0.06))
                    #endif
            )
        }
    }

    private var obfuscationSection: some View {
        Card(title: L("Обфускация AmneziaWG")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Jc (мусорные пакеты)"))
                        TextField("4", text: $jcValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Jmin (мин. байт)"))
                        TextField("40", text: $jminValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("Jmax (макс. байт)"))
                        TextField("70", text: $jmaxValue)
                            .inputField(.address)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("S1 (куки инициатора)"))
                        TextField("15", text: $s1Value)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(L("S2 (куки ответчика)"))
                        TextField("20", text: $s2Value)
                            .inputField(.address)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("H1")
                        TextField("1", text: $h1Value)
                            .inputField(.address)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("H2")
                        TextField("2", text: $h2Value)
                            .inputField(.address)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("H3")
                        TextField("3", text: $h3Value)
                            .inputField(.address)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("H4")
                        TextField("4", text: $h4Value)
                            .inputField(.address)
                    }
                }
            }
        }
    }

    // MARK: - Validation & Saving

    @discardableResult
    public func copyDerivedPublicKey() -> Bool {
        guard let key = derivedPublicKey, !key.isEmpty else { return false }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
        #else
        UIPasteboard.general.string = key
        #endif
        withAnimation {
            copiedKey = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copiedKey = false
        }
        return true
    }

    public func validate() -> String? {
        let trimmedAddr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEp = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPriv = privateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPeer = peerPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedAddr.isEmpty {
            return L("Укажите адрес в VPN")
        }
        if trimmedEp.isEmpty || !AWGConfig.validEndpoint(trimmedEp) {
            return L("Укажите корректный сервер VPN (хост:порт)")
        }
        if trimmedPriv.isEmpty {
            return L("Укажите приватный ключ")
        }
        if derivedPublicKey == nil {
            return L("Некорректный приватный ключ (ожидается 32 байта Base64)")
        }
        if trimmedPeer.isEmpty {
            return L("Укажите публичный ключ сервера")
        }
        if !AWGConfig.isValidBase64Key32(trimmedPeer) {
            return L("Некорректный публичный ключ сервера (ожидается 32 байта Base64)")
        }
        return nil
    }

    public func buildConfigText() -> String {
        let trimmedAddr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEp = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPriv = privateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPeer = peerPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = [
            "[Interface]",
            "PrivateKey = \(trimmedPriv)",
            "Address = \(trimmedAddr)"
        ]
        if !jc.isEmpty { lines.append("Jc = \(jc.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !jmin.isEmpty { lines.append("Jmin = \(jmin.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !jmax.isEmpty { lines.append("Jmax = \(jmax.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !s1.isEmpty { lines.append("S1 = \(s1.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !s2.isEmpty { lines.append("S2 = \(s2.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !h1.isEmpty { lines.append("H1 = \(h1.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !h2.isEmpty { lines.append("H2 = \(h2.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !h3.isEmpty { lines.append("H3 = \(h3.trimmingCharacters(in: .whitespacesAndNewlines))") }
        if !h4.isEmpty { lines.append("H4 = \(h4.trimmingCharacters(in: .whitespacesAndNewlines))") }

        lines.append("")
        lines.append("[Peer]")
        lines.append("PublicKey = \(trimmedPeer)")
        lines.append("Endpoint = \(trimmedEp)")
        lines.append("AllowedIPs = 0.0.0.0/0")
        let trimmedPsk = presharedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPsk.isEmpty {
            lines.append("PresharedKey = \(trimmedPsk)")
        }
        return lines.joined(separator: "\n")
    }

    public func apply() async {
        if let err = validate() {
            errorMessage = err
            return
        }
        errorMessage = nil

        let configRaw = buildConfigText()
        let config = AWGConfig.parse(configRaw)
        if !config.isComplete {
            errorMessage = config.problems.joined(separator: "\n")
            return
        }

        isSaving = true
        guard await service.askToApply(description: L("VPN \(vpn) получит новую конфигурацию и перезапустится.")) else {
            isSaving = false
            return
        }
        await service.applyKey(config, to: vpn, originalName: "\(vpn)-config")
        if service.lastError == nil || service.keyResult?.ok == true {
            requestDismiss()
        } else {
            isSaving = false
            errorMessage = service.lastError ?? L("Не удалось применить конфигурацию VPN")
        }
    }
}
