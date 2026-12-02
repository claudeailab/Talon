import SwiftUI

/// Full-screen pictures of a folder: swipe left or right for the next or previous one,
/// swipe down to close, pinch or double-tap to zoom, tap to show or hide the controls.
/// The small preview from the NAS shows at once; the original replaces it when it has loaded.
struct ImageViewer: View {
    let items: [DavItem]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss
    @State private var drag: CGFloat = 0
    /// nil while undecided; true once a drag is vertical (closing), false when horizontal (paging)
    @State private var vertical: Bool?
    @State private var zoomed = false
    @State private var chrome = true
    @State private var files: [String: URL] = [:]

    private var progress: CGFloat { min(1, abs(drag) / 320) }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - progress).ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    ZoomablePhoto(item: item, zoomed: i == index ? $zoomed : .constant(false),
                                  onTap: { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } },
                                  onLoaded: { files[item.id] = $0 })
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .offset(y: drag)
            .scaleEffect(1 - progress * 0.2)
            .simultaneousGesture(closeDrag)
            if chrome && drag == 0 { topBar.transition(.opacity) }
        }
        .statusBarHidden(!chrome)
        .onChange(of: index) { _ in zoomed = false }
    }

    /// Swipe down to close: the picture follows the finger and the background fades.
    private var closeDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                guard !zoomed else { return }
                if vertical == nil { vertical = abs(v.translation.height) > abs(v.translation.width) }
                guard vertical == true else { return }
                drag = max(0, v.translation.height)
            }
            .onEnded { v in
                defer { vertical = nil }
                guard vertical == true, !zoomed else { return }
                if v.predictedEndTranslation.height > 220 || v.translation.height > 130 {
                    withAnimation(.easeOut(duration: 0.22)) { drag = UIScreen.main.bounds.height }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { dismiss() }
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { drag = 0 }
                }
            }
    }

    private var topBar: some View {
        VStack {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Close")
                Spacer()
                VStack(spacing: 1) {
                    Text(items[index].name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("\(index + 1) of \(items.count)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let url = files[items[index].id] {
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Share")
                } else {
                    Color.clear.frame(width: 36, height: 36)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
        }
        .environment(\.colorScheme, .dark)
    }
}

/// One picture: preview first, then the original; pinch, double-tap and pan when zoomed.
private struct ZoomablePhoto: View {
    let item: DavItem
    @Binding var zoomed: Bool
    let onTap: () -> Void
    let onLoaded: (URL) -> Void
    @Environment(\.dav) private var dav
    @State private var image: UIImage?
    @State private var full = false
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                }
                if !full && !failed {
                    ProgressView().tint(.white)
                }
                if failed && image == nil {
                    Label("This picture could not be opened.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(magnify)
            .highPriorityGesture(pan, including: scale > 1 ? .all : .none)
            .onTapGesture(count: 2) { toggleZoom() }
            .onTapGesture { onTap() }
        }
        .onChange(of: zoomed) { z in if !z && scale > 1 { reset() } }
        .task(id: item.id) { await load() }
    }

    private var magnify: some Gesture {
        MagnificationGesture()
            .onChanged { v in
                scale = min(6, max(1, base * v))
                zoomed = scale > 1.01
            }
            .onEnded { _ in
                base = scale
                if scale < 1.05 { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { reset() } }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { v in
                offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height)
            }
            .onEnded { _ in lastOffset = offset }
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            if scale > 1 {
                reset()
            } else {
                scale = 2.5
                base = 2.5
                zoomed = true
            }
        }
    }

    private func reset() {
        scale = 1
        base = 1
        offset = .zero
        lastOffset = .zero
        zoomed = false
    }

    private func load() async {
        guard let dav else { return }
        if image == nil { image = await dav.thumbnail(item, size: 640) }
        do {
            let url = try await dav.download(item)
            let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                UIImage(contentsOfFile: url.path)?.preparingForDisplay()
            }.value
            if let decoded {
                image = decoded
                full = true
                onLoaded(url)
            } else {
                failed = true
            }
        } catch {
            failed = true
        }
    }
}
