import UIKit

/// A place in a chapter that survives any change of size: a page, and how far down it.
nonisolated struct PagePlace: Equatable, Sendable {
    var page = 0
    var fraction = 0.0
}

/// Lays pages out as one tall strip, or one per screen.
final class PageLayout: UICollectionViewLayout {
    enum Style { case strip, pages(rightToLeft: Bool) }
    var style = Style.strip
    var margin: CGFloat = 0
    /// How much larger than the screen the strip is drawn. Pages zoom by themselves instead.
    var zoom: CGFloat = 1
    /// Height divided by width for each page. A guess until the image arrives.
    private(set) var ratios: [CGFloat] = []
    /// Items that are end pages rather than comic pages, and whether each is hidden.
    private(set) var cards: [Int: Bool] = [:]
    private(set) var frames: [CGRect] = []
    private var attributes: [UICollectionViewLayoutAttributes] = []
    private var content = CGSize.zero

    /// One chapter, with its end page.
    func reset(count: Int) {
        (ratios, cards) = ([], [:])
        if count > 0 { append(count: count) }
    }
    func append(count: Int) {
        ratios += Array(repeating: 1.42, count: count + 1)
        cards[ratios.count - 1] = false
    }
    func hideCard(_ index: Int, _ hidden: Bool) { if cards[index] != nil { cards[index] = hidden } }

    private func cardHeight(_ index: Int, _ size: CGSize) -> CGFloat? {
        cards[index].map { $0 ? 0 : max(280, min(420, size.height * 0.5)) * zoom }
    }
    /// Which screen each item is on when turning pages. A hidden end page shares the next one's.
    private var columns: [Int] {
        var column = 0
        return ratios.indices.map { index in
            defer { if cards[index] != true { column += 1 } }
            return column
        }
    }
    private var columnCount: Int { ratios.count - cards.values.count { $0 } }
    func setRatio(_ ratio: CGFloat, at index: Int) { if ratios.indices.contains(index) { ratios[index] = ratio } }

    func makeFrames(for size: CGSize) -> ([CGRect], CGSize) {
        switch style {
        case .strip:
            let width = max(1, size.width - min(margin, size.width * 0.3) * 2) * zoom
            // Margins are used up first, then the strip grows past the sides.
            let inset = max(0, (size.width - width) / 2)
            var y: CGFloat = 0
            let frames = ratios.enumerated().map { index, ratio in
                let frame = CGRect(x: inset, y: y, width: width, height: (cardHeight(index, size) ?? width * ratio).rounded())
                y = frame.maxY
                return frame
            }
            return (frames, CGSize(width: max(size.width, width), height: max(y, size.height)))
        case .pages(let rightToLeft):
            let count = columnCount
            let frames = columns.enumerated().map { index, column in
                let x = CGFloat(rightToLeft ? count - 1 - column : column) * size.width
                if cards[index] == true { return CGRect(x: x, y: 0, width: 0, height: 0) }
                return CGRect(x: x, y: 0, width: size.width, height: size.height).insetBy(dx: min(margin, size.width * 0.3), dy: 0)
            }
            return (frames, CGSize(width: size.width * CGFloat(count), height: size.height))
        }
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        (frames, content) = makeFrames(for: collectionView.bounds.size)
        attributes = frames.enumerated().map { index, frame in
            let item = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            item.frame = frame
            return item
        }
    }

    override var collectionViewContentSize: CGSize { content }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? { attributes.filter { $0.frame.intersects(rect) } }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item) ? attributes[indexPath.item] : nil
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { newBounds.size != collectionView?.bounds.size }

    func place(at offset: CGPoint, viewport: CGSize) -> PagePlace {
        guard !frames.isEmpty else { return PagePlace() }
        switch style {
        case .strip:
            let index = frames.firstIndex { $0.maxY > offset.y } ?? frames.count - 1
            let frame = frames[index]
            return PagePlace(page: index, fraction: frame.height > 0 ? min(1, max(0, (offset.y - frame.minY) / frame.height)) : 0)
        case .pages(let rightToLeft):
            let column = Int((offset.x / max(1, viewport.width)).rounded())
            let wanted = min(columnCount - 1, max(0, rightToLeft ? columnCount - 1 - column : column))
            // The last item on that screen, so a hidden end page is passed over.
            return PagePlace(page: columns.lastIndex(of: wanted) ?? 0)
        }
    }

    func offset(for place: PagePlace, in frames: [CGRect], viewport: CGSize, content: CGSize) -> CGPoint {
        guard frames.indices.contains(place.page) else { return .zero }
        let frame = frames[place.page]
        switch style {
        case .strip: return CGPoint(x: 0, y: min(max(0, content.height - viewport.height), frame.minY + frame.height * place.fraction))
        case .pages(let rightToLeft): return CGPoint(x: CGFloat(rightToLeft ? columnCount - 1 - columns[place.page] : columns[place.page]) * viewport.width, y: 0)
        }
    }
}
