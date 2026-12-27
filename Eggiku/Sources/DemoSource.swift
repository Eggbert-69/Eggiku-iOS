#if DEBUG
import EggikuSourceAPI
import UIKit

/// Made-up series with drawn art, for checking screens without real comics.
nonisolated struct DemoSource: ComicSource {
    let id = "demo"
    let name = "Sample comics"

    static let titles = [
        "Paper Lanterns", "Northbound", "The Clockmaker's Apprentice", "Salt and Cedar", "Second Sunrise",
        "Harbor Lights", "A Quiet Kind of Thunder", "Moss", "Tin Astronaut", "Glasshouse", "Ember Road", "Low Tide"
    ]
    static let counts = [639, 354, 122, 260, 278, 306, 1346, 235, 228, 465, 252, 323]
    static let read = [392, 351, 98, 201, 77, 250, 666, 138, 114, 27, 47, 30]

    static func series(_ index: Int) -> Series {
        Series(
            id: "s\(index)", sourceID: "demo", title: titles[index],
            summary: "A made-up series used to check the app.", authors: ["Sample Author"], tags: ["Drama"],
            status: .ongoing, layout: .strip, coverURL: URL(string: "\(DemoArt.scheme)://cover/\(index)"))
    }

    private func page(_ items: [Series], _ page: Int) -> ResultPage<Series> {
        ResultPage(items: page == 1 ? items : [], hasMore: false)
    }

    func search(_ query: SearchQuery, page number: Int) async throws -> ResultPage<Series> {
        page(Self.titles.indices.map(Self.series).filter { query.text.isEmpty || $0.title.localizedCaseInsensitiveContains(query.text) }, number)
    }
    func latest(page number: Int) async throws -> ResultPage<Series> { page(Self.titles.indices.map(Self.series), number) }
    func popular(page number: Int) async throws -> ResultPage<Series> { page(Self.titles.indices.reversed().map(Self.series), number) }

    func series(id: String) async throws -> Series {
        guard let index = Int(id.dropFirst()), Self.titles.indices.contains(index) else { throw SourceError.notFound }
        return Self.series(index)
    }

    static func chapters(_ index: Int) -> [Chapter] {
        (1...counts[index]).reversed().map { number in
            Chapter(id: "s\(index)-c\(number)", seriesID: "s\(index)", number: "\(number)", groups: ["Sample"],
                    publishedAt: Date.now.addingTimeInterval(-Double(counts[index] - number) * 86_400), pageCount: 12)
        }
    }
    func chapters(seriesID: String) async throws -> [Chapter] {
        guard let index = Int(seriesID.dropFirst()) else { throw SourceError.notFound }
        return Self.chapters(index)
    }

    func pages(chapterID: String) async throws -> PageSet {
        PageSet(pages: (0..<12).map { index in
            PageImage(index: index, request: URLRequest(url: URL(string: "\(DemoArt.scheme)://page/\(index)")!))
        }, fetchedAt: .now)
    }
    func reportImage(_ report: ImageReport) async {}
}

nonisolated enum DemoArt {
    static let scheme = "eggiku-demo"

    static func data(for url: URL) throws -> Data {
        let index = Int(url.lastPathComponent) ?? 0
        return url.host() == "cover" ? cover(index) : page(index)
    }

    private static func format() -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return format
    }

    private static func cover(_ index: Int) -> Data {
        let size = CGSize(width: 800, height: 1140)
        let hue = CGFloat((index * 47 + 12) % 360) / 360
        return UIGraphicsImageRenderer(size: size, format: format()).jpegData(withCompressionQuality: 0.85) { context in
            let c = context.cgContext
            let top = UIColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1)
            let bottom = UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.35, alpha: 1)
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            UIColor.white.withAlphaComponent(0.85).setFill()
            c.fillEllipse(in: CGRect(x: 420 - CGFloat(index % 3) * 120, y: 170, width: 230, height: 230))
            for layer in 0..<4 {
                UIColor(hue: hue, saturation: 0.7, brightness: 0.5 - CGFloat(layer) * 0.1, alpha: 0.85).setFill()
                let base = 560 + CGFloat(layer) * 130
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: 0, y: base))
                for step in 0...8 {
                    let x = CGFloat(step) * 100
                    path.addLine(to: CGPoint(x: x, y: base + CGFloat((step * (index + 3) + layer * 5) % 7) * 26 - 70))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.close()
                path.fill()
            }
        }
    }

    private static func page(_ index: Int) -> Data {
        // Varying heights, because real strips vary too.
        let size = CGSize(width: 800, height: 1100 + (index % 4) * 220)
        return UIGraphicsImageRenderer(size: size, format: format()).jpegData(withCompressionQuality: 0.85) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for panel in 0..<2 {
                let height = size.height / 2 - 60
                let rect = CGRect(x: 40, y: 40 + CGFloat(panel) * (height + 40), width: 720, height: height)
                UIColor(hue: CGFloat((index * 31 + panel * 60) % 360) / 360, saturation: 0.25, brightness: 0.9, alpha: 1).setFill()
                context.fill(rect)
                UIColor.black.setStroke()
                let border = UIBezierPath(rect: rect)
                border.lineWidth = 6
                border.stroke()
            }
            ("Page \(index + 1)" as NSString).draw(at: CGPoint(x: 70, y: 70), withAttributes: [.font: UIFont.systemFont(ofSize: 54, weight: .bold), .foregroundColor: UIColor.black])
        }
    }
}
#endif
