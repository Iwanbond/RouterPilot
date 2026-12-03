import CryptoKit
#if canImport(Darwin)
import Darwin
#endif
import Foundation
import Network
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import Citadel

public struct SSHExecResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
}

/// Transport failures. Messages reuse the wording of OpenSSH ("Permission
/// denied", "Connection timed out", …) so callers can treat both transports
/// the same way.
public struct SSHTransportError: Error, LocalizedError, Sendable {
    public enum Kind: Sendable { case auth, hostKey, timeout, network, closed, rejected }
    public let kind: Kind
    public let message: String
    /// True once the exec request was handed to the session channel. A later
    /// timeout may mean the router already started the command.
    public let commandMayHaveStarted: Bool
    public var errorDescription: String? { message }

    public init(kind: Kind, message: String, commandMayHaveStarted: Bool = false) {
        self.kind = kind
        self.message = message
        self.commandMayHaveStarted = commandMayHaveStarted
    }

    static let auth = SSHTransportError(kind: .auth, message: "Permission denied (publickey,password).")
    static let timeout = SSHTransportError(kind: .timeout, message: "Connection timed out")
    static let closed = SSHTransportError(kind: .closed, message: "Connection closed by remote host")
}

/// Tracks whether a channel-open timeout is still allowed to fail an exec.
/// The short timer must not abort a command Dropbear has already started.
final class SSHExecAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var channelReady = false
    private var submitted = false

    func markChannelReady() {
        lock.lock()
        channelReady = true
        lock.unlock()
    }

    func markCommandSubmitted() {
        lock.lock()
        submitted = true
        lock.unlock()
    }

    var openTimeoutShouldAbort: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !channelReady
    }

    var commandMayHaveStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return submitted
    }

    func timeoutError() -> SSHTransportError {
        SSHTransportError(
            kind: .timeout,
            message: "Connection timed out",
            commandMayHaveStarted: commandMayHaveStarted
        )
    }
}

/// In-process SSH client shared by iOS and macOS.
///
/// One authenticated connection per host, credential digest, and lane is kept open
/// and every command runs in its own session channel on it. The connection stays
/// inside the app process on both iOS and macOS.
public actor SSHSessionPool {
    public static let shared = SSHSessionPool()

    struct Key: Hashable, Sendable {
        let host: String
        /// Cryptographic digest so plaintext router passwords never live in pool keys.
        let passwordDigest: String?
        /// Consolidated lanes prevent a slow poll from blocking stats while staying within Dropbear limits.
        let lane: String

        init(host: String, password: String?, lane: String) {
            self.host = host
            if let password, !password.isEmpty {
                let hash = SHA256.hash(data: Data(password.utf8))
                self.passwordDigest = hash.map { String(format: "%02x", $0) }.joined()
            } else {
                self.passwordDigest = nil
            }
            self.lane = SSHSessionPool.normalizedLane(lane)
        }
    }

    private var entries: [Key: Task<Connection, Error>] = [:]
    /// Execs currently using each pooled connection. One lane is one connection,
    /// and a slow read can share it with Apply.
    private var inflight: [Key: Int] = [:]
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var pathDebounceTask: Task<Void, Never>?

    deinit {
        pathDebounceTask?.cancel()
        pathMonitor?.cancel()
    }

    /// Consolidates caller lanes onto at most 3 Dropbear connections (`main`, `poll`, `stats`).
    public nonisolated static func normalizedLane(_ lane: String) -> String {
        switch lane {
        case "stats": return "stats"
        case "health", "status", "poll": return "poll"
        default: return "main"
        }
    }

    public init() {}

    public func run(
        host: String,
        password: String?,
        command: String,
        stdin: Data? = nil,
        connectTimeout: Int = 6,
        timeout: Int = 90,
        lane: String = "main"
    ) async throws -> SSHExecResult {
        startPathMonitorIfNeeded()
        let key = Key(host: host, password: password, lane: lane)
        let (task, conn) = try await connectionEntry(for: key, password: password, connectTimeout: connectTimeout)
        inflight[key, default: 0] += 1
        func finishInflight() {
            let left = (inflight[key] ?? 1) - 1
            if left <= 0 { inflight[key] = nil } else { inflight[key] = left }
        }
        do {
            let result = try await conn.exec(command, stdin: stdin, timeout: timeout)
            finishInflight()
            return result
        } catch {
            // Cancellation is not a lost link. The exec channel is already
            // closed by Connection.exec. Close the shared connection only when
            // this command is the last one on it, or the socket is already dead.
            let outcome = Self.execOutcome(error)
            let others = (inflight[key] ?? 1) > 1
            finishInflight()
            if Self.shouldCloseConnection(outcome: outcome, channelActive: conn.channel.isActive, othersInFlight: others) {
                forget(key, ifStill: task)
                try? await conn.channel.close().get()
            }
            if outcome.cancellation {
                throw CancellationError()
            }
            if let e = error as? SSHTransportError { throw e }
            let mapped = Self.map(error)
            throw conn.channel.isActive ? mapped : SSHTransportError.closed
        }
    }

    /// How a failed exec affects the pooled connection.
    /// Cancellation still retires the socket, and the caller sees cancellation
    /// rather than a transport failure.
    struct ExecOutcome: Equatable {
        var retireConnection: Bool
        var cancellation: Bool
        var timeout: Bool = false
    }

    static func execOutcome(_ error: Error) -> ExecOutcome {
        if error is CancellationError {
            return ExecOutcome(retireConnection: true, cancellation: true, timeout: false)
        }
        let mapped = map(error)
        let kind = (error as? SSHTransportError)?.kind ?? mapped.kind
        let retire = kind == .closed || kind == .timeout || kind == .network
        return ExecOutcome(retireConnection: retire, cancellation: false, timeout: kind == .timeout)
    }

    /// A cancelled or timed-out exec must not close a live connection another command is still using.
    static func shouldCloseConnection(outcome: ExecOutcome, channelActive: Bool, othersInFlight: Bool) -> Bool {
        if !channelActive { return true }
        if (outcome.cancellation || outcome.timeout) && othersInFlight { return false }
        return outcome.retireConnection
    }

    /// Closes every connection to `host` asynchronously for synchronous callers.
    public nonisolated func drop(host: String) {
        Task { await self.dropAndWait(host: host) }
    }

    public nonisolated func dropAll() {
        Task { await self.dropAllAndWait() }
    }

    /// Closes connections to `host` (or a single consolidated `lane` when given) and waits briefly for shutdown.
    public func dropAndWait(host: String, lane: String? = nil) async {
        let targetLane = lane.map(Self.normalizedLane)
        let matchingKeys = entries.keys.filter { key in
            key.host == host && (targetLane == nil || key.lane == targetLane)
        }
        var victims: [Task<Connection, Error>] = []
        for k in matchingKeys {
            if let t = entries.removeValue(forKey: k) {
                victims.append(t)
            }
        }
        await evict(victims)
    }

    public func dropAllAndWait() async {
        let victims = Array(entries.values)
        entries.removeAll()
        stopPathMonitorIfIdle()
        await evict(victims)
    }

    private func stopPathMonitorIfIdle() {
        guard entries.isEmpty else { return }
        pathDebounceTask?.cancel()
        pathDebounceTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        lastPathSignature = nil
    }

    private func evict(_ victims: [Task<Connection, Error>]) async {
        guard !victims.isEmpty else { return }
        for t in victims {
            t.cancel()
        }
        let closeTask = Task {
            for t in victims {
                if Task.isCancelled { break }
                if let conn = try? await t.value {
                    try? await conn.channel.close().get()
                }
            }
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await closeTask.value }
            group.addTask { try? await Task.sleep(for: .milliseconds(300)) }
            await group.next()
            group.cancelAll()
            closeTask.cancel()
        }
    }

    private func startPathMonitorIfNeeded() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let ignoredPrefixes = ["awdl", "llw", "anpi", "utun", "ipsec", "pdp_ip"]
            let interfaces = path.availableInterfaces
                .filter { iface in !ignoredPrefixes.contains(where: { iface.name.hasPrefix($0) }) }
                .map { "\($0.name):\($0.type)" }
                .sorted()
                .joined(separator: ",")
            let signature = "\(path.status)|\(interfaces)"
            Task { await self?.handlePathChange(signature: signature, satisfied: path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "RouterPilotSSH.pathMonitor", qos: .utility))
        pathMonitor = monitor
    }

    private func handlePathChange(signature: String, satisfied: Bool) async {
        let previous = lastPathSignature
        lastPathSignature = signature
        guard let previous, previous != signature || !satisfied else { return }
        pathDebounceTask?.cancel()
        pathDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.dropAllAndWait()
        }
    }

    /// Forgets the pinned host key, e.g. after the router was reflashed.
    /// The next key is not accepted until the user trusts that exact key.
    public static func forgetHostKey(host: String) {
        Keychain.forgetHostKey(for: host)
        UserDefaults.standard.removeObject(forKey: HostKeyPin.defaultsKey(host))
        clearPresentedHostKey(host: host)
        UserDefaults.standard.removeObject(forKey: HostKeyPin.approvalKey(host))
        UserDefaults.standard.removeObject(forKey: HostKeyPin.approvedKey(host))
    }

    public static func clearPresentedHostKey(host: String) {
        HostKeyPin.clearPresentedKey(host: host)
    }

    /// True when `host` already has a user-approved pinned SSH host key.
    public static func hasKnownHostKey(host: String) -> Bool {
        pinnedHostKey(host: host) != nil
    }

    public static func pinnedHostKey(host: String) -> String? {
        Keychain.pinnedHostKey(for: host)
    }

    public static func presentedHostKey(host: String) -> String? {
        HostKeyPin.stored(HostKeyPin.presentedKey(host))
    }

    public static func hostKeyVerdict(host: String) -> SSHHostKeyVerdict {
        HostKeyPin.verdict(host: host)
    }

    /// True only after the user trusts the key on the connection screen.
    /// A pin written by an older build does not count.
    public static func isHostKeyApproved(host: String) -> Bool {
        HostKeyPin.isApproved(host)
    }

    /// Remembers the key the router just presented. The pin is not changed.
    @discardableResult
    public static func recordPresentedHostKey(_ presented: String, host: String) -> SSHHostKeyVerdict {
        HostKeyPin.record(presented, host: host)
    }

    /// Pins the presented key and no other. Returns false when there is nothing to pin.
    @discardableResult
    public static func pinPresented(host: String) -> Bool {
        guard let presented = presentedHostKey(host: host), !presented.isEmpty else { return false }
        return pinHostKey(presented, host: host)
    }

    /// Pins a specific OpenSSH public key string and records the router fingerprint mapping.
    @discardableResult
    public static func pinHostKey(_ expectedKey: String, host: String) -> Bool {
        let pinned = HostKeyPin.pin(key: expectedKey, for: host)
        if pinned, let fp = pinnedHostKeyFingerprint(host: host) {
            setLastKnownHost(host, forFingerprint: fp)
        }
        return pinned
    }

    /// Pins the presented key and no other. Returns false when there is nothing to pin.
    @discardableResult
    public static func pinPresentedHostKey(host: String) -> Bool {
        pinPresented(host: host)
    }

    public static func presentedHostKeyFingerprint(host: String) -> String? {
        guard let presented = presentedHostKey(host: host) else { return nil }
        return dropbearFingerprint(openSSHPublicKey: presented)
    }

    /// The SHA256 fingerprint of the pinned host key for `host`.
    public static func pinnedHostKeyFingerprint(host: String) -> String? {
        guard let pinned = pinnedHostKey(host: host) else { return nil }
        return dropbearFingerprint(openSSHPublicKey: pinned)
    }

    /// Returns the SHA256 host key fingerprint for `host` (pinned if known, otherwise presented).
    public static func hostKeyFingerprint(host: String) -> String? {
        pinnedHostKeyFingerprint(host: host) ?? presentedHostKeyFingerprint(host: host)
    }

    /// Remembers the router identity mapping between a SHA256 fingerprint and the last known host address.
    public static func setLastKnownHost(_ host: String, forFingerprint fingerprint: String) {
        let trimmedFP = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFP.isEmpty else { return }
        UserDefaults.standard.set(host, forKey: "routerIdentity.host.\(trimmedFP)")
        UserDefaults.standard.set(trimmedFP, forKey: "routerIdentity.fingerprint.\(host)")
    }

    /// Returns the last known host address for a SHA256 host key fingerprint.
    public static func lastKnownHost(forFingerprint fingerprint: String) -> String? {
        let trimmedFP = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFP.isEmpty else { return nil }
        return UserDefaults.standard.string(forKey: "routerIdentity.host.\(trimmedFP)")
    }

    /// Returns the remembered fingerprint for a given host address.
    public static func rememberedFingerprint(forHost host: String) -> String? {
        UserDefaults.standard.string(forKey: "routerIdentity.fingerprint.\(host)")
    }

    /// The `Fingerprint:` value printed by `dropbearkey -y`.
    public static func dropbearFingerprint(openSSHPublicKey: String) -> String? {
        HostKeyPin.dropbearFingerprint(openSSHPublicKey)
    }

    private func connectionEntry(for key: Key, password: String?, connectTimeout: Int) async throws -> (Task<Connection, Error>, Connection) {
        for _ in 0..<2 {
            let task: Task<Connection, Error>
            if let existing = entries[key] {
                task = existing
            } else {
                let rawPassword = password?.isEmpty == false ? password : nil
                let created = Task { try await Connection.open(host: key.host, password: rawPassword, connectTimeout: connectTimeout) }
                entries[key] = created
                task = created
            }
            do {
                let c = try await task.value
                let stillPooled = entries[key] == task
                // An explicit drop removed this slot; close the orphaned channel and retry once on a fresh slot.
                guard stillPooled else {
                    c.channel.close(promise: nil)
                    continue
                }
                if c.channel.isActive {
                    c.channel.closeFuture.whenComplete { [weak self] _ in
                        Task { await self?.forget(key, ifStill: task) }
                    }
                    return (task, c)
                }
                forget(key, ifStill: task)
            } catch {
                forget(key, ifStill: task)
                throw Self.map(error)
            }
        }
        throw SSHTransportError.closed
    }

    private func forget(_ key: Key, ifStill task: Task<Connection, Error>? = nil) {
        if task == nil || entries[key] == task {
            entries[key] = nil
        }
    }

    nonisolated static func map(_ error: Error) -> SSHTransportError {
        if let e = error as? SSHTransportError { return e }
        if let e = error as? ChannelError {
            switch e {
            case .connectTimeout: return .timeout
            case .ioOnClosedChannel, .alreadyClosed: return .closed
            default: break
            }
        }
        var errno: Int32?
        if let e = error as? IOError { errno = e.errnoCode }
        if let e = error as? NIOConnectionError {
            errno = e.connectionErrors.compactMap { ($0.error as? IOError)?.errnoCode }.first
            if e.connectionErrors.contains(where: { ($0.error as? ChannelError).map { if case .connectTimeout = $0 { true } else { false } } ?? false }) {
                return .timeout
            }
        }
        switch errno {
        case ECONNREFUSED: return SSHTransportError(kind: .network, message: "Connection refused")
        case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN: return SSHTransportError(kind: .network, message: "No route to host")
        case ETIMEDOUT: return .timeout
        case ECONNRESET, EPIPE: return SSHTransportError(kind: .closed, message: "Connection reset by peer")
        default: return SSHTransportError(kind: .network, message: "\(error)")
        }
    }
}

// MARK: - Connection

final class Connection: @unchecked Sendable {
    let channel: Channel
    private let handler: NIOSSHHandler

    private init(channel: Channel, handler: NIOSSHHandler) {
        self.channel = channel
        self.handler = handler
    }

    static func open(host: String, password: String?, connectTimeout: Int) async throws -> Connection {
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let authenticated = loop.makePromise(of: Void.self)

        var config = SSHClientConfiguration(
            userAuthDelegate: SingleShotAuth(host: host, password: password),
            serverAuthDelegate: HostKeyPinning(host: host)
        )
        // Dropbear on OpenWrt offers chacha20-poly1305 and aes-ctr only.
        config.transportProtectionSchemes.append(AES128CTR.self)
        config.keyExchangeAlgorithms.append(DiffieHellmanGroup14Sha256.self)
        config.hostname = host

        let channel: Channel
        do {
            var bootstrap = ClientBootstrap(group: loop)
                .connectTimeout(.seconds(Int64(connectTimeout)))
                .channelOption(.socketOption(.tcp_nodelay), value: 1)
                .channelOption(.socketOption(.so_keepalive), value: 1)
            #if canImport(Darwin)
            bootstrap = bootstrap
                .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), SocketOptionName(TCP_KEEPALIVE)), value: 15)
                .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), SocketOptionName(TCP_KEEPINTVL)), value: 5)
                .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), SocketOptionName(TCP_KEEPCNT)), value: 3)
            #endif
            channel = try await bootstrap
                .channelInitializer { ch in
                    ch.eventLoop.makeCompletedFuture {
                        try ch.pipeline.syncOperations.addHandlers([
                            NIOSSHHandler(role: .client(config), allocator: ch.allocator, inboundChildChannelInitializer: nil),
                            HandshakeWatcher(authenticated: authenticated),
                        ])
                    }
                }
                .connect(host: host, port: 22)
                .get()
        } catch {
            authenticated.fail(error)
            throw SSHSessionPool.map(error)
        }

        let guardTimer = loop.scheduleTask(in: .seconds(Int64(connectTimeout + 8))) {
            authenticated.fail(SSHTransportError.timeout)
        }
        do {
            try await withTaskCancellationHandler {
                try await authenticated.futureResult.get()
            } onCancel: {
                authenticated.fail(CancellationError())
                channel.close(promise: nil)
            }
            guardTimer.cancel()
        } catch {
            guardTimer.cancel()
            channel.close(promise: nil)
            throw SSHSessionPool.map(error)
        }
        let handler = try await channel.pipeline.handler(type: NIOSSHHandler.self).get()
        return Connection(channel: channel, handler: handler)
    }

    func exec(_ command: String, stdin: Data?, timeout: Int, channelOpenTimeout: Int = 5) async throws -> SSHExecResult {
        guard channel.isActive else {
            throw SSHTransportError.closed
        }

        let loop = channel.eventLoop
        let created = loop.makePromise(of: Channel.self)
        let done = loop.makePromise(of: SSHExecResult.self)
        let handler = self.handler
        let seconds = max(Int64(timeout), 1)
        let openSeconds = min(max(Int64(channelOpenTimeout), 1), seconds)
        let attempt = SSHExecAttempt()
        let timer = loop.scheduleTask(in: .seconds(seconds)) {
            let error = attempt.timeoutError()
            created.fail(error)
            done.fail(error)
            created.futureResult.whenSuccess { $0.close(promise: nil) }
        }
        defer { timer.cancel() }

        // Fail fast when a half-open socket stalls SSH_MSG_CHANNEL_OPEN.
        // The timer stops at channel-open: once the session channel exists the
        // full command timeout applies, so this callback cannot kill an exec
        // Dropbear has already started.
        let openTimer = loop.scheduleTask(in: .seconds(openSeconds)) {
            guard attempt.openTimeoutShouldAbort else { return }
            let error = attempt.timeoutError()
            created.fail(error)
            done.fail(error)
            created.futureResult.whenSuccess { $0.close(promise: nil) }
        }
        defer { openTimer.cancel() }

        let child: Channel
        do {
            child = try await withTaskCancellationHandler {
                try await loop.flatSubmit {
                    guard self.channel.isActive else {
                        created.fail(SSHTransportError.closed)
                        return created.futureResult
                    }
                    handler.createChannel(created, channelType: .session) { child, _ in
                        child.eventLoop.makeCompletedFuture {
                            // Mark ready on the EventLoop before returning to the Swift executor
                            // so openTimer cannot race and close a newly opened channel.
                            attempt.markChannelReady()
                            openTimer.cancel()
                            try child.pipeline.syncOperations.addHandler(ExecHandler(done: done))
                        }
                    }
                    return created.futureResult
                }.get()
            } onCancel: {
                created.fail(CancellationError())
                done.fail(CancellationError())
                created.futureResult.whenSuccess { $0.close(promise: nil) }
            }
        } catch {
            done.fail(error)
            throw error
        }

        // Channel exists. The open timer must not fire across ExecRequest.
        openTimer.cancel()
        attempt.markChannelReady()

        do {
            // From here a failure can mean the router already received exec.
            attempt.markCommandSubmitted()
            try await child.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)).get()
            if let stdin, !stdin.isEmpty {
                // One window is about 64 KB. A single buffer that is then closed
                // leaves the router with only the first window, and a list upload
                // would store that piece as the whole file.
                var offset = stdin.startIndex
                while offset < stdin.endIndex {
                    try Task.checkCancellation()
                    let end = stdin.index(offset, offsetBy: 16 * 1024, limitedBy: stdin.endIndex) ?? stdin.endIndex
                    try await child.writeAndFlush(SSHChannelData(
                        type: .channel,
                        data: .byteBuffer(ByteBuffer(bytes: stdin[offset..<end]))
                    )).get()
                    offset = end
                }
            }
            try Task.checkCancellation()
            // EOF on stdin, so `cat > file` on the other side finishes.
            try await child.close(mode: .output).get()
        } catch {
            child.close(promise: nil)
            if error is CancellationError || Task.isCancelled {
                // Wait until this channel is gone so the remote command cannot
                // finish saving after the caller has already moved on.
                _ = try? await done.futureResult.get()
                throw CancellationError()
            }
            let transport = (error as? SSHTransportError) ?? SSHSessionPool.map(error)
            let annotated = SSHTransportError(
                kind: transport.kind,
                message: transport.message,
                commandMayHaveStarted: attempt.commandMayHaveStarted || transport.commandMayHaveStarted
            )
            done.fail(annotated)
            child.close(promise: nil)
            throw annotated
        }
        return try await withTaskCancellationHandler {
            let result = try await done.futureResult.get()
            try Task.checkCancellation()
            return result
        } onCancel: {
            child.close(promise: nil)
        }
    }
}

// MARK: - Handlers

/// Completes `authenticated` once the server accepts the user, or fails it
/// with whatever broke the handshake first.
private final class HandshakeWatcher: ChannelInboundHandler {
    typealias InboundIn = Any

    private let authenticated: EventLoopPromise<Void>
    private var settled = false

    init(authenticated: EventLoopPromise<Void>) {
        self.authenticated = authenticated
    }

    deinit {
        settle(SSHTransportError.closed)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { settle(nil) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        settle(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        settle(SSHTransportError.closed)
        context.fireChannelInactive()
    }

    private func settle(_ error: Error?) {
        guard !settled else { return }
        settled = true
        if let error { authenticated.fail(error) } else { authenticated.succeed(()) }
    }
}

/// Collects stdout, stderr and the exit status of one exec channel.
private final class ExecHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private static let maxBufferBytes = 64 * 1024 * 1024
    private let done: EventLoopPromise<SSHExecResult>
    private var out = Data()
    private var err = Data()
    private var exitCode: Int32?
    private var settled = false

    init(done: EventLoopPromise<SSHExecResult>) {
        self.done = done
    }

    deinit {
        settle(.failure(SSHTransportError.closed))
    }

    func handlerAdded(context: ChannelHandlerContext) {
        // Keep the channel open after the remote EOF so the exit status,
        // which Dropbear sends after it, still arrives.
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { error in
            context.fireErrorCaught(error)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(var buffer) = message.data,
              let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
        switch message.type {
        case .channel:
            if out.count + bytes.count > Self.maxBufferBytes {
                settle(.failure(SSHTransportError(kind: .rejected, message: "Output exceeded maximum buffer size")))
                context.close(promise: nil)
                return
            }
            out.append(contentsOf: bytes)
        case .stdErr:
            if err.count + bytes.count > Self.maxBufferBytes {
                settle(.failure(SSHTransportError(kind: .rejected, message: "Stderr exceeded maximum buffer size")))
                context.close(promise: nil)
                return
            }
            err.append(contentsOf: bytes)
        default: break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let status as SSHChannelRequestEvent.ExitStatus:
            exitCode = Int32(truncatingIfNeeded: status.exitStatus)
        case is SSHChannelRequestEvent.ExitSignal:
            exitCode = exitCode ?? 255
        case is ChannelFailureEvent:
            settle(.failure(SSHTransportError(kind: .rejected, message: "exec request rejected by server")))
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        settle(.failure(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if let exitCode {
            settle(.success(SSHExecResult(exitCode: exitCode, stdout: out, stderr: err)))
        } else {
            settle(.failure(SSHTransportError.closed))
        }
        context.fireChannelInactive()
    }

    private func settle(_ result: Result<SSHExecResult, Error>) {
        guard !settled else { return }
        settled = true
        done.completeWith(result)
    }
}

// MARK: - Delegates

/// Offers password authentication once. Passwordless ("none") login is never
/// offered. Any rejection or missing password ends the handshake with
/// "Permission denied" instead of leaving the connection hanging.
private final class SingleShotAuth: NIOSSHClientUserAuthenticationDelegate {
    private let host: String
    private let password: String?
    private var offered = false

    init(host: String, password: String?) {
        self.host = host
        self.password = password
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        // Host-key check runs first. The saved password is offered only when
        // this handshake's key is already the pinned one.
        guard HostKeyPin.verdict(host: host) == .matches else {
            nextChallengePromise.fail(SSHTransportError(
                kind: .hostKey,
                message: "Host key verification failed"
            ))
            return
        }
        guard !offered, let password, !password.isEmpty, availableMethods.contains(.password) else {
            nextChallengePromise.fail(SSHTransportError.auth)
            return
        }
        offered = true
        nextChallengePromise.succeed(.init(username: "root", serviceName: "", offer: .password(.init(password: password))))
    }
}

/// Accepts a host key only when it is the one the user already pinned.
/// An unknown or different key is rejected and the pin is left unchanged.
private final class HostKeyPinning: NIOSSHClientServerAuthenticationDelegate {
    private let host: String

    init(host: String) {
        self.host = host
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        if HostKeyPin.record(presented, host: host) == .matches {
            validationCompletePromise.succeed(())
        } else {
            validationCompletePromise.fail(SSHTransportError(
                kind: .hostKey,
                message: "Host key verification failed"
            ))
        }
    }
}

public enum SSHHostKeyVerdict: Sendable, Equatable {
    /// Nothing is pinned yet, or the router has not presented a key.
    case unknown
    /// The presented key is the pinned key.
    case matches
    /// The presented key is not the pinned key.
    case differs
}

public enum HostKeyPin {
    public static let presentedKeyDidChangeNotification = Notification.Name("RouterPilot.presentedHostKeyDidChange")
    public static func defaultsKey(_ host: String) -> String { "sshHostKey.\(host)" }
    public static func presentedKey(_ host: String) -> String { "sshPresentedHostKey.\(host)" }
    public static func approvalKey(_ host: String) -> String { "sshApproveNextHostKey.\(host)" }
    public static func approvedKey(_ host: String) -> String { "sshHostKeyApproved.\(host)" }

    public static func isApproved(_ host: String) -> Bool {
        Keychain.isHostKeyApproved(for: host)
    }

    public static func stored(_ key: String) -> String? {
        if key.starts(with: "sshHostKey.") {
            let host = String(key.dropFirst("sshHostKey.".count))
            return Keychain.pinnedHostKey(for: host)
        }
        guard let value = UserDefaults.standard.string(forKey: key), !value.isEmpty else { return nil }
        return value
    }

    public static func clearPresentedKey(host: String) {
        UserDefaults.standard.removeObject(forKey: presentedKey(host))
    }

    public static func verdict(host: String) -> SSHHostKeyVerdict {
        guard let presented = stored(presentedKey(host)) else {
            return .unknown
        }
        guard let pinned = Keychain.pinnedHostKey(for: host) else {
            return .unknown
        }
        if pinned != presented { return .differs }
        // The same bytes are not enough: the user has to trust this key.
        return isApproved(host) ? .matches : .unknown
    }

    /// Saves `presented` for the connection screen. Does not replace the pin.
    static func record(_ presented: String, host: String) -> SSHHostKeyVerdict {
        let trimmed = presented.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return verdict(host: host) }
        let key = presentedKey(host)
        let previous = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(trimmed, forKey: key)
        if previous != trimmed {
            NotificationCenter.default.post(
                name: presentedKeyDidChangeNotification,
                object: nil,
                userInfo: ["host": host]
            )
        }
        return verdict(host: host)
    }

    /// Copies the presented key onto the pin and marks that choice as the user's.
    public static func pinPresented(host: String) -> Bool {
        guard let presented = stored(presentedKey(host)), !presented.isEmpty else { return false }
        return pin(key: presented, for: host)
    }

    /// Pins a specific OpenSSH public key string (avoiding TOCTOU against concurrent probes).
    public static func pin(key expectedKey: String, for host: String) -> Bool {
        let trimmed = expectedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let previousPin = Keychain.pinnedHostKey(for: host)
        guard Keychain.savePinnedHostKey(trimmed, for: host) else { return false }
        guard Keychain.setHostKeyApproved(true, for: host) else {
            if let previousPin {
                _ = Keychain.savePinnedHostKey(previousPin, for: host)
            } else {
                Keychain.deletePinnedHostKey(for: host)
            }
            return false
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey(host))
        UserDefaults.standard.removeObject(forKey: approvedKey(host))
        UserDefaults.standard.removeObject(forKey: approvalKey(host))
        return true
    }

    /// SHA256 of the SSH public-key blob, unpadded, with a `SHA256:` prefix.
    /// `dropbearkey -y` prints this after `Fingerprint: `.
    static func dropbearFingerprint(_ openSSHPublicKey: String) -> String? {
        let parts = openSSHPublicKey.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
        let remainder = b64.count % 4
        if remainder != 0 { b64.append(String(repeating: "=", count: 4 - remainder)) }
        guard let blob = Data(base64Encoded: b64) else { return nil }
        let encoded = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + encoded.replacingOccurrences(of: "=", with: "")
    }
}
