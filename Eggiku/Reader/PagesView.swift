import EggikuSourceAPI
import SwiftUI
import UIKit

struct PagesView: UIViewControllerRepresentable {
    var model: ReaderModel
    var margin: CGFloat
    var mode: ReadingMode
    var endPage: Bool
    /// Pinching changed the side margins.
    var setMargin: (Double) -> Void

    func makeUIViewController(context: Context) -> PagesController { PagesController(model: model) }
    func updateUIViewController(_ controller: PagesController, context: Context) {
        controller.marginChanged = setMargin
        controller.apply(pages: model.pages, generation: model.generation, margin: margin, mode: mode, jump: model.jump, endPage: endPage)
    }
}

final class PagesController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
    private let model: ReaderModel
    let layout = PageLayout()
    private(set) lazy var collection = PageStrip(frame: .zero, collectionViewLayout: layout)
    /// The chapters joined into one strip. Each is followed by its end page.
    struct Part {
        var chapter: Chapter
        var pages: [PageImage]
        var start: Int
        /// Where its end page is.
        var end: Int { start + pages.count }
    }
    private(set) var parts: [Part] = []
    /// The chapter you're in.
    private(set) var current = 0
    private var endPage = true
    private var isExtending = false
    private var generation = -1
    private var mode: ReadingMode?
    private var jumpID = 0
    /// The page and line being read, counted along the whole strip. Only you move it: scrolling, or a jump. When sizes change,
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
    static let maxZoom: CGFloat = 4
    /// The spot on a page that stays under your fingers while pinching.
    private var pinch: (page: Int, x: CGFloat, y: CGFloat, zoom: CGFloat)?
    /// The margins and page width when the pinch began.
    private var pinchStart: (margin: CGFloat, width: CGFloat) = (0, 0)
    var marginChanged: ((Double) -> Void)?
    static let maxMargin: CGFloat = 200

    init(model: ReaderModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        model.nextChanged = { [weak self] in
            self?.extend()
            self?.refreshCards()
        }
        model.goToJoined = { [weak self] in self?.go(to: $0) == true }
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
        collection.register(EndCard.self, forCellWithReuseIdentifier: "end")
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
    }

    @objc private func tapped() { model.toggleControls() }

    /// While the strip moves, the screen runs at full speed and saving waits.
    private func moves(_ on: Bool) {
        model.isScrolling = on
        SmoothScrolling.shared.hold(self, on)
    }

    private var pixelWidth: Int {
        // The wider screen's size, so folding never needs a new download or decode.
        let points = max(view.bounds.width, 640)
        return Int(points * max(1, traitCollection.displayScale))
    }

    func apply(pages: [PageImage], generation: Int, margin: CGFloat, mode: ReadingMode, jump: ReaderModel.Jump, endPage: Bool = true) {
        loadViewIfNeeded()
        var changed = false
        if self.mode != mode {
            self.mode = mode
            layout.style = mode == .scroll ? .strip : .pages(rightToLeft: model.series.layout == .rightToLeft)
            collection.isPagingEnabled = mode == .pages
            collection.alwaysBounceVertical = mode == .scroll
            collection.alwaysBounceHorizontal = mode == .pages
            layout.zoom = 1
            collection.visibleCells.forEach { ($0 as? PageCell)?.zooms = mode == .pages }
            changed = true
        }
        // Mid-pinch, your fingers decide.
        if pinch == nil, layout.margin != margin {
            layout.margin = margin
            changed = true
        }
        if self.endPage != endPage {
            self.endPage = endPage
            hideCards()
            changed = true
        }
        if self.generation != generation {
            self.generation = generation
            parts = pages.isEmpty ? [] : [Part(chapter: model.chapter, pages: pages, start: 0)]
            current = 0
            isExtending = false
            prefetches.values.forEach { $0.cancel() }
            prefetches = [:]
            newRatios = [:]
            known = []
            pinch = nil
            layout.zoom = 1
            layout.reset(count: pages.count)
            hideCards()
            // The model knows where you are now, even if this view had to be made again.
            place = model.place
            collection.reloadData()
            changed = true
        } else if jumpID != jump.id {
            place = PagePlace(page: (parts.indices.contains(current) ? parts[current].start : 0) + jump.place.page, fraction: jump.place.fraction)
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
        extend()
        refreshCards()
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
            moves(true)
            beginPinch(at: point)
        case .changed:
            guard gesture.numberOfTouches > 1 else { return }
            changePinch(by: gesture.scale, at: point)
        default:
            collection.isScrollEnabled = true
            moves(false)
            endPinch(at: point)
        }
    }

    private var marginLimit: CGFloat { min(Self.maxMargin, collection.bounds.width * 0.3) }

    func beginPinch(at point: CGPoint) {
        pinch = spot(at: point)
        let margin = min(layout.margin, marginLimit)
        pinchStart = (margin, (collection.bounds.width - margin * 2) * layout.zoom)
    }

    /// Pinching in from normal size narrows the page. Pinching out uses the margins up first, then zooms in.
    func changePinch(by scale: CGFloat, at point: CGPoint) {
        guard let pinch else { return }
        // Zoomed in already, a pinch only zooms.
        guard pinch.zoom <= 1.01 else { return setZoom(pinch.zoom * scale, keeping: pinch, under: point) }
        let full = collection.bounds.width, width = pinchStart.width * scale
        if width <= full {
            setZoom(1, margin: min(marginLimit, (full - width) / 2), keeping: pinch, under: point)
        } else { setZoom(width / full, margin: 0, keeping: pinch, under: point) }
    }

    func endPinch(at point: CGPoint) {
        guard let began = pinch else { return }
        defer { pinch = nil }
        guard let spot = self.spot(at: point) else { return }
        guard began.zoom <= 1.01 else {
            // Almost all the way out counts as all the way out.
            if layout.zoom < 1.05 { setZoom(1, keeping: spot, under: point) }
            return
        }
        // Just past the edges means no margins. Any further was a look up close, so your margins come back afterwards.
        if layout.zoom > (pinchStart.margin > 0 ? 1.15 : 1.05) {
            let width = collection.bounds.width * layout.zoom
            return setZoom(width / (collection.bounds.width - pinchStart.margin * 2), margin: pinchStart.margin, keeping: spot, under: point)
        }
        let margin = layout.margin < 5 ? 0 : layout.margin.rounded()
        setZoom(1, margin: margin, keeping: spot, under: point)
        if margin != pinchStart.margin { marginChanged?(Double(margin)) }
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

    func setZoom(_ zoom: CGFloat, margin: CGFloat? = nil, keeping spot: (page: Int, x: CGFloat, y: CGFloat, zoom: CGFloat), under point: CGPoint) {
        guard mode == .scroll, layout.frames.indices.contains(spot.page) else { return }
        isPlacing = true
        layout.zoom = min(Self.maxZoom, max(1, zoom))
        if let margin { layout.margin = margin }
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
        report()
    }

    // MARK: Chapters

    private func part(of item: Int) -> Int { parts.lastIndex { $0.start <= item } ?? 0 }

    /// The same place, counted from the start of its own chapter. An end page counts as the end of the last page.
    private func local(_ place: PagePlace) -> PagePlace {
        guard !parts.isEmpty else { return place }
        let part = parts[self.part(of: place.page)]
        return place.page >= part.end ? PagePlace(page: part.pages.count - 1, fraction: 1) : PagePlace(page: place.page - part.start, fraction: place.fraction)
    }

    /// Tells the reader where you are, and which chapter you've scrolled into.
    private func report() {
        guard !parts.isEmpty else { return }
        let now = self.part(of: place.page)
        if now != current {
            // Going past the end finishes a chapter, even in one quick flick.
            if now > current { model.moved(to: PagePlace(page: parts[current].pages.count - 1, fraction: 1), atEnd: true) }
            current = now
            model.flow(to: parts[now].chapter, pages: parts[now].pages, place: local(place))
        }
        model.moved(to: local(place), atEnd: isAtEnd)
        extend()
    }

    /// Joins the next chapter on once you're getting close to it.
    private func extend() {
        guard !isExtending, let last = parts.last, current == parts.count - 1, place.page >= last.end - max(4, last.pages.count / 4), model.newer != nil else { return }
        guard model.takeNext() != nil else { return model.prepareNext() }
        isExtending = true
        // Not during this scroll or layout step, which can't have its items changed.
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.generation else { return }
            isExtending = false
            // From right to left, joining moves everything along, so it waits for the swipe to land.
            if mode == .pages, collection.isTracking || collection.isDecelerating { return }
            join()
        }
    }

    private func join() {
        guard current == parts.count - 1, view.bounds.width > 0, let next = model.takeNext(), next.chapter.id != parts.last?.chapter.id else { return }
        let first = layout.ratios.count
        isPlacing = true
        UIView.performWithoutAnimation {
            collection.performBatchUpdates { [self] in
                parts.append(Part(chapter: next.chapter, pages: next.pages, start: first))
                layout.append(count: next.pages.count)
                hideCards()
                collection.insertItems(at: (first..<layout.ratios.count).map { IndexPath(item: $0, section: 0) })
            }
            collection.layoutIfNeeded()
        }
        isPlacing = false
        model.didJoin(next.chapter)
        // With end pages off, the one you were waiting on has just gone, so you're in the new chapter.
        if layout.cards[place.page] == true {
            place = PagePlace(page: first)
            report()
        }
        if mode == .pages { settle() }
        refreshCards()
        prefetch(Array(first..<min(first + 3, layout.ratios.count)))
    }

    /// The Next and Previous buttons, for a chapter that's already here.
    private func go(to chapter: Chapter) -> Bool {
        guard let index = parts.firstIndex(where: { $0.chapter.id == chapter.id }), index != current else { return false }
        // Stops any scrolling still going, so it can't move the new chapter.
        collection.setContentOffset(collection.contentOffset, animated: false)
        current = index
        place = PagePlace(page: parts[index].start)
        model.flow(to: chapter, pages: parts[index].pages, place: PagePlace())
        settle()
        return true
    }

    /// With end pages off, chapters run straight on. The last one still says when there's nothing more.
    private func hideCards() {
        for (index, part) in parts.enumerated() { layout.hideCard(part.end, !endPage && index < parts.count - 1) }
    }

    func cardState(_ part: Int) -> EndCard.State {
        if part + 1 < parts.count { return .ready(parts[part + 1].chapter.label) }
        guard let newer = model.newer(than: parts[part].chapter) else { return .caughtUp }
        return model.nextFailed ? .failed(newer.label) : .loading(newer.label)
    }

    private func fill(_ card: EndCard, at index: Int) {
        let part = self.part(of: index)
        card.show(parts[part].chapter.label, cardState(part), sideways: mode == .pages) { [weak self] in
            self?.model.prepareNext(asked: true)
            self?.refreshCards()
        }
    }

    private func refreshCards() {
        for path in collection.indexPathsForVisibleItems {
            if let card = collection.cellForItem(at: path) as? EndCard { fill(card, at: path.item) }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Folding, unfolding and turning all arrive here.
        if collection.bounds.size != laidOutSize { settle() }
    }

    private func retry(_ index: Int) {
        let generation = generation, part = self.part(of: index)
        Task {
            let new = await model.renewed(parts[part].chapter, parts[part].pages)
            guard generation == self.generation else { return }
            parts[part].pages = new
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

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { layout.ratios.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let index = indexPath.item, part = parts[self.part(of: index)]
        if index == part.end {
            let card = collectionView.dequeueReusableCell(withReuseIdentifier: "end", for: indexPath) as! EndCard
            fill(card, at: index)
            return card
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: indexPath) as! PageCell
        let generation = generation
        cell.show(part.pages[index - part.start].request, number: index - part.start + 1, width: pixelWidth, report: { [model] in await model.report($0) }, ratio: { [weak self] ratio in
            self?.gotRatio(ratio, at: index, generation: generation)
        }, retry: { [weak self] in self?.retry(index) })
        cell.zooms = mode == .pages
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetch(indexPaths.map(\.item))
    }

    private func prefetch(_ items: [Int]) {
        for index in items where prefetches[index] == nil && layout.ratios.indices.contains(index) {
            let part = parts[self.part(of: index)]
            guard index != part.end else { continue }
            let request = part.pages[index - part.start].request
            let width = pixelWidth
            prefetches[index] = Task { [weak self, model] in
                _ = try? await ImageLoader.shared.picture(request, width: width, report: { await model.report($0) })
                self?.prefetches[index] = nil
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PageCell)?.resetZoom()
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? EndCard)?.arrive()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // In Pages, a page counts once the swipe has landed on it.
        guard mode == .scroll, !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        // After a size change iOS can adjust the position by itself. That isn't reading, so it's put back.
        guard isMovedByYou else { return collection.setNeedsLayout() }
        place = layout.place(at: scrollView.contentOffset, viewport: scrollView.bounds.size)
        report()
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

    /// Goes to the top of this chapter, not the first one in the strip.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard mode == .scroll, parts.indices.contains(current), layout.frames.indices.contains(parts[current].start) else { return false }
        let top = layout.frames[parts[current].start].minY
        guard abs(collection.contentOffset.y - top) > 1 else { return false }
        isGuided = true
        collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: top), animated: true)
        return false
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        moves(false)
        landed()
    }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isGuided = false
        moves(false)
        landed()
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        moves(false)
        landed()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        moves(false)
    }

    func landed() {
        guard mode == .pages, !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        let page = layout.place(at: collection.contentOffset, viewport: collection.bounds.size).page
        // Swiping back to the same page keeps your line on it, for when you return to Scroll.
        guard page != place.page || isAtEnd else { return }
        if page != place.page { place = PagePlace(page: page) }
        report()
    }

    /// The end counts only once the last page has really loaded.
    private var isAtEnd: Bool {
        guard parts.indices.contains(current) else { return false }
        let last = parts[current].end - 1
        guard known.contains(last), layout.frames.indices.contains(last) else { return false }
        if mode == .pages { return place.page >= last }
        return collection.contentOffset.y + collection.bounds.height >= layout.frames[last].maxY - 40
    }

    /// For when the last page loads after you've already reached it.
    private func checkEnd() {
        if model.hasMoved, isAtEnd { report() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        moves(true)
        model.hideControls()
    }
}

final class PageStrip: UICollectionView {
    var didLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

/// Shows a picture that fits inside it. A very tall one is several pieces stacked, so each reaches the screen quickly.
final class PictureView: UIView {
    private var picture: Picture?
    private(set) var pieces: [UIImageView] = []

    func show(_ picture: Picture?) {
        self.picture = picture
        pieces.forEach { $0.removeFromSuperview() }
        pieces = picture?.pieces.map { UIImageView(image: $0) } ?? []
        pieces.forEach(addSubview)
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = picture?.size, size.width > 0, size.height > 0, bounds.width > 0 else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale, top = (bounds.height - size.height * scale) / 2
        let pixel = max(1, traitCollection.displayScale)
        var past: CGFloat = 0, y = top
        for (index, piece) in pieces.enumerated() {
            past += piece.image?.size.height ?? 0
            // Pieces meet on whole pixels, so no line shows between them.
            let bottom = index == pieces.count - 1 ? top + size.height * scale : ((top + past * scale) * pixel).rounded() / pixel
            piece.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: bottom - y)
            y = bottom
        }
    }
}

final class PageCell: UICollectionViewCell, UIScrollViewDelegate {
    private let picture = PictureView()
    /// Lets a single page be zoomed when pages are turned one at a time.
    private let scroller = UIScrollView()
    private let label = UILabel()
    private let retry = UIButton(configuration: .glass())
    private var task: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.09, alpha: 1)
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
        picture.show(nil)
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
                let image = try await ImageLoader.shared.picture(request, width: width, report: report)
                guard !Task.isCancelled, let self else { return }
                ratio(image.size.height / max(1, image.size.width))
                self.label.isHidden = true
                self.picture.alpha = 0
                self.picture.show(image)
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
