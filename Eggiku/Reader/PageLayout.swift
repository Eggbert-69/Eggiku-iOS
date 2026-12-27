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
    private(set) var frames: [CGRect] = []
    private var attributes: [UICollectionViewLayoutAttributes] = []
    private var content = CGSize.zero

    func reset(count: Int) { ratios = Array(repeating: 1.42, count: count) }
    func setRatio(_ ratio: CGFloat, at index: Int) { if ratios.indices.contains(index) { ratios[index] = ratio } }

    func makeFrames(for size: CGSize) -> ([CGRect], CGSize) {
        switch style {
        case .strip:
            let width = max(1, size.width - min(margin, size.width * 0.3) * 2) * zoom
            // Margins are used up first, then the strip grows past the sides.
            let inset = max(0, (size.width - width) / 2)
            var y: CGFloat = 0
            let frames = ratios.map { ratio in
                let frame = CGRect(x: inset, y: y, width: width, height: (width * ratio).rounded())
                y = frame.maxY
                return frame
            }
            return (frames, CGSize(width: max(size.width, width), height: max(y, size.height)))
        case .pages(let rightToLeft):
            let count = ratios.count
            let frames = ratios.indices.map { CGRect(x: CGFloat(rightToLeft ? count - 1 - $0 : $0) * size.width, y: 0, width: size.width, height: size.height).insetBy(dx: min(margin, size.width * 0.3), dy: 0) }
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
            let index = rightToLeft ? frames.count - 1 - column : column
            return PagePlace(page: min(frames.count - 1, max(0, index)))
        }
    }

    func offset(for place: PagePlace, in frames: [CGRect], viewport: CGSize, content: CGSize) -> CGPoint {
        guard frames.indices.contains(place.page) else { return .zero }
        let frame = frames[place.page]
        switch style {
        case .strip: return CGPoint(x: 0, y: min(max(0, content.height - viewport.height), frame.minY + frame.height * place.fraction))
        case .pages(let rightToLeft): return CGPoint(x: CGFloat(rightToLeft ? frames.count - 1 - place.page : place.page) * viewport.width, y: 0)
        }
    }
}
