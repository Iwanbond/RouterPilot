import SwiftUI
import UniformTypeIdentifiers

public enum TargetList: String, CaseIterable, Identifiable {
    case direct
    case vpn

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .direct: return L("Список: Через провайдера")
        case .vpn: return L("Список: Через VPN")
        }
    }
}

public enum ImportMode: String, CaseIterable, Identifiable {
    case merge
    case replace

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .merge: return L("Дополнить список (Merge)")
        case .replace: return L("Заменить целиком (Replace)")
        }
    }
}

public struct RulesDiff: Equatable {
    public var added: [String] = []
    public var removed: [String] = []
    public var unchanged: [String] = []
    public var rejected: [String] = []

    public init(
        added: [String] = [],
        removed: [String] = [],
        unchanged: [String] = [],
        rejected: [String] = []
    ) {
        self.added = added
        self.removed = removed
        self.unchanged = unchanged
        self.rejected = rejected
    }

    public var addedCount: Int { added.count }
    public var removedCount: Int { removed.count }
    public var unchangedCount: Int { unchanged.count }
    public var rejectedCount: Int { rejected.count }
}

public enum RulesImportError: LocalizedError, Equatable {
    case invalidProtocol
    case fileTooLarge
    case tooManyLines
    case unrecognizedFormat
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProtocol:
            return L("Разрешён только протокол HTTPS")
        case .fileTooLarge:
            return L("Файл превышает лимит 1 МБ")
        case .tooManyLines:
            return L("Превышен лимит 50 000 строк")
        case .unrecognizedFormat:
            return L("Формат не распознан. Нужен текстовый список или JSON-массив строк и объектов с полями hostname, domain или ip.")
        case .downloadFailed(let reason):
            return L("Ошибка загрузки: \(reason)")
        }
    }
}

final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, RulesImporter.isAllowedRemoteURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

public struct RulesImporter {
    public static let maxByteSize = 1_048_576
    public static let maxLines = 50_000
    public static let maxLineLength = 253
    public static let largeListWarningThreshold = 500

    public struct ParseResult: Equatable {
        public var valid: [String]
        public var rejected: [String]

        public init(valid: [String] = [], rejected: [String] = []) {
            self.valid = valid
            self.rejected = rejected
        }
    }

    public static func isValidIPv4(_ str: String) -> Bool {
        let parts = str.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isNumber }),
                  let num = Int(part), (0...255).contains(num) else { return false }
            if part.count > 1 && part.hasPrefix("0") { return false }
        }
        return true
    }

    public static func isValidIPv6(_ str: String) -> Bool {
        guard str.contains(":") else { return false }
        var sin6 = in6_addr()
        return str.withCString { inet_pton(AF_INET6, $0, &sin6) } == 1
    }

    public static func isValidDomainOrIP(_ str: String) -> Bool {
        guard !str.isEmpty, str.count <= maxLineLength else { return false }
        if isReverseDNSZone(str) { return false }

        // Metacharacters check: reject shell characters, spaces, quotes, etc.
        let forbidden = CharacterSet(charactersIn: ";|&$`'\" \t\r\n*?!(){}[]<>~%^\\+=")
        if str.rangeOfCharacter(from: forbidden) != nil { return false }

        // CIDR notation check: allows / prefix for IPv4 and IPv6
        if str.contains("/") {
            let slashParts = str.split(separator: "/", omittingEmptySubsequences: false)
            guard slashParts.count == 2 else { return false }
            let ipPart = String(slashParts[0])
            let prefixPart = String(slashParts[1])
            guard !prefixPart.isEmpty, prefixPart.allSatisfy({ $0.isNumber }),
                  let prefix = Int(prefixPart) else { return false }

            if isValidIPv4(ipPart) {
                return (0...32).contains(prefix)
            } else if isValidIPv6(ipPart) {
                return (0...128).contains(prefix)
            }
            return false
        }

        // Plain IPv4 check
        if isValidIPv4(str) {
            return true
        }

        // Plain IPv6 check
        if isValidIPv6(str) {
            return true
        }

        // Domain name check (must not contain colons or slashes)
        if str.contains(":") || str.contains("/") { return false }

        for scalar in str.unicodeScalars {
            let isLetter = (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
            let isDigit = (scalar >= "0" && scalar <= "9")
            let isDotOrHyphen = (scalar == "." || scalar == "-")
            if !isLetter && !isDigit && !isDotOrHyphen { return false }
        }

        if str.hasPrefix(".") || str.hasSuffix(".") || str.hasPrefix("-") || str.hasSuffix("-") {
            return false
        }
        if str.contains("..") { return false }

        let parts = str.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }

        for part in parts {
            if part.isEmpty || part.count > 63 { return false }
            if part.hasPrefix("-") || part.hasSuffix("-") { return false }
        }

        guard let last = parts.last, last.count >= 2 else { return false }
        if last.allSatisfy({ $0.isNumber }) { return false }

        return true
    }

    public static func parse(text: String, includeObjectIPs: Bool = false) throws -> ParseResult {
        guard text.utf8.count <= maxByteSize else {
            throw RulesImportError.fileTooLarge
        }
        let withoutBOM = strippingBOM(text)
        let document = withoutBOM.trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeJSON(document) {
            return try parseJSON(document, includeObjectIPs: includeObjectIPs)
        }
        return try parseLines(withoutBOM)
    }

    /// Reverse-DNS zone names are not destinations. A label such as
    /// `107.100.in-addr.arpa` is neither a host the user opens nor a complete
    /// address, so it is rejected instead of imported or rewritten.
    private static func isReverseDNSZone(_ str: String) -> Bool {
        let lower = str.lowercased()
        return lower == "in-addr.arpa" || lower.hasSuffix(".in-addr.arpa")
            || lower == "ip6.arpa" || lower.hasSuffix(".ip6.arpa")
    }

    private static func strippingBOM(_ text: String) -> String {
        text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
    }

    private static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return first == "[" || first == "{"
    }

    private static func parseLines(_ text: String) throws -> ParseResult {
        let rawLines = text.components(separatedBy: .newlines)
        guard rawLines.count <= maxLines else {
            throw RulesImportError.tooManyLines
        }

        var valid: [String] = []
        var validSet = Set<String>()
        var rejected: [String] = []

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            // Filter out comments starting with #, ;, //
            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") || trimmed.hasPrefix("//") {
                continue
            }
            accept(trimmed, valid: &valid, validSet: &validSet, rejected: &rejected)
        }

        return ParseResult(valid: valid, rejected: rejected)
    }

    private static func parseJSON(_ text: String, includeObjectIPs: Bool) throws -> ParseResult {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            throw RulesImportError.unrecognizedFormat
        }
        guard let array = json as? [Any] else {
            throw RulesImportError.unrecognizedFormat
        }
        guard array.count <= maxLines else {
            throw RulesImportError.tooManyLines
        }

        var valid: [String] = []
        var validSet = Set<String>()
        var rejected: [String] = []
        var recognizedShape = array.isEmpty

        for element in array {
            guard let values = jsonRuleValues(element, includeObjectIPs: includeObjectIPs) else {
                rejected.append(L("неподдерживаемый элемент JSON"))
                continue
            }
            recognizedShape = true
            for value in values {
                accept(value, valid: &valid, validSet: &validSet, rejected: &rejected)
            }
        }

        guard recognizedShape else {
            throw RulesImportError.unrecognizedFormat
        }
        return ParseResult(valid: valid, rejected: rejected)
    }

    /// String entries, or objects that carry `hostname` / `domain` / `ip` / `ips`.
    /// By default only `hostname` and `domain` are imported; `ip` and `ips` are ignored
    /// unless `includeObjectIPs` is explicitly enabled so shared CDN IPs do not pollute rules.
    /// Returns nil when the element is not one of those shapes.
    private static func jsonRuleValues(_ element: Any, includeObjectIPs: Bool) -> [String]? {
        if let string = element as? String {
            return [string]
        }
        guard let object = element as? [String: Any] else { return nil }
        var hasKnownField = false
        var values: [String] = []

        for key in ["hostname", "domain"] {
            guard let raw = object.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value,
                  let string = raw as? String else {
                continue
            }
            hasKnownField = true
            values.append(string)
        }

        if let rawIP = object.first(where: { $0.key.caseInsensitiveCompare("ip") == .orderedSame })?.value,
           let ipStr = rawIP as? String {
            hasKnownField = true
            if includeObjectIPs {
                values.append(ipStr)
            }
        }
        if let rawIPs = object.first(where: { $0.key.caseInsensitiveCompare("ips") == .orderedSame })?.value,
           let ipsArray = rawIPs as? [String] {
            hasKnownField = true
            if includeObjectIPs {
                values.append(contentsOf: ipsArray)
            }
        }

        return hasKnownField ? values : nil
    }

    private static func accept(
        _ raw: String,
        valid: inout [String],
        validSet: inout Set<String>,
        rejected: inout [String]
    ) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        if isReverseDNSZone(trimmed) {
            rejected.append("\(trimmed.lowercased()) — \(L("обратная зона DNS"))")
            return
        }
        if isValidDomainOrIP(trimmed) {
            let normalized = trimmed.lowercased()
            if validSet.insert(normalized).inserted {
                valid.append(normalized)
            }
        } else {
            rejected.append(trimmed)
        }
    }

    public static func calculateDiff(
        current: [String],
        imported: [String],
        rejected: [String] = [],
        mode: ImportMode
    ) -> RulesDiff {
        let currentSet = Set(current)
        let importedSet = Set(imported)

        let added = imported.filter { !currentSet.contains($0) }
        let unchanged = current.filter { importedSet.contains($0) }
        let removed: [String]
        switch mode {
        case .merge:
            removed = []
        case .replace:
            removed = current.filter { !importedSet.contains($0) }
        }

        return RulesDiff(
            added: added,
            removed: removed,
            unchanged: unchanged,
            rejected: rejected
        )
    }

    public static func resolveRules(
        current: [String],
        imported: [String],
        mode: ImportMode
    ) -> [String] {
        switch mode {
        case .merge:
            let currentSet = Set(current)
            let newItems = imported.filter { !currentSet.contains($0) }
            return current + newItems
        case .replace:
            return imported
        }
    }

    public static func isAllowedRemoteURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return false
        }
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            let a = (ip >> 24) & 0xFF
            let b = (ip >> 16) & 0xFF
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
            if a >= 224 { return false }
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            let isAllZero = bytes.allSatisfy { $0 == 0 }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
            let isULA = (bytes[0] & 0xFE) == 0xFC
            let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
            let isMulticast = bytes[0] == 0xFF
            if isAllZero || isLoopback || isULA || isLinkLocal || isMulticast { return false }
        }
        return true
    }

    public static func download(from urlString: String, session: URLSession? = nil) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), isAllowedRemoteURL(url) else {
            throw RulesImportError.invalidProtocol
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false

        let isCustomSession = (session != nil)
        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            activeSession = URLSession(configuration: config, delegate: HTTPSRedirectDelegate(), delegateQueue: nil)
        }
        defer {
            if !isCustomSession {
                activeSession.finishTasksAndInvalidate()
            }
        }

        let (bytes, response) = try await activeSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RulesImportError.downloadFailed(L("Некорректный ответ сервера"))
        }
        guard (200...299).contains(http.statusCode) else {
            throw RulesImportError.downloadFailed(L("Код ответа HTTP \(http.statusCode)"))
        }

        if http.expectedContentLength > Int64(maxByteSize) {
            throw RulesImportError.fileTooLarge
        }

        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxByteSize {
                throw RulesImportError.fileTooLarge
            }
        }

        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw RulesImportError.downloadFailed(L("Не удалось декодировать текстовый файл"))
        }
        return text
    }
}

public struct RulesImportSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let directCurrent: [String]
    public let vpnCurrent: [String]
    public let initialTarget: TargetList
    public let allowVPNTarget: Bool
    public let onApply: ([String], TargetList) -> Void
    public let onApplySource: ((ImportedRuleSource, ImportMode) -> Void)?

    public enum InputMethod: String, CaseIterable, Identifiable {
        case url
        case text
        case file

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .url: return L("По ссылке (HTTPS)")
            case .text: return L("Вставить текст")
            case .file: return L("Из файла")
            }
        }
    }

    @State private var target: TargetList
    @State private var inputMethod: InputMethod = .url
    @State private var urlString: String = ""
    @State private var pastedText: String = ""
    @State private var importMode: ImportMode = .merge
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil
    @State private var importedRules: [String] = []
    @State private var rejectedEntries: [String] = []
    @State private var hasParsed: Bool = false
    @State private var diff: RulesDiff = .init()
    @State private var pickingFile = false
    @State private var pickedFileName: String?
    @State private var includeJSONObjectIPs = false
    @State private var rawLoadedText: String?

    public init(
        directCurrent: [String],
        vpnCurrent: [String],
        initialTarget: TargetList = .direct,
        allowVPNTarget: Bool = true,
        onApply: @escaping ([String], TargetList) -> Void,
        onApplySource: ((ImportedRuleSource, ImportMode) -> Void)? = nil
    ) {
        self.directCurrent = directCurrent
        self.vpnCurrent = vpnCurrent
        let resolvedTarget: TargetList = allowVPNTarget ? initialTarget : .direct
        self.initialTarget = resolvedTarget
        self.allowVPNTarget = allowVPNTarget
        self.onApply = onApply
        self.onApplySource = onApplySource
        _target = State(initialValue: resolvedTarget)
    }

    private var currentList: [String] {
        switch target {
        case .direct: return directCurrent
        case .vpn: return vpnCurrent
        }
    }

    private func updateDiff() {
        diff = RulesImporter.calculateDiff(
            current: currentList,
            imported: importedRules,
            rejected: rejectedEntries,
            mode: importMode
        )
    }

    private var resultingRules: [String] {
        RulesImporter.resolveRules(
            current: currentList,
            imported: importedRules,
            mode: importMode
        )
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let err = errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(err)
                                .font(.callout)
                                .foregroundStyle(.red)
                            Spacer()
                            Button {
                                errorMessage = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if allowVPNTarget {
                        targetSection
                    }
                    inputMethodSection
                    diffSection
                    modeSection
                    previewSection

                    Button {
                        onApply(resultingRules, target)
                        onApplySource?(builtImportedSource(), importMode)
                        dismiss()
                    } label: {
                        Text(L("Применить"))
                            .frame(maxWidth: .infinity)
                    }
                    .primaryActionButtonStyle(controlSize: .large)
                    .disabled(!hasParsed || (diff.addedCount == 0 && diff.removedCount == 0))
                }
                .padding(20)
            }
            .navigationTitle(L("Импорт правил"))
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Отмена")) {
                        dismiss()
                    }
                    .tint(.red)
                }
            }
            .onChange(of: importMode) { _, _ in
                updateDiff()
            }
            .onChange(of: target) { _, _ in
                updateDiff()
            }
            .onChange(of: includeJSONObjectIPs) { _, _ in
                if let rawLoadedText {
                    applyParsedText(rawLoadedText)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 620)
        #endif
    }

    private var targetSection: some View {
        Card(title: L("Целевой список")) {
            Picker(L("Целевой список"), selection: $target) {
                ForEach(TargetList.allCases) { t in
                    Text(t.title).tag(t)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var inputMethodSection: some View {
        Card(title: L("Способ импорта")) {
            VStack(alignment: .leading, spacing: 12) {
                Picker(L("Способ импорта"), selection: $inputMethod) {
                    ForEach(InputMethod.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                switch inputMethod {
                case .url:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Адрес файла списка (HTTPS, до 1 МБ, текст или JSON):"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            TextField("", text: $urlString)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                #endif
                                .disabled(isLoading)

                            Button {
                                loadURL()
                            } label: {
                                if isLoading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(L("Загрузить"))
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isLoading || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                case .text:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Вставьте правила: по одному домену или IP на строку, либо JSON-массив строк или объектов с полями hostname, domain или ip."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $pastedText)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 120, maxHeight: 180)
                            .padding(4)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))

                        HStack {
                            Spacer()
                            Button(L("Обработать")) {
                                parsePasted()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                case .file:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Выберите текстовый или JSON-файл со списком (до 1 МБ)."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            pickingFile = true
                        } label: {
                            Label(L("Выбрать файл…"), systemImage: "doc")
                        }
                        .buttonStyle(.borderedProminent)
                        if let pickedFileName {
                            Text(pickedFileName)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fileImporter(
                        isPresented: $pickingFile,
                        allowedContentTypes: [.json, .plainText, .text, .data],
                        allowsMultipleSelection: false
                    ) { result in
                        switch result {
                        case .success(let urls):
                            guard let url = urls.first else { return }
                            loadLocalFile(url)
                        case .failure(let error):
                            errorMessage = error.localizedDescription
                        }
                    }
                }

                Divider()

                Toggle(isOn: $includeJSONObjectIPs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Брать IP из JSON-объектов (ip / ips)"))
                            .font(.subheadline)
                        Text(L("По умолчанию из дампов берутся только домены (hostname / domain), чтобы общие IP CDN не ломали сторонние сайты."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var diffSection: some View {
        Card(title: L("Предварительный расчёт (Diff)")) {
            VStack(alignment: .leading, spacing: 10) {
                if hasParsed {
                    Text(L("Записей в списке: \(importedRules.count)"))
                        .font(.subheadline.weight(.medium))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        badge(text: L("+\(diff.addedCount) добавится"), color: .green, icon: "plus")
                        badge(text: L("-\(diff.removedCount) удалится"), color: .red, icon: "minus")
                        badge(text: L("=\(diff.unchangedCount) без изменений"), color: .secondary, icon: "equal")
                        badge(text: L("⚠️ \(diff.rejectedCount) отброшено"), color: diff.rejectedCount > 0 ? .orange : .secondary, icon: nil)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            badge(text: L("+\(diff.addedCount) добавится"), color: .green, icon: "plus")
                            badge(text: L("-\(diff.removedCount) удалится"), color: .red, icon: "minus")
                        }
                        HStack(spacing: 8) {
                            badge(text: L("=\(diff.unchangedCount) без изменений"), color: .secondary, icon: "equal")
                            badge(text: L("⚠️ \(diff.rejectedCount) отброшено"), color: diff.rejectedCount > 0 ? .orange : .secondary, icon: nil)
                        }
                    }
                }

                if hasParsed && importedRules.count > RulesImporter.largeListWarningThreshold {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(L("В списке больше \(RulesImporter.largeListWarningThreshold) записей (\(importedRules.count)). Большие списки дольше применяются на Wi‑Fi роутере."))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                if !hasParsed {
                    Text(L("Загрузите список по ссылке, выберите файл или вставьте текст для расчета изменений."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func badge(text: String, color: Color, icon: String?) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
            }
            Text(text)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .foregroundStyle(color)
        .background(color.opacity(0.12), in: Capsule())
    }

    private var modeSection: some View {
        Card(title: L("Режим применения")) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(L("Режим применения"), selection: $importMode) {
                    ForEach(ImportMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                Text(importMode == .merge
                     ? L("Текущие правила сохранятся, новые домены и адреса будут добавлены в конец списка.")
                     : L("Текущие правила будут полностью заменены валидными записями из импортированного списка."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        if hasParsed {
            Card(title: L("Предпросмотр записей")) {
                VStack(alignment: .leading, spacing: 12) {
                    if !diff.added.isEmpty {
                        DisclosureGroup(L("Добавляемые правила (+\(diff.addedCount))")) {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(diff.added, id: \.self) { rule in
                                        HStack(spacing: 6) {
                                            Image(systemName: "plus.circle.fill").foregroundStyle(.green).font(.caption)
                                            Text(rule).font(.callout.monospaced())
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .frame(maxHeight: 120)
                        }
                    }

                    if !diff.removed.isEmpty {
                        DisclosureGroup(L("Удаляемые правила (-\(diff.removedCount))")) {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(diff.removed, id: \.self) { rule in
                                        HStack(spacing: 6) {
                                            Image(systemName: "minus.circle.fill").foregroundStyle(.red).font(.caption)
                                            Text(rule).font(.callout.monospaced())
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .frame(maxHeight: 120)
                        }
                    }

                    if !diff.rejected.isEmpty {
                        DisclosureGroup(L("Отброшенные строки (⚠️ \(diff.rejectedCount))")) {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(diff.rejected.enumerated()), id: \.element) { _, line in
                                        HStack(spacing: 6) {
                                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                                            Text(line).font(.callout.monospaced()).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .frame(maxHeight: 120)
                        }
                    }

                    if diff.added.isEmpty && diff.removed.isEmpty && diff.rejected.isEmpty {
                        Text(L("Изменений нет: список полностью совпадает с текущим."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func loadURL() {
        isLoading = true
        errorMessage = nil
        let includeIPs = includeJSONObjectIPs
        Task {
            do {
                let text = try await RulesImporter.download(from: urlString)
                let result = try RulesImporter.parse(text: text, includeObjectIPs: includeIPs)
                await MainActor.run {
                    rawLoadedText = text
                    importedRules = result.valid
                    rejectedEntries = result.rejected
                    hasParsed = true
                    isLoading = false
                    updateDiff()
                }
            } catch {
                await MainActor.run {
                    rawLoadedText = nil
                    errorMessage = error.localizedDescription
                    importedRules = []
                    rejectedEntries = []
                    hasParsed = false
                    diff = .init()
                    isLoading = false
                }
            }
        }
    }

    private func parsePasted() {
        applyParsedText(pastedText)
    }

    private func loadLocalFile(_ url: URL) {
        errorMessage = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            errorMessage = L("Не удалось прочитать файл.")
            return
        }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else {
            errorMessage = L("Файл пуст или кодировка не распознана.")
            return
        }
        pickedFileName = url.lastPathComponent
        applyParsedText(text)
    }

    private func applyParsedText(_ text: String) {
        errorMessage = nil
        rawLoadedText = text
        do {
            let result = try RulesImporter.parse(text: text, includeObjectIPs: includeJSONObjectIPs)
            importedRules = result.valid
            rejectedEntries = result.rejected
            hasParsed = true
            updateDiff()
        } catch {
            errorMessage = error.localizedDescription
            importedRules = []
            rejectedEntries = []
            hasParsed = false
            diff = .init()
        }
    }

    private func builtImportedSource() -> ImportedRuleSource {
        let targetKey = target == .direct ? "direct" : "vpn"
        let kindKey: String
        let displayName: String
        switch inputMethod {
        case .file:
            kindKey = "file"
            displayName = pickedFileName ?? L("Импортированный файл")
        case .url:
            kindKey = "url"
            displayName = Self.sourceNameFromURL(urlString)
        case .text:
            kindKey = "text"
            displayName = L("Вставленный список")
        }
        return ImportedRuleSource(
            id: ImportedRuleSource.makeID(name: displayName, target: targetKey),
            target: targetKey,
            kind: kindKey,
            name: displayName,
            importedAt: Date(),
            entries: diff.added
        )
    }

    private static func sourceNameFromURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return L("Список по ссылке") }
        let file = url.lastPathComponent
        let host = url.host ?? ""
        if !file.isEmpty && file != "/" && !host.isEmpty {
            return "\(file) (\(host))"
        }
        return !host.isEmpty ? host : L("Список по ссылке")
    }
}
