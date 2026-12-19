// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct TranscriptScroll<Content: View>: View {
    @Binding var follow: Bool
    var matchID: String? = nil
    @ViewBuilder var content: () -> Content
    @State private var previous: TranscriptViewport?
    @Namespace private var end

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                content()
                    .id(end)
                    .onGeometryChange(for: TranscriptViewport?.self) { proxy in
                        proxy.bounds(of: .scrollView).map { TranscriptViewport(bounds: $0, height: proxy.size.height) }
                    } action: { viewport in
                        guard let viewport else { return }
                        let pinned = viewport.follows(after: previous, following: follow)
                        previous = viewport
                        if pinned != follow { follow = pinned }
                        if pinned && !viewport.atBottom { reader.scrollTo(end, anchor: .bottom) }
                    }
            }
            .onChange(of: matchID) {
                if let matchID { reader.scrollTo(matchID, anchor: .center) }
            }
            .onChange(of: follow) {
                if follow { reader.scrollTo(end, anchor: .bottom) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !follow {
                    Button { follow = true } label: {
                        Image(systemName: "arrow.down").frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle()).shadow(radius: 2)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Jump to latest").padding(12)
                }
            }
        }
    }
}
