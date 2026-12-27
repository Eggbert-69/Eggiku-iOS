import EggikuSourceAPI
import SwiftUI
import UIKit

struct PagesView: UIViewControllerRepresentable {
    var model: ReaderModel
    var margin: CGFloat
    var mode: ReadingMode
    @Environment(\.palette) private var palette

    func makeUIViewController(context: Context) -> PagesController { PagesController(model: model) }
    func updateUIViewController(_ controller: PagesController, context: Context) {
        controller.colorNext(panel: UIColor(palette.panel), ink: UIColor(palette.ink))
        controller.apply(pages: model.pages, generation: model.generation, margin: margin, mode: mode, jump: model.jump)
    }
}

final class PagesController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
    private let model: ReaderModel
    let layout = PageLayout()
    private(set) lazy var collection = PageStrip(frame: .zero, collectionViewLayout: layout)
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
    private var prefetches: [Int: Task<Void, Never>] = [:]
    /// Shown at the end of a chapter. Tap it, or keep pulling, to go on.
    let nextButton = UIButton(configuration: .filled())
    private let bump = UIImpactFeedbackGenerator(style: .medium)
    private var isPulled = false
    static let maxZoom: CGFloat = 4
    /// The spot on a page that stays under your fingers while pinching.
    private var pinch: (page: Int, x: CGFloat, y: CGFloat, zoom: CGFloat)?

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
        collection.didLayout = { [weak self] in self?.holdPlace() }
        collection.contentInsetAdjustmentBehavior = .never
        collection.showsVerticalScrollIndicator = false
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.prefetchDataSource = self
        collection.register(PageCell.self, forCellWithReuseIdentifier: "page")
        view.addSubview(collection)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        collection.addGestureRecognizer(tap)
        collection.addGestureRecognizer(double)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.delegate = self
        collection.addGestureRecognizer(pinch)
        // Zoomed in, a straight swipe stays straight.
        collection.isDirectionalLockEnabled = true
        nextButton.configuration?.cornerStyle = .capsule
        nextButton.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
        nextButton.isHidden = true
        nextButton.addAction(UIAction { [weak self] _ in self?.openNext() }, for: .touchUpInside)
        view.addSubview(nextButton)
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
            // Lets you pull past the end even when a chapter fits on one screen.
            collection.alwaysBounceVertical = mode == .scroll
            collection.alwaysBounceHorizontal = mode == .pages
            layout.zoom = 1
            collection.visibleCells.forEach { ($0 as? PageCell)?.zooms = mode == .pages }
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
            pinch = nil
            layout.zoom = 1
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
    private func settle() {
        guard view.bounds.width > 0 else { return }
        isPlacing = true
        let kept = place
        layout.invalidateLayout()
        collection.layoutIfNeeded()
        let (frames, content) = layout.makeFrames(for: collection.bounds.size)
        collection.contentOffset = sideways(layout.offset(for: kept, in: frames, viewport: collection.bounds.size, content: content), content)
        collection.layoutIfNeeded()
        isPlacing = false
        place = kept
        laidOutSize = collection.bounds.size
        showNext()
    }

    /// Zoomed in, keeps how far across you are.
    private func sideways(_ offset: CGPoint, _ content: CGSize) -> CGPoint {
        guard mode == .scroll else { return offset }
        return CGPoint(x: min(max(0, collection.contentOffset.x), max(0, content.width - collection.bounds.width)), y: offset.y)
    }

    // MARK: Zoom

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { other === collection.panGestureRecognizer }
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { mode == .scroll && !layout.frames.isEmpty }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        let point = gesture.location(in: view)
        switch gesture.state {
        case .began:
            model.hideControls()
            collection.isScrollEnabled = false
            pinch = self.spot(at: point)
        case .changed:
            guard let pinch, gesture.numberOfTouches > 1 else { return }
            setZoom(pinch.zoom * gesture.scale, keeping: pinch, under: point)
        default:
            collection.isScrollEnabled = true
            pinch = nil
            // Almost all the way out counts as all the way out.
            if layout.zoom < 1.05, let spot = self.spot(at: point) { setZoom(1, keeping: spot, under: point) }
        }
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if mode == .pages {
            guard let path = collection.indexPathForItem(at: gesture.location(in: collection)), let cell = collection.cellForItem(at: path) as? PageCell else { return }
            model.hideControls()
            return cell.toggleZoom(at: gesture.location(in: cell))
        }
        let point = gesture.location(in: view)
        guard let spot = self.spot(at: point) else { return }
        model.hideControls()
        let change = { self.setZoom(self.layout.zoom > 1.01 ? 1 : 2, keeping: spot, under: point) }
        if UIAccessibility.isReduceMotionEnabled { change() } else {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: change)
        }
    }

    /// Which page is at a point on screen, and where on that page.
    func spot(at point: CGPoint) -> (page: Int, x: CGFloat, y: CGFloat, zoom: CGFloat)? {
        let spot = CGPoint(x: collection.contentOffset.x + point.x, y: collection.contentOffset.y + point.y)
        guard !layout.frames.isEmpty else { return nil }
        let page = layout.frames.firstIndex { $0.maxY > spot.y } ?? layout.frames.count - 1
        let frame = layout.frames[page]
        return (page, (spot.x - frame.minX) / max(1, frame.width), (spot.y - frame.minY) / max(1, frame.height), layout.zoom)
    }

    func setZoom(_ zoom: CGFloat, keeping spot: (page: Int, x: CGFloat, y: CGFloat, zoom: CGFloat), under point: CGPoint) {
        guard mode == .scroll, layout.frames.indices.contains(spot.page) else { return }
        isPlacing = true
        layout.zoom = min(Self.maxZoom, max(1, zoom))
        layout.invalidateLayout()
        let size = collection.bounds.size
        let (frames, content) = layout.makeFrames(for: size)
        collection.layoutIfNeeded()
        let frame = frames[spot.page]
        collection.contentOffset = CGPoint(
            x: min(max(0, frame.minX + spot.x * frame.width - point.x), max(0, content.width - size.width)),
            y: min(max(0, frame.minY + spot.y * frame.height - point.y), max(0, content.height - size.height)))
        collection.layoutIfNeeded()
        isPlacing = false
        place = layout.place(at: collection.contentOffset, viewport: size)
        model.moved(to: place, atEnd: isAtEnd)
        showNext()
    }

    // MARK: Next chapter

    /// Matches the reader's other controls, and stays readable over a white page.
    func colorNext(panel: UIColor, ink: UIColor) {
        nextButton.configuration?.background.backgroundColor = panel.withAlphaComponent(0.94)
        nextButton.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { old in
            var new = old
            new.font = UIFont.preferredFont(forTextStyle: .headline)
            new.foregroundColor = ink
            return new
        }
    }

    /// How far past the end you've pulled.
    private var pull: CGFloat {
        guard mode == .pages else { return collection.contentOffset.y + collection.bounds.height - collection.contentSize.height }
        if case .pages(rightToLeft: true) = layout.style { return -collection.contentOffset.x }
        return collection.contentOffset.x + collection.bounds.width - collection.contentSize.width
    }
    private var pullNeeded: CGFloat { mode == .pages ? 60 : 90 }

    private func showNext() {
        let shows = isAtEnd
        if shows {
            nextButton.configuration?.title = model.newer.map { isPulled ? "Release for \($0.label)" : "Next: \($0.label)" } ?? "You're all caught up"
            nextButton.isEnabled = model.newer != nil
            let size = nextButton.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            let area = view.bounds
            // Sideways it sits right of the crease, and always above the reader's own controls.
            let middle = area.width > area.height ? area.width * 0.75 : area.midX
            nextButton.bounds.size = CGSize(width: min(size.width, area.width - 40), height: max(48, size.height))
            nextButton.center = CGPoint(x: middle, y: area.maxY - max(20, view.safeAreaInsets.bottom) - 48 - 14 - 24)
        }
        nextButton.isHidden = !shows
    }

    private func followPull() {
        let pulled = collection.isTracking && isAtEnd && model.newer != nil && pull >= pullNeeded
        if pulled != isPulled {
            isPulled = pulled
            if pulled { bump.impactOccurred() }
            showNext()
        } else if nextButton.isHidden == isAtEnd { showNext() }
    }

    func openNext() {
        guard isAtEnd, let next = model.newer else { return }
        isPulled = false
        // Stops the bounce, so it can't move the new chapter.
        collection.setContentOffset(collection.contentOffset, animated: false)
        model.moved(to: place, atEnd: true)
        nextButton.isHidden = true
        model.open(next)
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
        guard mode == .scroll else { return checkEnd() }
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
        cell.zooms = mode == .pages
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

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PageCell)?.resetZoom()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        defer { if !isPlacing { followPull() } }
        // In Pages, a page counts once the swipe has landed on it.
        guard mode == .scroll, !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        // After a size change iOS can adjust the position by itself. That isn't reading, so it's put back.
        guard isMovedByYou else { return collection.setNeedsLayout() }
        place = layout.place(at: scrollView.contentOffset, viewport: scrollView.bounds.size)
        model.moved(to: place, atEnd: isAtEnd)
    }

    private var isMovedByYou: Bool {
        collection.isTracking || collection.isDragging || collection.isDecelerating || isGuided || UIAccessibility.isVoiceOverRunning
    }

    /// Runs inside every layout pass, so a shift made by iOS is undone before it can be seen.
    private func holdPlace() {
        guard mode == .scroll, !isPlacing, !isMovedByYou, collection.bounds.size == laidOutSize, layout.frames.indices.contains(place.page) else { return }
        let wanted = layout.offset(for: place, in: layout.frames, viewport: collection.bounds.size, content: layout.collectionViewContentSize)
        guard abs(wanted.y - collection.contentOffset.y) > 0.5 else { return }
        isPlacing = true
        collection.contentOffset = sideways(wanted, layout.collectionViewContentSize)
        isPlacing = false
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        isGuided = true
        return true
    }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { isGuided = false }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { landed() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { landed() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if isPulled { return openNext() }
        if !decelerate { landed() }
    }

    func landed() {
        guard mode == .pages, !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        let page = layout.place(at: collection.contentOffset, viewport: collection.bounds.size).page
        // Swiping back to the same page keeps your line on it, for when you return to Scroll.
        guard page != place.page || isAtEnd else { return }
        if page != place.page { place = PagePlace(page: page) }
        model.moved(to: place, atEnd: isAtEnd)
        showNext()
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
        showNext()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { model.hideControls() }
}

final class PageStrip: UICollectionView {
    var didLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

final class PageCell: UICollectionViewCell, UIScrollViewDelegate {
    private let picture = UIImageView()
    /// Lets a single page be zoomed when pages are turned one at a time.
    private let scroller = UIScrollView()
    private let label = UILabel()
    private let retry = UIButton(configuration: .glass())
    private var task: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.09, alpha: 1)
        picture.contentMode = .scaleAspectFit
        scroller.delegate = self
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.showsVerticalScrollIndicator = false
        scroller.showsHorizontalScrollIndicator = false
        scroller.isUserInteractionEnabled = false
        scroller.addSubview(picture)
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .title3)
        label.textAlignment = .center
        label.frame = contentView.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        retry.configuration?.title = "Try again"
        retry.translatesAutoresizingMaskIntoConstraints = false
        retry.isHidden = true
        contentView.addSubview(label)
        contentView.addSubview(scroller)
        contentView.addSubview(retry)
        NSLayoutConstraint.activate([
            retry.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            retry.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .image
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var zooms = false {
        didSet {
            guard zooms != oldValue else { return }
            resetZoom()
            scroller.maximumZoomScale = zooms ? PagesController.maxZoom : 1
            scroller.isUserInteractionEnabled = zooms
        }
    }

    func resetZoom() { if scroller.zoomScale != 1 { scroller.setZoomScale(1, animated: false) } }

    func toggleZoom(at point: CGPoint) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        guard scroller.zoomScale < 1.01 else { return scroller.setZoomScale(1, animated: animated) }
        let size = CGSize(width: bounds.width / 2, height: bounds.height / 2)
        scroller.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: animated)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard scroller.frame != contentView.bounds else { return }
        resetZoom()
        scroller.frame = contentView.bounds
        picture.frame = scroller.bounds
        scroller.contentSize = scroller.bounds.size
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetZoom()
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
