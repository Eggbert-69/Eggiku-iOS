import EggikuSourceAPI
import ImageIO
import UIKit

/// Downloads, resizes and decodes images off the main thread, and keeps memory bounded.
actor ImageLoader {
    static let shared = ImageLoader()

    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage, any Error>] = [:]
    private let session: URLSession

    enum Failure: Error { case badStatus(Int), notAnImage }

    init() {
        memory.totalCostLimit = 160 * 1024 * 1024
        let setup = URLSessionConfiguration.default
        setup.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 400 << 20, directory: .cachesDirectory.appending(path: "images"))
        setup.httpMaximumConnectionsPerHost = 4
        setup.waitsForConnectivity = false
        setup.httpCookieStorage = nil
        setup.httpAdditionalHeaders = ["User-Agent": "Eggiku/1.0"]
        session = URLSession(configuration: setup)
    }

    /// `width` is in pixels. The image is never made larger than the original.
    func image(_ request: URLRequest, width: Int, report: (@Sendable (ImageReport) async -> Void)? = nil) async throws -> UIImage {
        let key = "\(request.url?.absoluteString ?? "")#\(width)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let task = running[key] { return try await task.value }
        let session = session
        let task = Task.detached(priority: .userInitiated) {
            let data = try await Self.fetch(request, session, report: report)
            try Task.checkCancellation()
            return try Self.decode(data, width: width)
        }
        running[key] = task
        defer { running[key] = nil }
        let image = try await task.value
        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        memory.setObject(image, forKey: key as NSString, cost: cost)
        return image
    }

    func clearMemory() { memory.removeAllObjects() }

    /// True for a whole picture, not one cut off partway.
    nonisolated static func isComplete(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    nonisolated static func fetch(_ request: URLRequest, _ session: URLSession, report: (@Sendable (ImageReport) async -> Void)? = nil) async throws -> Data {
        guard let url = request.url else { throw URLError(.badURL) }
        #if DEBUG
        if url.scheme == DemoArt.scheme { return try DemoArt.data(for: url) }
        #endif
        if url.scheme == LocalSource.scheme { return try LocalSource.data(for: url) }
        if url.isFileURL { return try Data(contentsOf: url, options: .mappedIfSafe) }
        let start = ContinuousClock.now
        func send(_ success: Bool, _ bytes: Int, _ response: URLResponse?) {
            guard let report else { return }
            let hit = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Cache")?.hasPrefix("HIT") == true
            let time = start.duration(to: .now) / .milliseconds(1)
            Task { await report(ImageReport(url: url, success: success, cached: hit, bytes: bytes, milliseconds: Int(time))) }
        }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch {
            if (error as? URLError)?.code != .cancelled, !Task.isCancelled { send(false, 0, nil) }
            throw error
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        // An error page can arrive looking like a success, so check that it's a picture.
        let isPicture = isComplete(data)
        send(status == 200 && isPicture, data.count, response)
        guard status == 200 else { throw Failure.badStatus(status) }
        guard isPicture else { throw Failure.notAnImage }
        return data
    }

    private nonisolated static func decode(_ data: Data, width: Int) throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let fullWidth = info[kCGImagePropertyPixelWidth] as? Int,
              let fullHeight = info[kCGImagePropertyPixelHeight] as? Int, fullWidth > 0
        else { throw Failure.notAnImage }
        let scale = min(1, Double(width) / Double(fullWidth))
        let longest = Int((Double(max(fullWidth, fullHeight)) * scale).rounded(.up))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Failure.notAnImage }
        return UIImage(cgImage: image)
    }
}
