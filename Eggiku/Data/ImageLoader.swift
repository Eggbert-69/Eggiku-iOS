import EggikuSourceAPI
import EggikuSuwayomi
import ImageIO
import UIKit

/// A decoded picture, ready to draw. Very tall ones are cut into pieces.
nonisolated final class Picture: Sendable {
    let size: CGSize
    let pieces: [UIImage]
    /// The tallest piece, in pixels.
    static let tallest = 2048

    init(_ image: UIImage) {
        size = image.size
        // Done here, off the main thread. Otherwise it happens in the frame where the picture first appears, and scrolling stutters.
        func ready(_ image: UIImage) -> UIImage { image.preparingForDisplay() ?? image }
        guard let whole = image.cgImage, whole.height > Self.tallest * 2 else {
            pieces = [ready(image)]
            return
        }
        let parts = stride(from: 0, to: whole.height, by: Self.tallest).compactMap { top in
            whole.cropping(to: CGRect(x: 0, y: top, width: whole.width, height: min(Self.tallest, whole.height - top))).map { ready(UIImage(cgImage: $0)) }
        }
        pieces = parts.reduce(0) { $0 + $1.size.height } == size.height ? parts : [ready(image)]
    }

    var cost: Int { pieces.reduce(0) { $0 + ($1.cgImage?.bytesPerRow ?? 0) * ($1.cgImage?.height ?? 0) } }
}

/// Downloads, resizes and decodes images off the main thread, and keeps memory bounded.
actor ImageLoader {
    static let shared = ImageLoader()

    private let memory = NSCache<NSString, Picture>()
    private struct Load {
        var task: Task<Picture, any Error>
        var waiting: Set<UUID>
    }
    private var running: [String: Load] = [:]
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

    /// For covers, which are never tall enough to be cut up.
    func image(_ request: URLRequest, width: Int, report: (@Sendable (ImageReport) async -> Void)? = nil) async throws -> UIImage {
        guard let image = try await picture(request, width: width, report: report).pieces.first else { throw Failure.notAnImage }
        return image
    }

    /// `width` is in pixels. The picture is never made larger than the original.
    func picture(_ request: URLRequest, width: Int, report: (@Sendable (ImageReport) async -> Void)? = nil) async throws -> Picture {
        let key = "\(request.url?.absoluteString ?? "")#\(width)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let me = UUID()
        let task: Task<Picture, any Error>
        if let load = running[key] {
            task = load.task
        } else {
            let session = session
            task = Task.detached(priority: .userInitiated) {
                let data = try await Self.fetch(request, session, report: report)
                try Task.checkCancellation()
                return Picture(try Self.decode(data, width: width))
            }
            running[key] = Load(task: task, waiting: [])
        }
        running[key]?.waiting.insert(me)
        let result = await withTaskCancellationHandler { await task.result } onCancel: { Task { await self.leave(key, me) } }
        leave(key, me)
        try Task.checkCancellation()
        let image = try result.get()
        // Signed out while it was loading: it belongs to nobody now.
        if let url = request.url, url.scheme == SuwayomiServer.scheme, HomeAccess.shared.connection(url.host()) == nil { throw Failure.badStatus(401) }
        memory.setObject(image, forKey: key as NSString, cost: image.cost)
        return image
    }

    /// Loading stops once nobody is waiting for the picture any more.
    private func leave(_ key: String, _ id: UUID) {
        guard running[key]?.waiting.remove(id) != nil, running[key]?.waiting.isEmpty == true else { return }
        running[key]?.task.cancel()
        running[key] = nil
    }

    func clearMemory() { memory.removeAllObjects() }

    /// Used when signing in or out, so one account never sees another's pictures.
    func forgetHome() {
        for (key, load) in running where key.hasPrefix(SuwayomiServer.scheme) {
            load.task.cancel()
            running[key] = nil
        }
        memory.removeAllObjects()
    }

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
        if url.scheme == SuwayomiServer.scheme { return try await fetchHome(url, wifiOnly: !session.configuration.allowsCellularAccess) }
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

    /// Your own server's pictures: signed in, never cached on disk and never reported to anyone.
    private nonisolated static func fetchHome(_ url: URL, wifiOnly: Bool) async throws -> Data {
        guard let connection = HomeAccess.shared.connection(url.host()) else { throw Failure.badStatus(401) }
        let (data, response) = try await connection.picture(url, wifiOnly: wifiOnly)
        if SuwayomiServer.wantsSignIn(response) { throw Failure.badStatus(401) }
        guard response.statusCode == 200 else { throw Failure.badStatus(response.statusCode) }
        guard isComplete(data) else { throw Failure.notAnImage }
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
