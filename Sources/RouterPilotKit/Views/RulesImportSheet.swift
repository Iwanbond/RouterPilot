import SwiftUI

public enum TargetList: String, CaseIterable, Identifiable {
    case direct
    case vpn

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .direct: return "Список: Через провайдера"
        case .vpn: return "Список: Через туннель"
        }
    }
}

public enum ImportMode: String, CaseIterable, Identifiable {
    case merge
    case replace

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .merge: return "Дополнить список (Merge)"
        case .replace: return "Заменить целиком (Replace)"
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
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProtocol:
            return "Разрешён только протокол HTTPS"
        case .fileTooLarge:
            return "Файл превышает лимит 1 МБ"
        case .tooManyLines:
            return "Превышен лимит 50 000 строк"
        case .downloadFailed(let reason):
            return "Ошибка загрузки: \(reason)"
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
        if let scheme = request.url?.scheme?.lowercased(), scheme == "https" {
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

    public struct ParseResult: Equatable {
        public var valid: [String]
        public var rejected: [String]

        public init(valid: [String] = [], rejected: [String] = []) {
            self.valid = valid
            self.rejected = rejected
        }
    }

    public static func isValidDomainOrIP(_ str: String) -> Bool {
        guard !str.isEmpty, str.count <= maxLineLength else { return false }

        // Metacharacters check: reject shell characters, spaces, quotes, slashes, etc.
        let forbidden = CharacterSet(charactersIn: ";;&|/$\"`' \t\r\n*?!(){}[]<>~%^\\+=")
        if str.rangeOfCharacter(from: forbidden) != nil { return false }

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

        let allPartsDigits = parts.allSatisfy { part in part.allSatisfy { $0.isNumber } }
        if allPartsDigits {
            guard parts.count == 4 else { return false }
            for part in parts {
                guard let num = Int(part), (0...255).contains(num) else { return false }
                if part.count > 1 && part.hasPrefix("0") { return false }
            }
            return true
        }

        guard let last = parts.last, last.count >= 2 else { return false }
        if last.allSatisfy({ $0.isNumber }) { return false }

        return true
    }

    public static func parse(text: String) throws -> ParseResult {
        guard text.utf8.count <= maxByteSize else {
            throw RulesImportError.fileTooLarge
        }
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

            if isValidDomainOrIP(trimmed) {
                let normalized = trimmed.lowercased()
                if !validSet.contains(normalized) {
                    validSet.insert(normalized)
                    valid.append(normalized)
                }
            } else {
                rejected.append(trimmed)
            }
        }

        return ParseResult(valid: valid, rejected: rejected)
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

    public static func download(from urlString: String, session: URLSession? = nil) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "https" else {
            throw RulesImportError.invalidProtocol
        }

        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)

        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            activeSession = URLSession(configuration: config, delegate: HTTPSRedirectDelegate(), delegateQueue: nil)
        }

        let (bytes, response) = try await activeSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RulesImportError.downloadFailed("Некорректный ответ сервера")
        }
        guard (200...299).contains(http.statusCode) else {
            throw RulesImportError.downloadFailed("Код ответа HTTP \(http.statusCode)")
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
            throw RulesImportError.downloadFailed("Не удалось декодировать текстовый файл")
        }
        return text
    }
}

public struct RulesImportSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let directCurrent: [String]
    public let vpnCurrent: [String]
    public let initialTarget: TargetList
    public let onApply: ([String], TargetList) -> Void

    public enum InputMethod: String, CaseIterable, Identifiable {
        case url
        case text

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .url: return "По ссылке (HTTPS)"
            case .text: return "Вставить текст"
            }
        }
    }

    @State public var target: TargetList
    @State public var inputMethod: InputMethod = .url
    @State public var urlString: String = ""
    @State public var pastedText: String = ""
    @State public var importMode: ImportMode = .merge
    @State public var isLoading: Bool = false
    @State public var errorMessage: String? = nil
    @State public var importedRules: [String] = []
    @State public var rejectedEntries: [String] = []
    @State public var hasParsed: Bool = false

    public init(
        directCurrent: [String],
        vpnCurrent: [String],
        initialTarget: TargetList = .direct,
        onApply: @escaping ([String], TargetList) -> Void
    ) {
        self.directCurrent = directCurrent
        self.vpnCurrent = vpnCurrent
        self.initialTarget = initialTarget
        self.onApply = onApply
        _target = State(initialValue: initialTarget)
    }

    private var currentList: [String] {
        switch target {
        case .direct: return directCurrent
        case .vpn: return vpnCurrent
        }
    }

    public var diff: RulesDiff {
        RulesImporter.calculateDiff(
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

                    targetSection
                    inputMethodSection
                    diffSection
                    modeSection
                    previewSection

                    Button {
                        onApply(resultingRules, target)
                        dismiss()
                    } label: {
                        Text("Применить")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!hasParsed || (diff.addedCount == 0 && diff.removedCount == 0))
                }
                .padding(20)
            }
            .navigationTitle("Импорт правил")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") {
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 620)
        #endif
    }

    private var targetSection: some View {
        Card(title: "Целевой список") {
            Picker("Целевой список", selection: $target) {
                ForEach(TargetList.allCases) { t in
                    Text(t.title).tag(t)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var inputMethodSection: some View {
        Card(title: "Способ импорта") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Способ импорта", selection: $inputMethod) {
                    ForEach(InputMethod.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                switch inputMethod {
                case .url:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Адрес файла списка (строго HTTPS, до 1 МБ):")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            TextField("https://example.com/rules.txt", text: $urlString)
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
                                    Text("Загрузить")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isLoading || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                case .text:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Вставьте правила (по одному домену или IP-адресу на строку):")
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
                            Button("Обработать") {
                                parsePasted()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
    }

    private var diffSection: some View {
        Card(title: "Предварительный расчёт (Diff)") {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        badge(text: "+\(diff.addedCount) добавится", color: .green, icon: "plus")
                        badge(text: "-\(diff.removedCount) удалится", color: .red, icon: "minus")
                        badge(text: "=\(diff.unchangedCount) без изменений", color: .secondary, icon: "equal")
                        badge(text: "⚠️ \(diff.rejectedCount) отброшено", color: diff.rejectedCount > 0 ? .orange : .secondary, icon: nil)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            badge(text: "+\(diff.addedCount) добавится", color: .green, icon: "plus")
                            badge(text: "-\(diff.removedCount) удалится", color: .red, icon: "minus")
                        }
                        HStack(spacing: 8) {
                            badge(text: "=\(diff.unchangedCount) без изменений", color: .secondary, icon: "equal")
                            badge(text: "⚠️ \(diff.rejectedCount) отброшено", color: diff.rejectedCount > 0 ? .orange : .secondary, icon: nil)
                        }
                    }
                }

                if !hasParsed {
                    Text("Загрузите список по ссылке или вставьте текст для расчета изменений.")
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
        Card(title: "Режим применения") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Режим применения", selection: $importMode) {
                    ForEach(ImportMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                Text(importMode == .merge
                     ? "Текущие правила сохранятся, новые домены и адреса будут добавлены в конец списка."
                     : "Текущие правила будут полностью заменены валидными записями из импортированного списка.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        if hasParsed {
            Card(title: "Предпросмотр записей") {
                VStack(alignment: .leading, spacing: 12) {
                    if !diff.added.isEmpty {
                        DisclosureGroup("Добавляемые правила (+\(diff.addedCount))") {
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
                        DisclosureGroup("Удаляемые правила (-\(diff.removedCount))") {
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
                        DisclosureGroup("Отброшенные строки (⚠️ \(diff.rejectedCount))") {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(diff.rejected.enumerated()), id: \.offset) { _, line in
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
                        Text("Изменений нет: список полностью совпадает с текущим.")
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
        Task {
            do {
                let text = try await RulesImporter.download(from: urlString)
                let result = try RulesImporter.parse(text: text)
                await MainActor.run {
                    importedRules = result.valid
                    rejectedEntries = result.rejected
                    hasParsed = true
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isLoading = false
                }
            }
        }
    }

    private func parsePasted() {
        errorMessage = nil
        do {
            let result = try RulesImporter.parse(text: pastedText)
            importedRules = result.valid
            rejectedEntries = result.rejected
            hasParsed = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
