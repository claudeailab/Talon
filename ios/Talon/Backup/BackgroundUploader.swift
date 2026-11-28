import BackgroundTasks
import Foundation
import UIKit

/// Uploads that iOS carries out itself (a background URLSession): they go on after the
/// app is left or closed, and iOS wakes the app when they are done. Each task remembers
/// the photo and where it counts as backed up.
final class BackgroundUploader: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate {
    static let shared = BackgroundUploader()
    static let identifier = "io.github.claudeailab.talon.upload"

    /// iOS's completion handler after it woke the app for finished uploads
    var completion: (() -> Void)?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    /// Reconnects to the uploads iOS is carrying out (after the app was started again).
    func start() { _ = session }

    func enqueue(_ file: URL, request: URLRequest, asset: String, store: String) {
        let task = session.uploadTask(with: request, fromFile: file)
        task.taskDescription = [asset, store, file.path].joined(separator: "\n")
        task.resume()
    }

    /// The photos iOS is still uploading.
    func pendingAssets() async -> Set<String> {
        let tasks = await session.allTasks
        return Set(tasks.compactMap { $0.taskDescription?.components(separatedBy: "\n").first })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let parts = task.taskDescription?.components(separatedBy: "\n") ?? []
        guard parts.count == 3 else { return }
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: parts[2]).deletingLastPathComponent())
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        // a failed upload is simply tried again by the next backup
        guard error == nil, (200..<300).contains(status) else { return }
        let asset = parts[0], store = parts[1]
        Task { @MainActor in PhotoBackup.shared.markUploaded(asset, store: store) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.completion?()
            self.completion = nil
        }
    }

    /// Talon's own certificate: accepted when it is the one the user trusted.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else if let pin = SavedAccount.load()?.pin, DavClient.fingerprint(trust) == pin {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// iOS wakes the app now and then in the background, typically at night while the iPhone
/// charges, to hand new photos to BackgroundUploader.
enum BackgroundBackup {
    static let identifier = "io.github.claudeailab.talon.backup"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
            handle(task)
        }
    }

    /// Asks iOS for the next background run (it decides when; usually while charging).
    static func schedule() {
        let r = BGProcessingTaskRequest(identifier: identifier)
        r.requiresNetworkConnectivity = true
        r.requiresExternalPower = true
        r.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    private static func handle(_ task: BGProcessingTask) {
        schedule()
        let work = Task { @MainActor in
            _ = await PhotoBackup.shared.queueNewPhotos(until: Date().addingTimeInterval(8 * 60))
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundBackup.register()
        BackgroundUploader.shared.start()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundUploader.shared.completion = completionHandler
        BackgroundUploader.shared.start()
    }
}
