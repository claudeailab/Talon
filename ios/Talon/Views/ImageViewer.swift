import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// Full-screen pictures and videos of a folder: swipe left or right for the next or previous one,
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
                    if FileThumb.isVideo(item.name) {
                        StreamingVideo(item: item, active: i == index)
                            .tag(i)
                    } else {
                        ZoomablePhoto(item: item, zoomed: i == index ? $zoomed : .constant(false),
                                      onTap: { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } },
                                      onLoaded: { files[item.id] = $0 })
                            .tag(i)
                    }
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

/// A video on the NAS, played while it loads: the player asks for the parts it needs
/// (Range requests), through the app's own connection (its sign-in and trusted certificate).
private struct StreamingVideo: View {
    let item: DavItem
    let active: Bool
    @Environment(\.dav) private var dav
    @State private var stream: VideoStream?
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.clear
            if let player {
                VideoPlayer(player: player)
            } else {
                ProgressView().tint(.white)
            }
        }
        .onAppear {
            guard player == nil, let dav else { return }
            // sound also with the ring/silent switch on silent, like the Photos app
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            let s = VideoStream(client: dav, item: item)
            stream = s
            player = AVPlayer(playerItem: AVPlayerItem(asset: s.asset))
            if active { player?.play() }
        }
        .onDisappear {
            player?.pause()
            player = nil
            stream?.close()
            stream = nil
        }
        .onChange(of: active) { a in
            if a { player?.play() } else { player?.pause() }
        }
    }
}

/// Feeds AVPlayer from the NAS: each part the player asks for becomes a Range request.
final class VideoStream: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate {
    let asset: AVURLAsset
    private let client: DavClient
    private let path: [String]
    private let type: String
    private let queue = DispatchQueue(label: "talon.video")
    private var session: URLSession!
    /// open requests by task (used on `queue` only)
    private var loading: [Int: AVAssetResourceLoadingRequest] = [:]
    private var tasks: [Int: URLSessionDataTask] = [:]

    init(client: DavClient, item: DavItem) {
        self.client = client
        path = item.path
        type = UTType(filenameExtension: (item.name as NSString).pathExtension.lowercased())?.identifier ?? UTType.movie.identifier
        var c = URLComponents(url: client.url(item.path), resolvingAgainstBaseURL: false)
        c?.scheme = "talon-stream"          // not http(s), so the player asks this class for the bytes
        asset = AVURLAsset(url: c?.url ?? client.url(item.path))
        super.init()
        let ops = OperationQueue()
        ops.underlyingQueue = queue
        ops.maxConcurrentOperationCount = 1
        session = URLSession(configuration: .default, delegate: self, delegateQueue: ops)
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    func close() {
        session.invalidateAndCancel()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        var r = client.fileRequest(path)
        if let d = loadingRequest.dataRequest {
            let start = d.requestedOffset
            if d.requestsAllDataToEndOfResource {
                r.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else {
                r.setValue("bytes=\(start)-\(start + Int64(d.requestedLength) - 1)", forHTTPHeaderField: "Range")
            }
        } else {
            r.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        let task = session.dataTask(with: r)
        loading[task.taskIdentifier] = loadingRequest
        tasks[task.taskIdentifier] = task
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        for (id, r) in loading where r === loadingRequest {
            tasks[id]?.cancel()
            loading[id] = nil
            tasks[id] = nil
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let req = loading[dataTask.taskIdentifier] else { completionHandler(.cancel); return }
        guard let h = response as? HTTPURLResponse, h.statusCode == 206 || h.statusCode == 200 else {
            req.finishLoading(with: DavError.http((response as? HTTPURLResponse)?.statusCode ?? 0, ""))
            loading[dataTask.taskIdentifier] = nil
            completionHandler(.cancel)
            return
        }
        if let info = req.contentInformationRequest {
            info.contentType = type
            info.isByteRangeAccessSupported = h.statusCode == 206
            // "bytes 0-1/123456" → 123456
            if let range = h.value(forHTTPHeaderField: "Content-Range"), let total = range.split(separator: "/").last.flatMap({ Int64($0) }) {
                info.contentLength = total
            } else {
                info.contentLength = h.expectedContentLength
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        loading[dataTask.taskIdentifier]?.dataRequest?.respond(with: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let req = loading[task.taskIdentifier] else { return }
        loading[task.taskIdentifier] = nil
        tasks[task.taskIdentifier] = nil
        if let error { req.finishLoading(with: error) } else { req.finishLoading() }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = client.evaluate(challenge)
        completionHandler(disposition, credential)
    }
}
