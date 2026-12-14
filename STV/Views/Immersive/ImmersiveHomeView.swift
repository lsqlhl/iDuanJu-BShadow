//
//  ImmersiveHomeView.swift
//  沉浸式首页（B/InPlayer 风格复刻）：全屏海报 hero 轮播 + 顶部源胶囊 +
//  继续观看横滑。视觉层独立，数据与路由全部复用 A 现有体系（SiteKit/Library/
//  Route.series）——由影子开关 bshadow.ui.immersive 控制是否替换经典首页。
//
//  视觉来源：InPlayer v2 沉浸首页（截图对照复刻）。玻璃材质复用 RootTabView
//  既有悬浮胶囊（外层），本视图只负责内容区。
//

import SwiftUI

struct ImmersiveHomeView: View {
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var lib = LibraryStore.shared
    @Environment(\.colorScheme) private var scheme

    @State private var sources: [DramaSource] = []
    @State private var selected: DramaSource?
    @State private var items: [HGSeries] = []
    @State private var heroIndex = 0
    @State private var loading = false
    @State private var loadError: String?

    /// 外层 RootTabView 已提供 NavigationStack——本视图只做内容区。
    var body: some View { content }

    @ViewBuilder private var content: some View {
        ZStack {
            heroPager
            LinearGradient(colors: [.clear, .clear, scheme == .dark ? .black.opacity(0.55) : .black.opacity(0.62),
                                    scheme == .dark ? .black.opacity(0.92) : .black.opacity(0.90)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                topBar
                Spacer()
                heroCaption
            }
            .padding(.horizontal, 18)
        }
        .overlay(alignment: .bottom) { bottomStrip }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { refreshSources() }
        .task(id: selected?.rawValue) { await loadItems() }
    }

    // MARK: - 顶部胶囊（源切换 + 搜索，复刻 B 的顶栏形态）

    private var topBar: some View {
        HStack(spacing: 10) {
            if !sources.isEmpty {
                Menu {
                    ForEach(sources, id: \.rawValue) { s in
                        Button(label(s)) { selected = s }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(label(selected ?? sources.first!)).font(.callout.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                }
            } else {
                Text("剧影").font(.headline)
            }
            Spacer()
            NavigationLink(value: Route.search) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .padding(11)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 6)
    }

    private func label(_ s: DramaSource) -> String {
        if let code = s.djmodCode { return "[B] \(code)" }
        if let p = s.pluginID { return p }
        if let c = s.cmsKey { return c }
        return s.rawValue.capitalized
    }

    // MARK: - 海报 hero 轮播

    private var heroPager: some View {
        Group {
            if loading && items.isEmpty {
                VStack { Spacer(); ProgressView().padding(.bottom, 160); Spacer() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(STVTheme.bg)
            } else if items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "sparkles.tv").font(.largeTitle).foregroundStyle(.secondary)
                    Text(loadError ?? "该源暂无内容").foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(STVTheme.bg)
            } else {
                TabView(selection: $heroIndex) {
                    ForEach(Array(items.prefix(24).enumerated()), id: \.offset) { idx, s in
                        AsyncImage(url: URL(string: s.cover)) { phase in
                            if let img = phase.image { img.resizable().scaledToFill() }
                            else { Rectangle().fill(STVTheme.bg.opacity(0.6)) }
                        }
                        .ignoresSafeArea()
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }
        }
    }

    private var heroCaption: some View {
        Group {
            if items.indices.contains(heroIndex) {
                let s = items[heroIndex]
                VStack(alignment: .leading, spacing: 8) {
                    Text(s.title)
                        .font(.system(size: 34, weight: .heavy))
                        .lineLimit(2)
                    Text(Fmt.meta(s)).font(.callout).foregroundStyle(.white.opacity(0.85))
                    if let sub = s.subtitle { Text(sub).font(.footnote).foregroundStyle(.white.opacity(0.7)) }
                    Capsule()
                        .fill(.white.opacity(0.25))
                        .frame(width: 64, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white)
                                .frame(width: max(8, 64 * progressFraction), height: 4)
                        }
                        .padding(.top, 4)
                    NavigationLink(value: Route.series(s)) {
                        Label("立即播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 22).padding(.vertical, 10)
                            .background(.white.opacity(0.92), in: Capsule())
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
                .padding(.bottom, 130)
                .transition(.opacity)
                .id("hero\(heroIndex)")
            } else {
                Color.clear.frame(height: 180)
            }
        }
    }

    private var progressFraction: Double {
        guard !items.isEmpty else { return 0 }
        return Double(heroIndex + 1) / Double(min(items.count, 24))
    }

    // MARK: - 底部：继续观看横滑

    private var bottomStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !lib.continueWatching.isEmpty {
                HStack {
                    Text("继续观看").font(.headline)
                    Spacer()
                    NavigationLink(value: Route.history) { Image(systemName: "chevron.right").font(.footnote) }
                        .buttonStyle(.plain)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(lib.continueWatching.prefix(12)) { wp in
                            NavigationLink(value: Route.series(wp.series)) {
                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack(alignment: .bottomLeading) {
                                        AsyncImage(url: URL(string: wp.series.cover)) { phase in
                                            if let img = phase.image { img.resizable().scaledToFill() }
                                            else { Rectangle().fill(.gray.opacity(0.3)) }
                                        }
                                        .frame(width: 118, height: 74)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(alignment: .topLeading) {
                                            Text("第\(wp.episodeNumber)集")
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                                                .padding(5)
                                        }
                                    }
                                    Text(wp.series.title).font(.caption.weight(.medium)).lineLimit(1)
                                    Text(wp.resumeLabel).font(.caption2).foregroundStyle(.secondary)
                                }
                                .frame(width: 118)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
                .padding(.bottom, 74)
            }
        }
    }

    // MARK: - 数据

    private func refreshSources() {
        let all = SiteKit.all
        sources = all.filter { !$0.rawValue.hasPrefix("tvl.") }
        if selected == nil || !sources.contains(selected!) {
            selected = sources.first
        }
    }

    private func loadItems() async {
        guard let s = selected else { return }
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            guard let provider = SiteKit.provider(s) else { throw ProviderError.invalid("源不可用") }
            let r = try await provider.list(SiteCategory(id: DjmodVideoProvider.homeID, title: "推荐", path: ""), page: 1)
            items = r.items
            heroIndex = 0
        } catch {
            items = []
            loadError = error.localizedDescription
        }
    }
}

// MARK: - 兼容 onChange（iOS 16 签名）

private extension View {
    func onChangeCompat(of value: some Equatable, _ action: @escaping () -> Void) -> some View {
        onChange(of: value) { _ in action() }
    }
}

private extension Array {
    func joined(_ sep: String) -> String { map { "\($0)" }.joined(separator: sep) }
}
