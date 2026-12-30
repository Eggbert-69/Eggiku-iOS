import EggikuSourceAPI
import SwiftUI

struct ReaderScreen: View {
    var series: Series
    var chapter: Chapter
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppSettings.self) private var settings
    @State private var model: ReaderModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model { ReaderContent(model: model) }
        }
        .onAppear {
            guard model == nil else { return }
            let model = ReaderModel(series: series, chapter: chapter, library: library, downloads: downloads, savesNext: settings.savesNext, deletesRead: settings.deletesRead)
            model.idle = settings.idleSeconds
            self.model = model
            model.load()
        }
    }
}

private struct ReaderContent: View {
    @Bindable var model: ReaderModel
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubbing = false

    private var margin: CGFloat { pose.kind == .folded ? settings.foldedMargin : settings.unfoldedMargin }
    private var inset: CGFloat { pose.kind == .folded ? 14 : 20 }

    var body: some View {
        PagesView(model: model, margin: margin, mode: settings.readingMode, endPage: settings.endPage) { [folded = pose.kind == .folded] margin in
            if folded { settings.foldedMargin = margin } else { settings.unfoldedMargin = margin }
        }
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                // With the phone open, messages sit in the first half, off the crease.
                status.frame(maxWidth: pose.kind == .landscape ? pose.crease.minX : .infinity, maxHeight: pose.kind == .unfolded ? pose.crease.minY : .infinity)
                    .ignoresSafeArea()
            }
            .overlay(alignment: .top) { if model.showsControls { top.transition(slide(-1)) } }
            .overlay(alignment: .bottom) { if model.showsControls { bottom.transition(slide(1)) } }
            .statusBarHidden(!model.showsControls || model.showsOptions)
            .persistentSystemOverlays(model.showsControls ? .automatic : .hidden)
            .sheet(isPresented: $model.showsOptions) { ReadingOptions(folded: pose.kind == .folded).modifier(Themed()) }
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn
                #if DEBUG
                if Demo.screen == "end" { Task { try? await Task.sleep(for: .seconds(1.5)); model.goToEnd() } }
                if Demo.screen == "options" { Task { try? await Task.sleep(for: .seconds(1.5)); model.showsOptions = true } }
                #endif
            }
            .onChange(of: settings.idleSeconds) { _, seconds in model.idle = seconds }
            .onChange(of: settings.keepScreenOn) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .onChange(of: phase) { _, phase in if phase == .active { model.resumeClock() } else { model.finishSaving(); model.pauseClock() } }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                model.close()
            }
    }

    private func slide(_ direction: CGFloat) -> AnyTransition {
        reduceMotion ? .opacity : .offset(y: 28 * direction).combined(with: .opacity)
    }

    @ViewBuilder private var status: some View {
        if let problem = model.problem {
            ContentUnavailableView {
                Label("Couldn't open this chapter", systemImage: "wifi.exclamationmark")
            } description: { Text(problem) } actions: { Button("Try again") { model.load() }.buttonStyle(.glass) }
            .environment(\.colorScheme, .dark)
        } else if model.pages.isEmpty {
            ProgressView().tint(.white)
        }
    }

    private var top: some View {
        HStack {
            GlassCircle(title: "Back", symbol: "chevron.left", size: 48) { dismiss() }
            // Sideways, the title stays left of the crease.
            if pose.kind != .landscape { Spacer(minLength: 12) }
            VStack(spacing: 0) {
                Text(model.series.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(model.chapter.label).font(.caption).foregroundStyle(palette.sub).lineLimit(1)
            }
            .foregroundStyle(palette.ink).padding(.horizontal, 22).frame(minHeight: 48)
            .glassEffect(.regular.tint(palette.panel), in: .capsule)
            .accessibilityElement(children: .combine)
            .frame(maxWidth: pose.kind == .landscape ? max(0, pose.crease.minX - inset - 48 - 32) : nil, alignment: .leading)
            Spacer(minLength: 12)
            GlassCircle(title: "Reading options", symbol: "slider.horizontal.3", size: 48) { model.showsOptions = true }
        }
        .padding(.horizontal, inset).padding(.top, max(0, inset - pose.insets.top))
    }

    private var bottom: some View {
        HStack(spacing: 10) {
            GlassCircle(title: "Previous chapter", symbol: "chevron.left", size: 48) { if let older = model.older { model.open(older) } }
                .disabled(model.older == nil)
            HStack(spacing: 14) {
                Text("\(min(model.page + 1, max(1, model.pages.count))) of \(max(1, model.pages.count))")
                    .font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(palette.ink).fixedSize()
                Slider(value: Binding(get: { Double(model.page) }, set: { model.scrub(to: Int($0.rounded())) }),
                       in: 0...Double(max(1, model.pages.count - 1))) { Text("Page") } onEditingChanged: { scrubbing = $0 }
                    .disabled(model.pages.count < 2)
            }
            .padding(.horizontal, 20).frame(minHeight: 48)
            .glassEffect(.regular.tint(palette.panel), in: .capsule)
            GlassCircle(title: "Next chapter", symbol: "chevron.right", size: 48) { if let newer = model.newer { model.open(newer) } }
                .disabled(model.newer == nil)
        }
        .padding(.horizontal, inset).padding(.bottom, max(0, inset - pose.insets.bottom))
        // Sideways, these sit right of the crease.
        .frame(width: pose.kind == .landscape ? max(0, pose.size.width - pose.insets.trailing - pose.crease.maxX) : nil)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .sensoryFeedback(trigger: model.page) { _, _ in scrubbing ? .selection : nil }
    }
}

struct ReadingOptions: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    var folded: Bool
    @State private var brightness = 0.5
    @State private var screen: UIScreen?
    @State private var height: CGFloat = 340

    var body: some View {
        @Bindable var settings = settings
        VStack(spacing: 14) {
            HStack {
                Text("Reading").font(.title2.bold()).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
                    .frame(width: 44, height: 44).background(palette.fill, in: .circle).buttonStyle(.plain)
            }
            .padding(.leading, 8)
            Picker("Reading style", selection: $settings.readingMode) {
                Text("Scroll").tag(ReadingMode.scroll)
                Text("Pages").tag(ReadingMode.pages)
            }
            .pickerStyle(.segmented).controlSize(.large)
            VStack(spacing: 0) {
                SettingRow(title: "Brightness") {
                    Slider(value: $brightness, in: 0...1) { Text("Brightness") }.frame(maxWidth: 280)
                        .onChange(of: brightness) { _, value in screen?.brightness = CGFloat(value) }
                }
                RowLine()
                SettingRow(title: folded ? "Side margins, folded" : "Side margins, unfolded") {
                    Slider(value: folded ? $settings.foldedMargin : $settings.unfoldedMargin, in: 0...(folded ? 120 : 200)) { Text("Side margins") }.frame(maxWidth: 240)
                }
                RowLine()
                SettingRow(title: "End page between chapters") { Toggle("End page between chapters", isOn: $settings.endPage).labelsHidden().tint(.green) }
                RowLine()
                SettingRow(title: "Keep screen on") { Toggle("Keep screen on", isOn: $settings.keepScreenOn).labelsHidden().tint(.green) }
            }
            .background(palette.fill, in: .rect(cornerRadius: 24))
        }
        .padding(18)
        // Keeps Apple's glass, but in your color rather than the page's.
        .background(palette.panel.opacity(0.9).ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .statusBarHidden()
        .presentationDetents([.height(height)])
        .presentationBackgroundInteraction(.enabled)
        .onAppear {
            screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
            if let screen { brightness = Double(screen.brightness) }
        }
    }
}
