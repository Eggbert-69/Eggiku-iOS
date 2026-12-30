import EggikuSourceAPI
import SwiftUI

/// Everything you've read, newest first. Tap a series and the same covers become a strip beside its log;
/// tap it again and its cover grows into the series page.
struct HistoryScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Things that change with every scrolled line, so they aren't state and never redraw the screen.
    private final class Track {
        let scroll = ScrollTrack()
        var offset: CGFloat { scroll.offset }
        /// Where the series page's cover is now.
        var hero = CGRect.zero
        var waitsForHero = false
    }
    @State private var track = Track()
    @State private var position = ScrollPosition()
    @State private var selected: SeriesKey?
    @State private var isOpen = false
    /// The order from when the log was opened, so reading something doesn't shuffle the strip under your finger.
    @State private var order: [SeriesKey]?
    @State private var page: Series?
    @State private var pageIsOpen = false
    /// A cover is moving between the strip and the series page.
    @State private var isFlying = false
    @State private var heroFrame = CGRect.zero
    /// How far an edge swipe has gone, 0 to 1. It lets go by itself if the swipe is taken over by something else.
    @GestureState(resetTransaction: Transaction(animation: Motion.move)) private var pull: CGFloat = 0
    @State private var clears = false
    @State private var forgetting: HistoryItem?
    /// Goes up with each tap, so only the last one counts when several come quickly.
    @State private var taps = 0

    // MARK: Sizes

    private var folded: Bool { pose.kind == .folded }
    /// Rows keep one height in both layouts, so nothing in the list has to move for the covers to become the strip.
    static let pitch: CGFloat = 114
    private var rowCover: CGSize { folded ? CGSize(width: 60, height: 88) : CGSize(width: 70, height: 102) }
    private var stripCover: CGSize { folded ? CGSize(width: 72, height: 102) : CGSize(width: 76, height: 104) }
    private var headerHeight: CGFloat { max(0, 20 - pose.insets.top) + 44 + 8 }
    /// With the phone open, the fourth row starts below the crease.
    private var gap: CGFloat {
        pose.kind == .unfolded ? max(0, pose.lowerStart + 8 - pose.insets.top - headerHeight - 4 - 3 * Self.pitch) : 0
    }
    /// Sideways there's room for both halves, so the list stays as it is.
    private var isSplit: Bool { pose.kind == .landscape }
    private var listWidth: CGFloat { isSplit ? pose.crease.minX - pose.insets.leading : pose.size.width - pose.insets.leading - pose.insets.trailing }
    private var paneX: CGFloat { isSplit ? pose.crease.maxX - pose.insets.leading + 16 : pose.side + stripCover.width + (folded ? 14 : 26) }

    /// 0 for the list, 1 for the log. Every size and fade comes from this one number, so a move can turn round anywhere.
    private var open: CGFloat { isOpen ? 1 - (page == nil ? pull : 0) : 0 }
    private var pageOpen: CGFloat { pageIsOpen ? 1 - pull : 0 }
    private var move: Animation {
        #if DEBUG
        if Demo.screen == "historytour" { return Motion.move.speed(0.12) }
        #endif
        return Motion.adapted(Motion.move, reduce: reduceMotion)
    }

    private var swap: Animation {
        #if DEBUG
        if Demo.screen == "historytour" { return Motion.quick.speed(0.12) }
        #endif
        return Motion.adapted(Motion.quick, reduce: reduceMotion)
    }

    private var items: [HistoryItem] {
        guard let order else { return library.history }
        let byKey = Dictionary(library.history.map { ($0.id, $0) }) { first, _ in first }
        return order.compactMap { byKey[$0] }
    }

    private func rowTop(_ index: Int) -> CGFloat { headerHeight + 4 + CGFloat(index) * Self.pitch + (index >= 3 ? gap : 0) }

    var body: some View {
        let items = items
        let index = items.firstIndex { $0.id == selected }
        ZStack(alignment: .topLeading) {
            list(items)
            if let index, let item = items.indices.contains(index) ? items[index] : nil { log(item, index) }
            if let page {
                SeriesScreen(series: page, inline: InlinePage(back: closePage, coverIsFlying: isFlying && !reduceMotion, cover: heroMoved))
                    .background { Backdrop() }
                    // Starts once the words underneath have gone.
                    .modifier(Fade(progress: pageOpen, from: 0.2, to: 0.65))
                    .allowsHitTesting(pageIsOpen)
                    .accessibilityHidden(!pageIsOpen)
                if isFlying, !reduceMotion, let index { flyingCover(page, index) }
                // Both Back buttons are faded out while one page turns into the other, and a faded button can't be tapped.
                if isOpen, isFlying || !pageIsOpen {
                    Color.clear.frame(width: pose.side + 54, height: headerHeight).contentShape(.rect)
                        .onTapGesture { if pageIsOpen { closePage() } else { closeLog() } }
                        .accessibilityHidden(true)
                }
            }
        }
        .coordinateSpace(.named(InlinePage.space))
        .simultaneousGesture(edgeSwipe, including: isOpen ? .all : .subviews)
        .onChange(of: pull == 0) { _, isStill in if isStill, pageIsOpen { settlePage() } }
        .onChange(of: gap) { old, new in
            // The gap after the third row is all that folding changes, so this keeps the same row at the top.
            guard track.offset > 3 * Self.pitch else { return }
            track.scroll.move($position, to: track.offset + new - old)
        }
        .onChange(of: items.isEmpty) { _, empty in if empty { (isOpen, page, pageIsOpen) = (false, nil, false); actions.hideTabs(false) } }
        .alert("Clear your history?", isPresented: $clears) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { Task { await library.clearHistory() } }
        } message: { Text("This empties the list. Your library, progress and reading times are all kept.") }
        .alert("Remove from history?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting) { item in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await library.forget(item.id) } }
        } message: { item in Text("\(item.series.title) leaves this list. Your library, progress and reading times are all kept.") }
        #if DEBUG
        .task { await demo() }
        #endif
    }

    // MARK: The list, and the strip it turns into

    private func list(_ items: [HistoryItem]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(item).padding(.top, index == 3 ? gap : 0)
                }
                if !library.history.isEmpty {
                    Button("Clear history") { clears = true }
                        .font(.footnote.weight(.semibold)).foregroundStyle(palette.sub).buttonStyle(.plain)
                        .frame(minHeight: 44).padding(.top, 8).opacity(isOpen && !isSplit ? 0 : 1).disabled(isOpen && !isSplit)
                }
                if library.loaded, library.history.isEmpty {
                    ContentUnavailableView("Nothing read yet", systemImage: "clock.arrow.circlepath", description: Text("What you read shows up here, so you can pick it up again."))
                        .padding(.top, 80)
                }
            }
            .padding(.horizontal, pose.side).padding(.top, 4).padding(.bottom, 24)
            .frame(width: listWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .tracksScroll(track.scroll, $position)
        .topBar { header.modifier(Fade(progress: 1 - pageOpen, from: 0.8, to: 1)) }
    }

    private var header: some View {
        ZStack(alignment: .leading) {
            GlassCircle(title: "Back to the full list", symbol: "chevron.left", action: closeLog)
                .modifier(Fade(progress: open, from: 0.2, to: 0.9)).offset(x: reduceMotion ? 0 : -20 * (1 - open))
                .allowsHitTesting(isOpen).accessibilityHidden(!isOpen)
            HStack {
                Text("History").font(.system(size: folded ? 34 : 36, weight: .bold)).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
                    .offset(x: 56 * open)
                Spacer()
                GlassCircle(title: "Settings", symbol: "line.3.horizontal", action: actions.settings).zoomSource("settings", cornerRadius: 22)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, pose.side).padding(.bottom, 8).padding(.top, max(0, 20 - pose.insets.top))
    }

    private func row(_ item: HistoryItem) -> some View {
        let strip = isSplit ? 0 : open
        let isSelected = item.id == selected
        let size = CGSize(width: rowCover.width + (stripCover.width - rowCover.width) * strip, height: rowCover.height + (stripCover.height - rowCover.height) * strip)
        let zoomID = "history-\(item.series.key.fileName)"
        let next = library.continuing(item)
        return ZStack(alignment: .topLeading) {
            Button { tapped(item) } label: {
                HStack(alignment: .top, spacing: 0) {
                    CoverArt(url: item.series.coverURL)
                        .frame(width: size.width, height: size.height)
                        .clipShape(.rect(cornerRadius: 14))
                        .zoomSource(zoomID, cornerRadius: 14)
                        // The shadow of a plain shape is far cheaper to draw while scrolling than the shadow of a picture.
                        .background(.black.shadow(.drop(color: .black.opacity(0.3), radius: 6, y: 4)), in: .rect(cornerRadius: 14))
                        // While its page is open, this cover is over there.
                        .opacity(isSelected && page != nil && !reduceMotion ? 0 : isSelected ? 1 : 1 - 0.45 * open)
                        // The ring stays with the strip, and fades back in as the cover comes home to it.
                        .overlay {
                            RoundedRectangle(cornerRadius: 17).inset(by: -4).strokeBorder(palette.ink, lineWidth: 2)
                                .modifier(Fade(progress: isSelected ? min(open, 1 - pageOpen) : 0, from: 0, to: 1))
                        }
                        .animation(swap, value: isSelected)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.series.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(palette.ink)
                        Text(item.chapter.label).font(.system(size: 15)).foregroundStyle(palette.sub).padding(.top, 2)
                        Text(when(item)).font(.system(size: 15)).foregroundStyle(palette.sub)
                    }
                    .lineLimit(1)
                    .padding(.leading, 16).padding(.trailing, 56)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: size.height)
                    .offset(x: reduceMotion ? 0 : -14 * strip)
                    .modifier(Fade(progress: 1 - max(strip, pageOpen * 5), from: 0.55, to: 1))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.tapOnly)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.series.title), \(item.chapter.label), \(when(item))")
            .accessibilityAddTraits(isSelected && isOpen ? [.isButton, .isSelected] : .isButton)
            if let next {
                Button { actions.read(item.series, next, zoomID) } label: {
                    Image(systemName: "play.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
                        .frame(width: 44, height: 44).background(palette.fill, in: .circle).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing).frame(height: size.height)
                .modifier(Fade(progress: 1 - strip, from: 0.55, to: 1))
                .disabled(isOpen && !isSplit)
                .accessibilityHidden(isOpen && !isSplit)
                .accessibilityLabel("Read \(item.series.title), \(next.label)")
            }
        }
        .frame(height: Self.pitch, alignment: .top)
        .contextMenu {
            Button("Open series", systemImage: "books.vertical") { actions.open(item.series, zoomID) }
            if !library.contains(item.series.key) { Button("Add to library", systemImage: "plus") { Task { await library.add(item.series) } } }
            Button("Remove from history", systemImage: "trash", role: .destructive) { forgetting = item }
        }
        // Finished chapters need the chapter list, to know what comes next.
        .task(id: item.finished) { if item.finished { await library.record(for: item.series) } }
    }

    private func when(_ item: HistoryItem) -> String {
        let day = Self.day(item.readAt)
        return item.spent.map { "\(day), \($0.spent)" } ?? day
    }

    /// The year is only said when it isn't this one.
    static func day(_ date: Date) -> String {
        Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    // MARK: The log

    private func log(_ item: HistoryItem, _ index: Int) -> some View {
        let height = max(1, pose.size.height - pose.insets.top - headerHeight)
        let origin = min(1, max(0, (rowTop(index) - track.offset + 50 - headerHeight) / height))
        return LogPane(item: item, topHeight: pose.kind == .unfolded ? pose.lowerStart + 8 - pose.insets.top - headerHeight - 4 : nil) { openPage(item.series) } read: { chapter in
            actions.read(item.series, chapter, "history-\(item.series.key.fileName)")
        }
        // Another series fades in with a small rise. The one it replaces has already gone, so the two are never on screen together.
        .modifier(Rise(isNew: isOpen, animation: swap, still: reduceMotion))
        .id(item.id)
        .transition(.identity)
        .frame(width: max(0, pose.size.width - pose.insets.leading - pose.insets.trailing - paneX))
        .padding(.top, headerHeight)
        .modifier(PaneMove(open: open, page: pageOpen, origin: origin, still: reduceMotion))
        .offset(x: paneX)
        .allowsHitTesting(isOpen && page == nil)
        .accessibilityHidden(!isOpen || page != nil)
    }

    private func tapped(_ item: HistoryItem) {
        taps += 1
        let tap = taps
        if isOpen {
            if selected == item.id { return openPage(item.series) }
            Task {
                await library.prepare(item.series)
                guard tap == taps, isOpen else { return }
                // Not animated here: an animated swap keeps the old log on screen until the new one has finished arriving.
                withTransaction(Transaction(animation: nil)) { selected = item.id }
            }
            return
        }
        Task {
            // Filled in before it shows, so nothing pops in halfway.
            await library.prepare(item.series)
            guard tap == taps else { return }
            if order == nil { order = library.history.map(\.id) }
            selected = item.id
            // One pass to put the log in place at its starting point, then it moves.
            DispatchQueue.main.async { withAnimation(move) { isOpen = true } }
        }
    }

    private func closeLog() {
        // Taps still waiting for a series to load mustn't open the log again.
        taps += 1
        if track.waitsForHero {
            // The series page was asked for, but hasn't set off yet.
            track.waitsForHero = false
            (page, isFlying) = (nil, false)
            actions.hideTabs(false)
        }
        withAnimation(move, completionCriteria: .logicallyComplete) { isOpen = false } completion: { if !isOpen { order = nil } }
    }

    // MARK: The series page

    private func stripFrame(_ index: Int) -> CGRect {
        let size = isSplit ? rowCover : stripCover
        return CGRect(x: pose.side, y: rowTop(index) - track.offset, width: size.width, height: size.height)
    }

    private func flyingCover(_ series: Series, _ index: Int) -> some View {
        let from = stripFrame(index), to = heroFrame, p = pageOpen
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        return CoverArt(url: series.coverURL)
            .frame(width: max(1, mix(from.width, to.width)), height: max(1, mix(from.height, to.height)))
            .clipShape(.rect(cornerRadius: mix(14, 18)))
            .shadow(color: .black.opacity(0.45), radius: 14, y: 12)
            .offset(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY))
            .allowsHitTesting(false)
    }

    private func openPage(_ series: Series) {
        guard page == nil else {
            // Tapped while it was on its way back.
            isFlying = true
            animatePage(true)
            return
        }
        track.waitsForHero = true
        isFlying = true
        page = series
        actions.hideTabs(true)
    }

    /// The page says where its cover belongs as soon as it's laid out. Then the cover can set off.
    private func heroMoved(_ frame: CGRect) {
        track.hero = frame
        if track.waitsForHero {
            track.waitsForHero = false
            heroFrame = frame
            DispatchQueue.main.async { animatePage(true) }
        } else if isFlying, pageIsOpen, pull == 0 {
            // Folded or turned on the way there.
            heroFrame = frame
        }
    }

    private func animatePage(_ opens: Bool) {
        withAnimation(move, completionCriteria: .logicallyComplete) { pageIsOpen = opens } completion: {
            guard pageIsOpen == opens else { return }
            if opens { settlePage() } else {
                page = nil
                isFlying = false
            }
        }
    }

    /// Hands the cover over to the page, once it's still.
    private func settlePage() {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if pageIsOpen, pull == 0, !track.waitsForHero { isFlying = false }
        }
    }

    private func closePage() {
        heroFrame = track.hero
        isFlying = true
        actions.hideTabs(false)
        // The flying cover takes over exactly where the page's cover is, and then leaves.
        DispatchQueue.main.async { animatePage(false) }
    }

    // MARK: Swiping back, folding

    private var edgeSwipe: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .updating($pull) { value, pull, transaction in
                guard starts(value) else { return }
                transaction.animation = nil
                pull = min(1, max(0, value.translation.width / max(1, pose.size.width * 0.8)))
            }
            .onChanged { value in
                if starts(value), pageIsOpen, !isFlying { heroFrame = track.hero; isFlying = true }
            }
            .onEnded { value in
                guard starts(value), value.predictedEndTranslation.width > pose.size.width * 0.4 else { return }
                if pageIsOpen {
                    actions.hideTabs(false)
                    animatePage(false)
                } else { closeLog() }
            }
    }

    private func starts(_ value: DragGesture.Value) -> Bool {
        // Not from the bar at the top, where a slightly slipped tap on Back would count as a swipe.
        isOpen && value.startLocation.x < 28 && value.startLocation.y > headerHeight && value.translation.width > abs(value.translation.height)
    }

    #if DEBUG
    private func demo() async {
        guard let screen = Demo.screen, ["historylog", "historypage", "historyplain", "historylong", "historydone", "historytour"].contains(screen) else { return }
        try? await Task.sleep(for: .seconds(1.5))
        let wanted = ["historyplain": 3, "historylong": 6, "historydone": 8][screen] ?? 0
        guard let item = library.history.first(where: { $0.series.id == "s\(wanted)" }) else { return }
        tapped(item)
        if screen == "historytour" {
            // In slow motion, so a recording catches the middle of each move. The last one turns round halfway.
            let other = library.history.first { $0.id != item.id } ?? item
            let steps: [() -> Void] = [{ tapped(other) }, { tapped(item) }, { openPage(item.series) }, closePage, closeLog, { tapped(item) }, closeLog, { withAnimation(move) { isOpen = true } }]
            for (index, step) in steps.enumerated() {
                try? await Task.sleep(for: .seconds(index == 7 ? 1.2 : 5))
                step()
            }
            return
        }
        guard ["historypage", "historydone"].contains(screen) else { return }
        try? await Task.sleep(for: .seconds(1))
        openPage(item.series)
    }
    #endif
}

/// One series' reading: what's left, a button to carry on, and a line for each day.
private struct LogPane: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    var item: HistoryItem
    /// How tall the part above the days is, so they start below the crease.
    var topHeight: CGFloat?
    var open: () -> Void
    var read: (Chapter) -> Void
    @State private var above: CGFloat = 0

    var body: some View {
        let record = library.records[item.id] ?? SeriesRecord()
        let time = library.summary(item.id)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                top(record, time).frame(height: topHeight.map { $0 - 16 }, alignment: .top).padding(.bottom, topHeight == nil ? 18 : 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { above = $0 }
                ForEach(time.days) { day in
                    RowLine()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(HistoryScreen.day(day.day)).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
                            Text(day.chapters).font(.system(size: 14)).foregroundStyle(palette.sub)
                        }
                        Spacer(minLength: 0)
                        if day.seconds > 0 { Text(day.seconds.spent).font(.system(size: 14)).foregroundStyle(palette.sub) }
                    }
                    .lineLimit(1).frame(minHeight: 58)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.leading, 4).padding(.trailing, pose.side).padding(.top, 4).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .holdsPlace(above: above)
    }

    private func top(_ record: SeriesRecord, _ time: ReadingSummary) -> some View {
        let length = item.series.title.count, folded = pose.kind == .folded
        let size: CGFloat = folded ? (length > 24 ? 21 : length > 14 ? 24 : 30) : length > 24 ? 29 : length > 14 ? 34 : 44
        return VStack(alignment: .leading, spacing: 0) {
            if pose.kind == .unfolded {
                Button(action: open) {
                    CoverArt(url: item.series.coverURL, alignment: .top)
                        // Gives way to a longer title, so the buttons stay above the crease.
                        .frame(minHeight: 90, maxHeight: 190).clipShape(.rect(cornerRadius: 22)).contentShape(.rect)
                }
                .buttonStyle(.tapOnly).accessibilityLabel("Open the series page").padding(.bottom, 14)
            }
            Text(item.series.title).font(.system(size: size, weight: .bold)).tracking(-0.03 * size).foregroundStyle(palette.ink)
                .lineLimit(folded ? 3 : 2).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(progress(record, time)).font(.system(size: 15)).foregroundStyle(palette.sub).lineLimit(2).padding(.top, 6)
            HStack(spacing: 10) {
                if let next = library.continuing(item) {
                    Button { read(next) } label: { Text(next.number.map { "Read \($0)" } ?? "Read").lineLimit(1).minimumScaleFactor(0.8) }
                        .buttonStyle(SolidButtonStyle())
                        .accessibilityLabel("Read \(next.label)")
                }
                Button(action: open) {
                    Text("Series").font(.body.weight(.semibold)).foregroundStyle(palette.ink).padding(.horizontal, folded ? 20 : 26)
                        .frame(minHeight: 48).background(palette.fill, in: .capsule).contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progress(_ record: SeriesRecord, _ time: ReadingSummary) -> String {
        let list = record.readable
        let read = list.isEmpty ? record.marks.values.count(where: \.finished) : list.count { record.marks[$0.id]?.finished == true }
        var words = list.isEmpty ? "\(read) read" : "\(read) of \(list.count) read"
        if time.total >= 1 { words += ", \(time.total.spent)" }
        return words
    }
}

/// Brings in a log that has just replaced another. The first one has its own way in.
private struct Rise: ViewModifier {
    var animation: Animation
    var still: Bool
    @State private var progress: CGFloat

    init(isNew: Bool, animation: Animation, still: Bool) {
        self.animation = animation
        self.still = still
        _progress = State(initialValue: isNew ? 0 : 1)
    }

    func body(content: Content) -> some View {
        content.opacity(progress).offset(y: still ? 0 : 14 * (1 - progress))
            .onAppear { if progress < 1 { withAnimation(animation) { progress = 1 } } }
    }
}

/// Fades over part of a move, so words are gone before anything reaches them.
private struct Fade: ViewModifier, Animatable {
    var progress: CGFloat
    var from: CGFloat
    var to: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View { content.opacity(min(1, max(0, (progress - from) / (to - from)))) }
}

/// The log grows out of the row you tapped, and clears quickly when its series page opens.
private struct PaneMove: ViewModifier, Animatable {
    var open: CGFloat
    var page: CGFloat
    var origin: CGFloat
    var still: Bool
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(open, page) }
        set { (open, page) = (newValue.first, newValue.second) }
    }
    func body(content: Content) -> some View {
        content
            .scaleEffect(still ? 1 : 0.96 + 0.04 * open, anchor: UnitPoint(x: 0, y: origin))
            .offset(x: still ? 0 : 46 * (1 - open))
            .opacity(min(1, max(0, (open - 0.25) / 0.6)) * min(1, max(0, 1 - page * 5)))
    }
}
