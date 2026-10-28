import Foundation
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
    public var errorDescription: String? { message }

    static let auth = SSHTransportError(kind: .auth, message: "Permission denied (publickey,password).")
    static let timeout = SSHTransportError(kind: .timeout, message: "Connection timed out")
    static let closed = SSHTransportError(kind: .closed, message: "Connection closed by remote host")
}

/// In-process SSH client shared by iOS and macOS.
///
/// One authenticated connection per host and password is kept open and every
/// command runs in its own session channel on it. The connection stays inside
/// the app process on both iOS and macOS.
public final class SSHSessionPool: @unchecked Sendable {
    public static let shared = SSHSessionPool()

    private struct Key: Hashable {
        let host: String
        let password: String?
        /// Separate connections so a hung health read does not queue a short stats read.
        let lane: String
    }

    private let lock = NSLock()
    private var entries: [Key: Task<Connection, Error>] = [:]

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
        let key = Key(host: host, password: password?.isEmpty == false ? password : nil, lane: lane)
        let conn = try await connection(for: key, connectTimeout: connectTimeout)
        do {
            return try await conn.exec(command, stdin: stdin, timeout: timeout)
        } catch {
            let mapped = Self.map(error)
            if !conn.channel.isActive || mapped.kind == .closed {
                forget(key)
                conn.channel.close(promise: nil)
            }
            if let e = error as? SSHTransportError { throw e }
            throw conn.channel.isActive ? mapped : SSHTransportError.closed
        }
    }

    /// Closes every connection to `host`.
    public func drop(host: String) {
        let victims: [Task<Connection, Error>] = lock.withLock {
            let keys = entries.keys.filter { $0.host == host }
            return keys.compactMap { entries.removeValue(forKey: $0) }
        }
        for t in victims {
            Task { try? await t.value.channel.close() }
        }
    }

    public func dropAll() {
        let victims = lock.withLock { () -> [Task<Connection, Error>] in
            defer { entries.removeAll() }
            return Array(entries.values)
        }
        for t in victims {
            Task { try? await t.value.channel.close() }
        }
    }

    /// Forgets the pinned host key, e.g. after the router was reflashed,
    /// and permits the next key presented by `host` to be pinned.
    public static func forgetHostKey(host: String) {
        UserDefaults.standard.removeObject(forKey: HostKeyPinning.defaultsKey(host))
        UserDefaults.standard.set(true, forKey: HostKeyPinning.approvalKey(host))
    }

    /// True when `host` already has a user-approved pinned SSH host key.
    public static func hasKnownHostKey(host: String) -> Bool {
        guard let key = UserDefaults.standard.string(forKey: HostKeyPinning.defaultsKey(host)) else { return false }
        return !key.isEmpty
    }

    private func connection(for key: Key, connectTimeout: Int) async throws -> Connection {
        for _ in 0..<2 {
            let task: Task<Connection, Error> = lock.withLock {
                if let t = entries[key] { return t }
                let t = Task { try await Connection.open(host: key.host, password: key.password, connectTimeout: connectTimeout) }
                entries[key] = t
                return t
            }
            do {
                let c = try await task.value
                if c.channel.isActive {
                    c.channel.closeFuture.whenComplete { [weak self] _ in
                        self?.forget(key, ifStill: task)
                    }
                    return c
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
        lock.withLock {
            if task == nil || entries[key] == task { entries[key] = nil }
        }
    }

    static func map(_ error: Error) -> SSHTransportError {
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
            userAuthDelegate: SingleShotAuth(password: password),
            serverAuthDelegate: HostKeyPinning(host: host)
        )
        // Dropbear on OpenWrt offers chacha20-poly1305 and aes-ctr only.
        config.transportProtectionSchemes.append(AES128CTR.self)
        config.keyExchangeAlgorithms.append(DiffieHellmanGroup14Sha256.self)
        config.hostname = host

        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: loop)
                .connectTimeout(.seconds(Int64(connectTimeout)))
                .channelOption(.socketOption(.tcp_nodelay), value: 1)
                .channelOption(.socketOption(.so_keepalive), value: 1)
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
            try await authenticated.futureResult.get()
            guardTimer.cancel()
        } catch {
            guardTimer.cancel()
            channel.close(promise: nil)
            throw SSHSessionPool.map(error)
        }
        let handler = try await channel.pipeline.handler(type: NIOSSHHandler.self).get()
        return Connection(channel: channel, handler: handler)
    }

    func exec(_ command: String, stdin: Data?, timeout: Int) async throws -> SSHExecResult {
        guard channel.isActive else {
            throw SSHTransportError.closed
        }

        let loop = channel.eventLoop
        let done = loop.makePromise(of: SSHExecResult.self)
        let handler = self.handler

        let child: Channel
        do {
            child = try await loop.flatSubmit {
                guard self.channel.isActive else {
                    let created = loop.makePromise(of: Channel.self)
                    created.fail(SSHTransportError.closed)
                    return created.futureResult
                }
                let created = loop.makePromise(of: Channel.self)
                handler.createChannel(created, channelType: .session) { child, _ in
                    child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(ExecHandler(done: done))
                    }
                }
                return created.futureResult
            }.get()
        } catch {
            done.fail(error)
            throw error
        }

        let timer = loop.scheduleTask(in: .seconds(Int64(timeout))) {
            done.fail(SSHTransportError.timeout)
            child.close(promise: nil)
        }
        defer { timer.cancel() }

        do {
            try await child.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)).get()
            if let stdin, !stdin.isEmpty {
                try await child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: stdin)))).get()
            }
            // EOF on stdin, so `cat > file` on the other side finishes.
            try await child.close(mode: .output).get()
        } catch {
            done.fail(error)
            child.close(promise: nil)
        }
        return try await done.futureResult.get()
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
        case .channel: out.append(contentsOf: bytes)
        case .stdErr: err.append(contentsOf: bytes)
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
    private let password: String?
    private var offered = false

    init(password: String?) {
        self.password = password
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard !offered, let password, !password.isEmpty, availableMethods.contains(.password) else {
            nextChallengePromise.fail(SSHTransportError.auth)
            return
        }
        offered = true
        nextChallengePromise.succeed(.init(username: "root", serviceName: "", offer: .password(.init(password: password))))
    }
}

/// Accepts and stores the router's SSH host key automatically; authentication is gated by the administrator password.
private final class HostKeyPinning: NIOSSHClientServerAuthenticationDelegate {
    private let host: String

    init(host: String) {
        self.host = host
    }

    static func defaultsKey(_ host: String) -> String { "sshHostKey.\(host)" }
    static func approvalKey(_ host: String) -> String { "sshApproveNextHostKey.\(host)" }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        let key = Self.defaultsKey(host)
        UserDefaults.standard.set(presented, forKey: key)
        validationCompletePromise.succeed(())
    }
}
