import Foundation
import Network

/// iOS asks once whether Talon may find devices on the local network, at the first
/// connection to an address on the home network. Until the user answers, that connection
/// can't go through. `reach` opens a plain connection to the address and waits for the
/// answer (and for the NAS), so the real request afterwards works the first time.
enum LocalNetwork {
    enum Outcome { case reachable, unreachable, notAllowed }

    /// - onAsking: called once when iOS is waiting for the user's answer (shown as a hint)
    static func reach(_ url: URL, timeout: TimeInterval = 60,
                      onAsking: @escaping @MainActor () -> Void = {}) async -> Outcome {
        guard let host = url.host, !host.isEmpty else { return .unreachable }
        let number = url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: number)) else { return .unreachable }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 10            // once allowed: a wrong address fails quickly
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: nil, tcp: tcp))
        let queue = DispatchQueue(label: "talon.localnetwork")
        let result = Once(conn)
        return await withCheckedContinuation { (c: CheckedContinuation<Outcome, Never>) in
            result.continuation = c
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    result.finish(.reachable)
                case .failed, .cancelled:
                    result.finish(.unreachable)
                case .waiting(let error):
                    if denied(conn, error) {
                        // iOS is asking the user (or was told no): keep waiting for the answer
                        if !result.asked {
                            result.asked = true
                            Task { @MainActor in onAsking() }
                        }
                    } else {
                        result.finish(.unreachable)    // refused or no route: the request says why
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                result.finish(result.asked ? .notAllowed : .unreachable)
            }
        }
    }

    private static func denied(_ conn: NWConnection, _ error: NWError) -> Bool {
        if conn.currentPath?.unsatisfiedReason == .localNetworkDenied { return true }
        if case .dns(let code) = error, code == -65570 { return true }       // kDNSServiceErr_PolicyDenied
        return "\(error)".contains("PolicyDenied")
    }

    /// Resumes the continuation once and closes the connection.
    private final class Once {
        let conn: NWConnection
        var continuation: CheckedContinuation<Outcome, Never>?
        /// iOS waits for the user's answer (used on the connection's queue only)
        var asked = false
        private let lock = NSLock()

        init(_ conn: NWConnection) { self.conn = conn }

        func finish(_ outcome: Outcome) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            guard let c else { return }
            conn.stateUpdateHandler = nil
            conn.cancel()
            c.resume(returning: outcome)
        }
    }

    static let notAllowedText = "Talon may not use your local network. Allow it under Settings → Privacy & Security → Local Network → Talon, then try again."
}
