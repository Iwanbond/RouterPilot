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
    private final class CachedIconBox {
        let image: Image
        init(_ image: Image) { self.image = image }
    }

    private static let memoryCache: NSCache<NSString, AnyObject> = {
        let cache = NSCache<NSString, AnyObject>()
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

    static func cachedImage(for remote: String) -> Image? {
        let key = remote as NSString
        if let box = memoryCache.object(forKey: key) as? CachedIconBox {
            return box.image
        }
        guard let url = fileURL(for: remote),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              IconImageBytes.isPNGOrJPEG(data),
              let img = image(data) else { return nil }
        memoryCache.setObject(CachedIconBox(img), forKey: key)
        return img
    }

    static func prefetch(_ remote: String, deviceIP: String) {
        guard let canonical = IconURLPolicy.canonical(remote, deviceIP: deviceIP),
              let remoteURL = URL(string: canonical),
              let dest = fileURL(for: canonical) else { return }
        if FileManager.default.fileExists(atPath: dest.path) { return }
        Task.detached(priority: .utility) {
            guard let data = await IconTransfer.fetch(remoteURL) else { return }
            let dir = dest.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dest, options: .atomic)
            if IconImageBytes.isPNGOrJPEG(data), let img = image(data) {
                memoryCache.setObject(CachedIconBox(img), forKey: canonical as NSString)
            }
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
        return await withCheckedContinuation { continuation in
            box.continuation = continuation
            session.dataTask(with: request).resume()
        }
    }
}

private final class TransferBox: NSObject, URLSessionDataDelegate {
    var continuation: CheckedContinuation<Data?, Never>?
    private var received = Data()
    private var failed = false

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            failed = true
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(IconImageBytes.maxCount) {
            failed = true
            completionHandler(.cancel)
            return
        }
        let type = http.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if !type.isEmpty && type != "image/png" && type != "image/jpeg" && type != "image/jpg" {
            failed = true
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if received.count + data.count > IconImageBytes.maxCount {
            failed = true
            received.removeAll()
            dataTask.cancel()
            return
        }
        received.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failed = true
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = (error == nil && !failed) ? received : nil
        let ok = data.flatMap { IconImageBytes.isPNGOrJPEG($0) ? $0 : nil }
        continuation?.resume(returning: ok)
        continuation = nil
    }
}
