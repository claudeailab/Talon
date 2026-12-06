import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Save to Talon" in the Share sheet: choose a folder on the NAS and the shared files,
/// photos or videos are uploaded there. Uses the app's sign-in (the shared keychain).
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let model = ShareModel(providers: providers) { [weak self] cancelled in
            if cancelled {
                self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            } else {
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Stage: Equatable { case connecting, browsing, saving(done: Int, total: Int), failed(String), noAccount }

    let providers: [NSItemProvider]
    private let finish: (Bool) -> Void
    @Published var stage = Stage.connecting
    @Published var path: [String] = []
    @Published var folders: [DavItem] = []
    @Published var loading = false
    @Published var error: String?
    private(set) var client: DavClient?
    /// items already saved (Try again goes on with the next one)
    private var saved = 0

    init(providers: [NSItemProvider], finish: @escaping (Bool) -> Void) {
        self.providers = providers
        self.finish = finish
        Task { await connect() }
    }

    func connect() async {
        stage = .connecting
        guard let c = await SavedAccount.client() else { stage = .noAccount; return }
        client = c
        stage = .browsing
        // the folder used last time, when it is still there
        let last = UserDefaults.standard.stringArray(forKey: "share.folder") ?? []
        await open(last)
        if error != nil, !last.isEmpty { await open([]) }
    }

    func open(_ p: [String]) async {
        guard let client else { return }
        loading = true
        error = nil
        do {
            folders = try await client.list(p).filter(\.isDir)
            path = p
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    func cancel() { finish(true) }

    /// a new folder here, opened at once
    func makeFolder(_ name: String) async {
        guard let client, !path.isEmpty else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if n.contains("/") { error = "A name can't contain \u{201C}/\u{201D}."; return }
        do {
            try await client.makeFolder(path + [n])
            await open(path + [n])
        } catch {
            self.error = error.localizedDescription
        }
    }

    func save() async {
        guard let client, !path.isEmpty, stage == .browsing else { return }
        // at once, so a second tap on Save does nothing
        stage = .saving(done: saved, total: providers.count)
        UserDefaults.standard.set(path, forKey: "share.folder")
        // the names in the folder, so nothing there is replaced; not saved when unknown
        var taken: Set<String>
        do {
            taken = Set(try await client.list(path).map { $0.name.lowercased() })
        } catch {
            stage = .failed(error.localizedDescription)
            return
        }
        for (i, p) in providers.enumerated() where i >= saved {
            stage = .saving(done: i, total: providers.count)
            do {
                let (file, cleanup) = try await Self.file(from: p)
                defer { cleanup() }
                let name = Self.freeName(file.lastPathComponent, taken: taken)
                taken.insert(name.lowercased())
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                try await client.upload(file, to: path + [name], modified: modified)
                saved = i + 1
            } catch {
                stage = .failed(error.localizedDescription)
                return
            }
        }
        stage = .saving(done: providers.count, total: providers.count)
        finish(false)
    }

    /// "Photo.jpg" → "Photo 2.jpg" (as the app's Keep both) when the folder has one: nothing
    /// on the NAS is replaced
    static func freeName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name.lowercased()) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    /// The shared item as a file of its own (iOS removes its copy when the callback ends).
    static func file(from p: NSItemProvider) async throws -> (URL, () -> Void) {
        let preferred = [UTType.movie, .image, .pdf, .data, .item].map(\.identifier)
        let type = preferred.first { p.hasItemConformingToTypeIdentifier($0) } ?? p.registeredTypeIdentifiers.first ?? UTType.data.identifier
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cleanup = { _ = try? FileManager.default.removeItem(at: dir) }
        do {
            let dest: URL = try await withCheckedThrowingContinuation { cont in
                _ = p.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    guard let url else {
                        cont.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                        return
                    }
                    var name = url.lastPathComponent
                    if let suggested = p.suggestedName, !suggested.isEmpty {
                        let ext = url.pathExtension
                        name = suggested.hasSuffix("." + ext) || ext.isEmpty ? suggested : suggested + "." + ext
                    }
                    name = name.replacingOccurrences(of: "/", with: "-")
                    let target = dir.appendingPathComponent(name)
                    do {
                        try FileManager.default.copyItem(at: url, to: target)
                        cont.resume(returning: target)
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
            return (dest, cleanup)
        } catch {
            cleanup()
            throw error
        }
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(model.path.last ?? "Save to Talon")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { model.cancel() }
                    }
                    if model.stage == .browsing {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { Task { await model.save() } }
                                .disabled(model.path.isEmpty || model.loading)
                        }
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .connecting:
            ProgressView("Connecting to your NAS…")
        case .noAccount:
            message("Open Talon and sign in first", "Talon saves here with the app's sign-in.")
        case let .failed(text):
            VStack(spacing: 16) {
                message("Not saved", text)
                Button("Try again") { model.stage = .browsing }
            }
        case let .saving(done, total):
            VStack(spacing: 12) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text(total == 1 ? "Saving…" : "Saving \(min(done + 1, total)) of \(total)…").foregroundStyle(.secondary)
            }
            .padding(32)
        case .browsing:
            List {
                Section {
                    if !model.path.isEmpty {
                        Button {
                            Task { await model.open(Array(model.path.dropLast())) }
                        } label: {
                            Label(model.path.count == 1 ? "Shared folders" : model.path[model.path.count - 2], systemImage: "chevron.left")
                        }
                        Button { newName = ""; naming = true } label: {
                            Label("New folder", systemImage: "folder.badge.plus")
                        }
                    }
                    ForEach(model.folders) { f in
                        Button {
                            Task { await model.open(f.path) }
                        } label: {
                            Label(f.name, systemImage: "folder.fill").foregroundStyle(.primary)
                        }
                    }
                    if model.folders.isEmpty, !model.loading {
                        Text(model.path.isEmpty ? "No shared folders" : "No folders here").foregroundStyle(.secondary)
                    }
                } footer: {
                    if let e = model.error {
                        Text(e).foregroundStyle(.red)
                    } else {
                        Text(model.path.isEmpty ? "Choose a folder." : "\(model.providers.count == 1 ? "The item is" : "\(model.providers.count) items are") saved in \(model.path.joined(separator: " › ")). A file with the same name is kept: the new one gets a number.")
                    }
                }
            }
            .overlay { if model.loading { ProgressView() } }
            .alert("New folder", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create") { Task { await model.makeFolder(newName) } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func message(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
    }
}
