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

    /// Where on the NAS iOS is still uploading to (URL paths).
    func pendingPaths() async -> Set<String> {
        let tasks = await session.allTasks
        return Set(tasks.compactMap { $0.originalRequest?.url?.path })
    }

    /// Stops the uploads iOS has not finished (sign-out: they would go on with the old sign-in).
    func cancelAll() {
        session.getAllTasks { tasks in
            for t in tasks {
                t.cancel()
                let parts = t.taskDescription?.components(separatedBy: "\n") ?? []
                if parts.count == 3 { try? FileManager.default.removeItem(at: URL(fileURLWithPath: parts[2]).deletingLastPathComponent()) }
            }
        }
    }

    /// The photos iOS is still uploading (their keys, see PhotoBackup).
    func pendingAssets() async -> Set<String> {
        let tasks = await session.allTasks
        return Set(tasks.compactMap { $0.taskDescription?.components(separatedBy: "\n").first })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let parts = task.taskDescription?.components(separatedBy: "\n") ?? []
        guard parts.count == 3 else { return }
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: parts[2]).deletingLastPathComponent())
        let asset = parts[0], store = parts[1]
        let name = URL(fileURLWithPath: parts[2]).lastPathComponent
        let size = task.countOfBytesExpectedToSend
        let address = task.originalRequest?.url
        guard error == nil, let r = task.response as? HTTPURLResponse else {
            // not sent (no network, cancelled): simply tried again by the next backup
            return
        }
        // iOS follows redirects by itself here: only an answer from Talon's WebDAV (it always
        // carries a DAV header) means the photo arrived, not a sign-in page in front of the NAS
        let fromTalon = r.value(forHTTPHeaderField: "DAV") != nil
        let status = r.statusCode
        if (200..<300).contains(status), fromTalon {
            Notifier.countUpload()
            Task { @MainActor in PhotoBackup.shared.markUploaded(asset, store: store) }
        } else if status == 413 {
            Task { @MainActor in PhotoBackup.shared.markSkipped(asset, name: name, size: size, tooLarge: true, at: address) }
        } else if status == 401 {
            Task { @MainActor in PhotoBackup.shared.setProblem(.password) }
        } else if !fromTalon, status < 400 || status == 403 {
            Task { @MainActor in PhotoBackup.shared.setProblem(.signIn) }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            Notifier.postSummary()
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
        } else if let a = SavedAccount.load(), let fp = DavClient.fingerprint(trust), fp == a.pin || fp == a.secondPin {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// iOS wakes the app now and then in the background while the iPhone charges (usually at
/// night) to back up new photos.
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
        // sends the photos itself for 3 minutes (iOS may end the run any time after, with only
        // seconds' notice), then hands the rest to iOS until the run ends; iOS uploads those
        // when it sees fit, usually while the iPhone charges on Wi-Fi
        let work = Task { @MainActor in
            _ = await PhotoBackup.shared.backUpInBackground(sendUntil: Date().addingTimeInterval(3 * 60), queueUntil: .distantFuture,
                                                            source: .charging)
            Notifier.postSummary()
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
