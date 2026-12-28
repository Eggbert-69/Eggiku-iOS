import UIKit

/// The page between two chapters: what you finished, and what's coming.
final class EndCard: UICollectionViewCell {
    enum State: Equatable { case ready(String), loading(String), failed(String), caughtUp }

    private let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let finished = UILabel()
    private let line = UIView()
    private let caption = UILabel()
    private let upcoming = UILabel()
    private let arrow = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let again = UIButton(configuration: .glass())
    private lazy var stack = UIStackView(arrangedSubviews: [check, finished, line, caption, upcoming, arrow, spinner, again])
    private var retry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        contentView.backgroundColor = .black
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        check.tintColor = .white
        check.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 30, weight: .semibold)
        arrow.tintColor = UIColor(white: 1, alpha: 0.7)
        arrow.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17, weight: .bold)
        for (label, style, color) in [(finished, UIFont.TextStyle.subheadline, 0.7), (caption, .footnote, 0.7), (upcoming, .title2, 1)] as [(UILabel, UIFont.TextStyle, CGFloat)] {
            label.font = .preferredFont(forTextStyle: style)
            label.textColor = UIColor(white: 1, alpha: color)
            label.textAlignment = .center
            label.numberOfLines = 2
        }
        upcoming.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .title2).pointSize, weight: .bold)
        line.backgroundColor = UIColor(white: 1, alpha: 0.25)
        spinner.color = .white
        again.configuration?.title = "Try again"
        again.addAction(UIAction { [weak self] _ in self?.retry?() }, for: .touchUpInside)
        stack.setCustomSpacing(18, after: finished)
        stack.setCustomSpacing(18, after: line)
        stack.setCustomSpacing(14, after: upcoming)
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 44), line.heightAnchor.constraint(equalToConstant: 2)])
        isAccessibilityElement = false
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ chapter: String, _ state: State, sideways: Bool, retry: @escaping () -> Void) {
        self.retry = retry
        finished.text = "\(chapter) finished"
        arrow.image = UIImage(systemName: sideways ? "chevron.compact.right" : "chevron.compact.down")
        var name: String?
        switch state {
        case .ready(let title): (caption.text, name) = ("Up next", title)
        case .loading(let title): (caption.text, name) = ("Loading", title)
        case .failed(let title): (caption.text, name) = ("Couldn't load", title)
        case .caughtUp: (caption.text, name) = (nil, "You're all caught up")
        }
        upcoming.text = name
        caption.isHidden = caption.text == nil
        if case .ready = state { arrow.isHidden = false } else { arrow.isHidden = true }
        if case .loading = state { spinner.startAnimating() } else { spinner.stopAnimating() }
        if case .failed = state { again.isHidden = false } else { again.isHidden = true }
        setNeedsLayout()
    }

    /// Plays as the page comes into view.
    func arrive() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        check.addSymbolEffect(.bounce, options: .nonRepeating)
        arrow.addSymbolEffect(.bounce.down, options: .repeat(.periodic(delay: 1.2)))
        for (index, view) in stack.arrangedSubviews.enumerated() {
            view.alpha = 0
            view.transform = CGAffineTransform(translationX: 0, y: 22)
            UIView.animate(withDuration: 0.5, delay: Double(index) * 0.05, usingSpringWithDamping: 0.8, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
                view.alpha = 1
                view.transform = .identity
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = contentView.bounds, screen = superview?.bounds.size ?? area.size
        // Keeps the words off the crease: right of it sideways, above it with the phone open.
        let isWide = screen.width > screen.height, isTall = area.height > 700 && area.width > 560
        let width = max(0, (isWide ? area.width / 2 : area.width) - 40)
        let size = stack.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height))
        stack.bounds.size = CGSize(width: min(width, size.width), height: size.height)
        stack.center = CGPoint(x: area.width * (isWide ? 0.75 : 0.5), y: area.height * (isTall ? 0.27 : 0.5))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        check.removeAllSymbolEffects()
        arrow.removeAllSymbolEffects()
        retry = nil
    }
}
