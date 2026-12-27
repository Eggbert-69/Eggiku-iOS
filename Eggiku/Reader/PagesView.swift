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
    private let layout = PageLayout()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var pages: [PageImage] = []
    private var generation = -1
    private var mode: ReadingMode?
    private var jumpID = 0
    private var place = PagePlace()
    private var laidOutSize = CGSize.zero
    private var isPlacing = false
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
        let modeChanged = self.mode != mode
        if modeChanged {
            self.mode = mode
            layout.style = mode == .scroll ? .strip : .pages(rightToLeft: model.series.layout == .rightToLeft)
            collection.isPagingEnabled = mode == .pages
        }
        if self.generation != generation {
            self.generation = generation
            self.pages = pages
            prefetches.values.forEach { $0.cancel() }
            prefetches = [:]
            layout.reset(count: pages.count)
            layout.margin = margin
            place = jump.place
            jumpID = jump.id
            collection.reloadData()
            settle()
        } else if modeChanged || layout.margin != margin {
            layout.margin = margin
            settle()
        } else if jumpID != jump.id {
            jumpID = jump.id
            place = jump.place
            settle()
        }
    }

    /// Lays out again and puts the same line of the same page back at the top.
    private func settle() {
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

    private func gotRatio(_ ratio: CGFloat, at index: Int, generation: Int) {
        guard generation == self.generation, layout.ratios.indices.contains(index), abs(layout.ratios[index] - ratio) > 0.001 else { return }
        guard mode == .scroll else { layout.setRatio(ratio, at: index); return }
        let size = collection.bounds.size
        let current = layout.place(at: collection.contentOffset, viewport: size)
        let before = collection.contentOffset
        layout.setRatio(ratio, at: index)
        let (frames, content) = layout.makeFrames(for: size)
        let after = layout.offset(for: current, in: frames, viewport: size, content: content)
        // Going through the layout keeps a moving scroll moving.
        let context = UICollectionViewLayoutInvalidationContext()
        context.contentOffsetAdjustment = CGPoint(x: 0, y: before.y > 0 ? after.y - before.y : 0)
        layout.invalidateLayout(with: context)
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
        guard !isPlacing, collection.bounds.size == laidOutSize, !layout.frames.isEmpty else { return }
        place = layout.place(at: scrollView.contentOffset, viewport: scrollView.bounds.size)
        let atEnd = mode == .pages
            ? place.page == pages.count - 1
            : scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 40
        model.moved(to: place, atEnd: atEnd)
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
