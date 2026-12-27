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
        session = URLSession(configuration: setup)
    }

    /// `width` is in pixels. The image is never made larger than the original.
    func image(_ request: URLRequest, width: Int) async throws -> UIImage {
        let key = "\(request.url?.absoluteString ?? "")#\(width)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let task = running[key] { return try await task.value }
        let session = session
        let task = Task.detached(priority: .userInitiated) {
            let data = try await Self.data(request, session)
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

    private nonisolated static func data(_ request: URLRequest, _ session: URLSession) async throws -> Data {
        guard let url = request.url else { throw URLError(.badURL) }
        #if DEBUG
        if url.scheme == DemoArt.scheme { return try DemoArt.data(for: url) }
        #endif
        if url.isFileURL { return try Data(contentsOf: url, options: .mappedIfSafe) }
        let (data, response) = try await session.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Failure.badStatus(status) }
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
