import CryptoKit
import Foundation
#if os(macOS)
import AppKit
private typealias PlatformIconImage = NSImage
#elseif os(iOS)
import UIKit
private typealias PlatformIconImage = UIImage
#endif
import SwiftUI

/// Disk cache for a PNG or JPEG that belongs to one LAN device.
/// The session is ephemeral: no cookies, no credential store, no shared
/// `URLSession`. The transfer stops past `IconImageBytes.maxCount` and never
/// follows a redirect.
enum DeviceIconCache {
    #if os(macOS) || os(iOS)
    private static let decodedCache: NSCache<NSString, PlatformIconImage> = {
        let cache = NSCache<NSString, PlatformIconImage>()
        cache.countLimit = 200
        return cache
    }()
    #endif

    private static let lock = NSLock()
    private static var inFlight: Set<String> = []
    private static var negativeCache: [String: Date] = [:]
    private static let negativeCacheTTL: TimeInterval = 3600 // 1 hour TTL for unreachable hosts

    public static func resetTestingState() {
        lock.withLock {
            inFlight.removeAll()
            negativeCache.removeAll()
        }
        #if os(macOS) || os(iOS)
        decodedCache.removeAllObjects()
        #endif
    }

    private static var dir: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RouterPilot/DeviceIcons", isDirectory: true)
    }

    static func fileURL(for remote: String) -> URL? {
        guard let dir else { return nil }
        let digest = SHA256.hash(data: Data(remote.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(hex + ".img")
    }

    @MainActor
    static func cachedImage(for remote: String) -> Image? {
        #if os(iOS)
        return decodedCache.object(forKey: remote as NSString).map { Image(uiImage: $0) }
        #elseif os(macOS)
        return decodedCache.object(forKey: remote as NSString).map { Image(nsImage: $0) }
        #else
        return nil
        #endif
    }

    /// Warms `decodedCache` from disk and decodes PNG/JPEG off the main thread.
    static func loadCachedImage(for remote: String) async -> Image? {
        if let hit = await MainActor.run(body: { cachedImage(for: remote) }) {
            return hit
        }
        guard let url = fileURL(for: remote) else { return nil }
        #if os(macOS) || os(iOS)
        let decoded: PlatformIconImage? = await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path),
                  let raw = try? Data(contentsOf: url),
                  IconImageBytes.isPNGOrJPEG(raw),
                  let img = PlatformIconImage(data: raw) else { return nil }
            decodedCache.setObject(img, forKey: remote as NSString)
            return img
        }.value
        guard let decoded else { return nil }
        #if os(iOS)
        return Image(uiImage: decoded)
        #else
        return Image(nsImage: decoded)
        #endif
        #else
        return nil
        #endif
    }

    static func prefetch(_ remote: String, deviceIP: String) {
        guard !DemoMode.isOfflineActive else { return }
        guard let canonical = IconURLPolicy.canonical(remote, deviceIP: deviceIP),
              let remoteURL = URL(string: canonical),
              let dest = fileURL(for: canonical) else { return }
        if FileManager.default.fileExists(atPath: dest.path) { return }

        let shouldFetch = lock.withLock { () -> Bool in
            if let failedAt = negativeCache[canonical], Date().timeIntervalSince(failedAt) < negativeCacheTTL {
                return false
            }
            if inFlight.contains(canonical) {
                return false
            }
            inFlight.insert(canonical)
            return true
        }
        guard shouldFetch else { return }

        Task.detached(priority: .utility) {
            defer {
                lock.withLock { _ = inFlight.remove(canonical) }
            }
            guard let data = await IconTransfer.fetch(remoteURL),
                  IconImageBytes.isPNGOrJPEG(data) else {
                lock.withLock { negativeCache[canonical] = Date() }
                return
            }
            let dir = dest.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dest, options: .atomic)
            #if os(macOS) || os(iOS)
            if let img = PlatformIconImage(data: data) {
                decodedCache.setObject(img, forKey: canonical as NSString)
            }
            #endif
        }
    }
}

enum IconTransfer {
    static func fetch(_ url: URL) async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        let box = TransferBox()
        let session = URLSession(configuration: config, delegate: box, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 3
        let dataTask = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.start(dataTask, continuation: continuation)
            }
        } onCancel: {
            box.cancel(dataTask)
        }
    }
}

private final class TransferBox: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?
    private var received = Data()
    private var failed = false
    private var completed = false
    private var cancelledBeforeStart = false

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Data?, Never>) {
        lock.lock()
        if completed || cancelledBeforeStart {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel(_ task: URLSessionDataTask) {
        lock.lock()
        failed = true
        if continuation == nil {
            cancelledBeforeStart = true
        }
        lock.unlock()
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            lock.lock(); failed = true; lock.unlock()
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(IconImageBytes.maxCount) {
            lock.lock(); failed = true; lock.unlock()
            completionHandler(.cancel)
            return
        }
        let type = http.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if !type.isEmpty && type != "image/png" && type != "image/jpeg" && type != "image/jpg" {
            lock.lock(); failed = true; lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let over = received.count + data.count > IconImageBytes.maxCount
        if over {
            failed = true
            received.removeAll()
        } else {
            received.append(data)
        }
        lock.unlock()
        if over {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock(); failed = true; lock.unlock()
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        completed = true
        let okData = (error == nil && !failed) ? received : nil
        let cont = continuation
        continuation = nil
        lock.unlock()
        let validated = okData.flatMap { IconImageBytes.isPNGOrJPEG($0) ? $0 : nil }
        cont?.resume(returning: validated)
    }
}
