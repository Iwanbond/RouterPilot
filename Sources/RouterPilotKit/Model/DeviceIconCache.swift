import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import SwiftUI

/// Disk cache for a PNG or JPEG that belongs to one LAN device.
/// The session is ephemeral: no cookies, no credential store, no shared
/// `URLSession`. The transfer stops past `IconImageBytes.maxCount` and never
/// follows a redirect.
enum DeviceIconCache {
    private static let memoryCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 200
        return cache
    }()

    private static var dir: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RouterPilot/DeviceIcons", isDirectory: true)
    }

    private static func fileURL(for remote: String) -> URL? {
        guard let dir else { return nil }
        let digest = remote.utf8.reduce(into: UInt64(5381)) { h, b in h = ((h &<< 5) &+ h) &+ UInt64(b) }
        return dir.appendingPathComponent(String(digest, radix: 16) + ".img")
    }

    @MainActor
    static func cachedImage(for remote: String) -> Image? {
        guard let nsData = memoryCache.object(forKey: remote as NSString) else { return nil }
        return image(nsData as Data)
    }

    /// Warms `memoryCache` from disk off the main thread and returns the decoded image on `@MainActor`.
    static func loadCachedImage(for remote: String) async -> Image? {
        if let hit = await MainActor.run(body: { cachedImage(for: remote) }) {
            return hit
        }
        guard let url = fileURL(for: remote) else { return nil }
        let data: Data? = await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path),
                  let raw = try? Data(contentsOf: url),
                  IconImageBytes.isPNGOrJPEG(raw) else { return nil }
            memoryCache.setObject(raw as NSData, forKey: remote as NSString)
            return raw
        }.value
        guard let data else { return nil }
        return await MainActor.run { image(data) }
    }

    static func prefetch(_ remote: String, deviceIP: String) {
        guard let canonical = IconURLPolicy.canonical(remote, deviceIP: deviceIP),
              let remoteURL = URL(string: canonical),
              let dest = fileURL(for: canonical) else { return }
        if FileManager.default.fileExists(atPath: dest.path) { return }
        Task.detached(priority: .utility) {
            guard let data = await IconTransfer.fetch(remoteURL),
                  IconImageBytes.isPNGOrJPEG(data) else { return }
            let dir = dest.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dest, options: .atomic)
            memoryCache.setObject(data as NSData, forKey: canonical as NSString)
        }
    }

    private static func image(_ data: Data) -> Image? {
        #if os(iOS)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #elseif os(macOS)
        return NSImage(data: data).map { Image(nsImage: $0) }
        #else
        return nil
        #endif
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
            dataTask.cancel()
        }
    }
}

private final class TransferBox: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?
    private var received = Data()
    private var failed = false

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Data?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
        task.resume()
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
        let okData = (error == nil && !failed) ? received : nil
        let cont = continuation
        continuation = nil
        lock.unlock()
        let validated = okData.flatMap { IconImageBytes.isPNGOrJPEG($0) ? $0 : nil }
        cont?.resume(returning: validated)
    }
}
