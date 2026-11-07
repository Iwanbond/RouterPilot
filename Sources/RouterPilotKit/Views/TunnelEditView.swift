import SwiftUI

public struct TunnelEditView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public let tunnel: String

    @State var addressValue: String
    @State var endpointValue: String
    @State var privateKeyValue: String
    @State public var privateKeyRevealed = false
    @State var presharedKeyValue: String
    @State public var presharedKeyRevealed = false
    @State var peerPublicKeyValue: String

    // Obfuscation parameters
    @State var jcValue: String
    @State var jminValue: String
    @State var jmaxValue: String
    @State var s1Value: String
    @State var s2Value: String
    @State var h1Value: String
    @State var h2Value: String
    @State var h3Value: String
    @State var h4Value: String

    @State public var copiedKey = false
    @State public var errorMessage: String?
    @State public var isSaving = false

    public var address: String {
        get { addressValue }
        set { _addressValue = State(initialValue: newValue) }
    }
    public var endpoint: String {
        get { endpointValue }
        set { _endpointValue = State(initialValue: newValue) }
    }
    public var privateKey: String {
        get { privateKeyValue }
        set { _privateKeyValue = State(initialValue: newValue) }
    }
    public var presharedKey: String {
        get { presharedKeyValue }
        set { _presharedKeyValue = State(initialValue: newValue) }
    }
    public var peerPublicKey: String {
        get { peerPublicKeyValue }
        set { _peerPublicKeyValue = State(initialValue: newValue) }
    }
    public var jc: String {
        get { jcValue }
        set { _jcValue = State(initialValue: newValue) }
    }
    public var jmin: String {
        get { jminValue }
        set { _jminValue = State(initialValue: newValue) }
    }
    public var jmax: String {
        get { jmaxValue }
        set { _jmaxValue = State(initialValue: newValue) }
    }
    public var s1: String {
        get { s1Value }
        set { _s1Value = State(initialValue: newValue) }
    }
    public var s2: String {
        get { s2Value }
        set { _s2Value = State(initialValue: newValue) }
    }
    public var h1: String {
        get { h1Value }
        set { _h1Value = State(initialValue: newValue) }
    }
    public var h2: String {
        get { h2Value }
        set { _h2Value = State(initialValue: newValue) }
    }
    public var h3: String {
        get { h3Value }
        set { _h3Value = State(initialValue: newValue) }
    }
    public var h4: String {
        get { h4Value }
        set { _h4Value = State(initialValue: newValue) }
    }

    public init(
        tunnel: String,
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
        self.tunnel = tunnel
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
            .navigationTitle("Настройки туннеля \(tunnel)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить") {
                        Task { await apply() }
                    }
                    .disabled(isSaving)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
        .task {
            seedFromActiveTunnel()
        }
        #if os(iOS)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                privateKeyRevealed = false
                presharedKeyRevealed = false
            }
        }
        #endif
    }

    private func seedFromActiveTunnel() {
        if let t = service.status?.tunnels.first(where: { $0.id == tunnel }) {
            if addressValue.isEmpty && !t.address.isEmpty { addressValue = t.address }
            if endpointValue.isEmpty && !t.endpoint.isEmpty { endpointValue = t.endpoint }
            if peerPublicKeyValue.isEmpty && !t.peerPublicKey.isEmpty { peerPublicKeyValue = t.peerPublicKey }
        }
        if let key = service.savedKeys.first(where: { $0.activeOn.contains(tunnel) }) {
            if addressValue.isEmpty && !key.address.isEmpty { addressValue = key.address }
            if endpointValue.isEmpty && !key.endpoint.isEmpty { endpointValue = key.endpoint }
            if peerPublicKeyValue.isEmpty && !key.peerPublicKey.isEmpty { peerPublicKeyValue = key.peerPublicKey }
        }
    }

    // MARK: - Sections

    private var connectionSection: some View {
        Card(title: "Параметры соединения") {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Адрес в туннеле")
                    TextField("10.0.0.2/32", text: $addressValue)
                        .inputField(.address)
                }

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Сервер туннеля (Endpoint)")
                    TextField("198.51.100.1:51820", text: $endpointValue)
                        .inputField(.address)
                }
            }
        }
    }

    private var keysSection: some View {
        Card(title: "Ключи туннеля") {
            VStack(alignment: .leading, spacing: 12) {
                // First: Публичный ключ роутера
                publicKeyBlock

                // Second: Приватный ключ роутера
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Приватный ключ роутера")
                    SecretField(
                        prompt: "Ключ формата Base64",
                        text: $privateKeyValue,
                        kind: .password,
                        revealed: $privateKeyRevealed,
                        id: "tunnel.privatekey"
                    )
                }

                // Third: Публичный ключ сервера
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Публичный ключ сервера")
                    TextField("например: hSDwCYkw...", text: $peerPublicKeyValue)
                        .inputField(.address)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                // Fourth: Симметричный ключ (PSK)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Симметричный ключ (PSK)")
                    SecretField(
                        prompt: "Симметричный ключ пира (опционально)",
                        text: $presharedKeyValue,
                        kind: .password,
                        revealed: $presharedKeyRevealed,
                        id: "tunnel.presharedkey"
                    )
                }
            }
        }
    }

    private var publicKeyBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel("Публичный ключ роутера")

            HStack {
                if let key = derivedPublicKey, !key.isEmpty {
                    Text(key)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Spacer()

                    Button {
                        _ = copyDerivedPublicKey()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedKey ? "checkmark" : "doc.on.doc")
                            Text(copiedKey ? "Скопировано" : "Скопировать")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Скопировать публичный ключ")
                } else {
                    Text("Будет вычислен автоматически из приватного ключа")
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
        Card(title: "Обфускация AmneziaWG") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Jc (мусорные пакеты)")
                        TextField("4", text: $jcValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Jmin (мин. байт)")
                        TextField("40", text: $jminValue)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Jmax (макс. байт)")
                        TextField("70", text: $jmaxValue)
                            .inputField(.address)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("S1 (куки инициатора)")
                        TextField("15", text: $s1Value)
                            .inputField(.address)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("S2 (куки ответчика)")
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
            return "Укажите адрес в туннеле"
        }
        if trimmedEp.isEmpty || !AWGConfig.validEndpoint(trimmedEp) {
            return "Укажите корректный сервер туннеля (хост:порт)"
        }
        if trimmedPriv.isEmpty {
            return "Укажите приватный ключ"
        }
        if derivedPublicKey == nil {
            return "Некорректный приватный ключ (ожидается 32 байта Base64)"
        }
        if trimmedPeer.isEmpty {
            return "Укажите публичный ключ сервера"
        }
        if !AWGConfig.isValidBase64Key32(trimmedPeer) {
            return "Некорректный публичный ключ сервера (ожидается 32 байта Base64)"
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
        await service.applyKey(config, to: tunnel, originalName: "\(tunnel)-config")
        isSaving = false

        if service.lastError == nil || service.keyResult?.ok == true {
            dismiss()
        } else {
            errorMessage = service.lastError ?? "Не удалось применить конфигурацию туннеля"
        }
    }
}
