import EggikuSourceAPI
import SwiftUI
import UIKit

struct PagesView: UIViewControllerRepresentable {
    var model: ReaderModel
    var margin: CGFloat
    var mode: ReadingMode

    func makeUIViewController(context: Context) -> PagesController { PagesController(model: model) }
    func updateUIViewController(_ controller: PagesController, context: Context) {
        controller.apply(pages: model.pages, generation: model.generation, margin: margin, mode: mode, jump: model.jump)
    }
}

final class PagesController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let model: ReaderModel
    let layout = PageLayout()
    private(set) lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var pages: [PageImage] = []
    private var generation = -1
    private var mode: ReadingMode?
    private var jumpID = 0
    /// The page and line being read. Only you move it: scrolling, or a jump. When sizes change,
    /// the scroll position is worked out from this, never the other way round.
    private(set) var place = PagePlace()
    /// Real page shapes waiting to be applied together, and the pages whose shape is known.
    private var newRatios: [Int: CGFloat] = [:]
    private var known: Set<Int> = []
    private var laidOutSize = CGSize.zero
    private var isPlacing = false
    /// Scrolling you asked for without a finger down, like tapping the status bar.
    var isGuided = false
    private var needsCorrection = false
    private var prefetches: [Int: Task<Void, Never>] = [:]

    init(model: ReaderModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.backgroundColor = .black
        collection.contentInsetAdjustmentBehavior = .never
        collection.showsVerticalScrollIndicator = false
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.prefetchDataSource = self
        collection.register(PageCell.self, forCellWithReuseIdentifier: "page")
        view.addSubview(collection)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        collection.addGestureRecognizer(tap)
    }

    @objc private func tapped() { model.toggleControls() }

    private var pixelWidth: Int {
        // The wider screen's size, so folding never needs a new download or decode.
        let points = max(view.bounds.width, 640)
        return Int(points * max(1, traitCollection.displayScale))
    }

    func apply(pages: [PageImage], generation: Int, margin: CGFloat, mode: ReadingMode, jump: ReaderModel.Jump) {
        loadViewIfNeeded()
        var changed = false
        if self.mode != mode {
            self.mode = mode
            layout.style = mode == .scroll ? .strip : .pages(rightToLeft: model.series.layout == .rightToLeft)
            collection.isPagingEnabled = mode == .pages
            changed = true
        }
        if layout.margin != margin {
            layout.margin = margin
            changed = true
        }
        if self.generation != generation {
            self.generation = generation
            self.pages = pages
            prefetches.values.forEach { $0.cancel() }
            prefetches = [:]
            newRatios = [:]
            known = []
            layout.reset(count: pages.count)
            // The model knows where you are now, even if this view had to be made again.
            place = model.place
            collection.reloadData()
            changed = true
        } else if jumpID != jump.id {
            place = jump.place
            changed = true
        }
        jumpID = jump.id
        if changed { settle() }
    }

    /// Lays out again and puts the same line of the same page back at the top.
    private func settle(checksLeft: Int = 3) {
        guard view.bounds.width > 0 else { return }
        isPlacing = true
        let kept = place
        layout.invalidateLayout()
        collection.layoutIfNeeded()
        let (frames, content) = layout.makeFrames(for: collection.bounds.size)
        collection.contentOffset = layout.offset(for: kept, in: frames, viewport: collection.bounds.size, content: content)
        collection.layoutIfNeeded()
        isPlacing = false
        place = kept
        laidOutSize = collection.bounds.size
        // iOS can still move things in its next layout pass, sometimes without saying so.
        if checksLeft > 0 { correct(checksLeft: checksLeft - 1) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Folding, unfolding and turning all arrive here.
        if collection.bounds.size != laidOutSize { settle() }
    }

    private func retry(_ index: Int) {
        let generation = generation
        Task {
            await model.renewPages()
            guard generation == self.generation else { return }
            pages = model.pages
            collection.reconfigureItems(at: [IndexPath(item: index, section: 0)])
        }
    }

    func gotRatio(_ ratio: CGFloat, at index: Int, generation: Int) {
        guard generation == self.generation, layout.ratios.indices.contains(index) else { return }
        known.insert(index)
        let isFirst = newRatios.isEmpty
        newRatios[index] = ratio
        // Several pages often arrive at once. They're applied in one step, from one starting point.
        if isFirst { DispatchQueue.main.async { [weak self] in self?.applyRatios() } }
    }

    private func applyRatios() {
        let changes = newRatios.filter { layout.ratios.indices.contains($0.key) && abs(layout.ratios[$0.key] - $0.value) > 0.001 }
        newRatios = [:]
        guard !changes.isEmpty else { return checkEnd() }
        let isMoving = collection.isTracking || collection.isDecelerating
        let size = collection.bounds.size
        let old = layout.makeFrames(for: size).0
        changes.forEach { layout.setRatio($0.value, at: $0.key) }
        guard mode == .scroll else { return }
        guard isMoving, old.indices.contains(place.page) else {
            settle()
            return checkEnd()
        }
        // Shifting by the difference, through the layout, keeps a moving scroll moving.
        let new = layout.makeFrames(for: size).0
        func line(_ frames: [CGRect]) -> CGFloat { frames[place.page].minY + frames[place.page].height * place.fraction }
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: collection.contentOffset.y > 0 ? line(new) - line(old) : 0)
        isPlacing = true
        layout.invalidateLayout(with: context)
        collection.layoutIfNeeded()
        isPlacing = false
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { pages.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: indexPath) as! PageCell
        let index = indexPath.item
        let generation = generation
        cell.show(pages[index].request, number: index + 1, width: pixelWidth, report: { [model] in await model.report($0) }, ratio: { [weak self] ratio in
            self?.gotRatio(ratio, at: index, generation: generation)
        }, retry: { [weak self] in self?.retry(index) })
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for index in indexPaths.map(\.item) where prefetches[index] == nil && pages.indices.contains(index) {
            let request = pages[index].request
            let width = pixelWidth
            prefetches[index] = Task { [weak self, model] in
                _ = try? await ImageLoader.shared.image(request, width: width, report: { await model.report($0) })
                self?.prefetches[index] = nil
            }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // In Pages, a page counts once the swipe has landed on it.
        guard mode == .scroll, !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        // After a size change iOS can adjust the position by itself. That isn't reading, so it's put back.
        guard isMovedByYou else { return correct() }
        place = layout.place(at: scrollView.contentOffset, viewport: scrollView.bounds.size)
        model.moved(to: place, atEnd: isAtEnd)
    }

    private var isMovedByYou: Bool {
        collection.isTracking || collection.isDragging || collection.isDecelerating || isGuided || UIAccessibility.isVoiceOverRunning
    }

    private func correct(checksLeft: Int = 3) {
        guard !needsCorrection else { return }
        needsCorrection = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            needsCorrection = false
            guard mode == .scroll, !isMovedByYou, layout.frames.indices.contains(place.page) else { return }
            collection.layoutIfNeeded()
            let wanted = layout.offset(for: place, in: layout.frames, viewport: collection.bounds.size, content: layout.collectionViewContentSize)
            if abs(wanted.y - collection.contentOffset.y) > 0.5 { settle(checksLeft: checksLeft) }
        }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        isGuided = true
        return true
    }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { isGuided = false }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { landed() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { landed() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { landed() } }

    func landed() {
        guard mode == .pages, !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        let page = layout.place(at: collection.contentOffset, viewport: collection.bounds.size).page
        // Swiping back to the same page keeps your line on it, for when you return to Scroll.
        guard page != place.page || isAtEnd else { return }
        if page != place.page { place = PagePlace(page: page) }
        model.moved(to: place, atEnd: isAtEnd)
    }

    /// The end counts only once the last page has really loaded.
    private var isAtEnd: Bool {
        guard !pages.isEmpty, known.contains(pages.count - 1) else { return false }
        if mode == .pages { return place.page == pages.count - 1 }
        return collection.contentOffset.y + collection.bounds.height >= collection.contentSize.height - 40
    }

    /// For when the last page loads after you've already reached it.
    private func checkEnd() {
        if model.hasMoved, isAtEnd { model.moved(to: place, atEnd: true) }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { model.hideControls() }
}

final class PageCell: UICollectionViewCell {
    private let picture = UIImageView()
    private let label = UILabel()
    private let retry = UIButton(configuration: .glass())
    private var task: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.09, alpha: 1)
        picture.contentMode = .scaleAspectFit
        picture.frame = contentView.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .title3)
        label.textAlignment = .center
        label.frame = contentView.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        retry.configuration?.title = "Try again"
        retry.translatesAutoresizingMaskIntoConstraints = false
        retry.isHidden = true
        contentView.addSubview(label)
        contentView.addSubview(picture)
        contentView.addSubview(retry)
        NSLayoutConstraint.activate([
            retry.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            retry.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .image
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        picture.image = nil
        picture.layer.removeAllAnimations()
        retry.isHidden = true
    }

    func show(_ request: URLRequest, number: Int, width: Int, report: @escaping @Sendable (ImageReport) async -> Void,
              ratio: @escaping (CGFloat) -> Void, retry again: @escaping () -> Void) {
        label.text = "\(number)"
        label.isHidden = false
        retry.isHidden = true
        accessibilityLabel = "Page \(number)"
        task?.cancel()
        task = Task { [weak self] in
            do {
                let image = try await ImageLoader.shared.image(request, width: width, report: report)
                guard !Task.isCancelled, let self else { return }
                ratio(image.size.height / max(1, image.size.width))
                self.label.isHidden = true
                self.picture.alpha = 0
                self.picture.image = image
                UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction]) { self.picture.alpha = 1 }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.label.isHidden = true
                self.retry.isHidden = false
                self.retry.removeTarget(nil, action: nil, for: .allEvents)
                self.retry.addAction(UIAction(identifier: .init("retry")) { [weak self] _ in
                    self?.retry.isHidden = true
                    again()
                }, for: .touchUpInside)
            }
        }
    }
}
