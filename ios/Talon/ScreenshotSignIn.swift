#if SCREENSHOTS
import Foundation

/// Only in the build that takes the App Store screenshots (ios/Screenshots/README.md; the
/// SCREENSHOTS flag is set by that job alone): signs in to the demo NAS with what the UI test
/// passes, instead of typing it (the simulator does not reliably type into password fields).
enum ScreenshotSignIn {
    @MainActor static func apply(_ session: Session) {
        let env = ProcessInfo.processInfo.environment
        guard session.client == nil,
              let server = env["TALON_SHOT_SERVER"].flatMap(URL.init(string:)),
              let user = env["TALON_SHOT_USER"], let password = env["TALON_SHOT_PASSWORD"] else { return }
        let pin = env["TALON_SHOT_PIN"]
        var a = Account(server: server, user: user, pin: pin)
        if let second = env["TALON_SHOT_SECOND"].flatMap(URL.init(string:)) {
            a.second = second
            a.secondPin = pin
            a.nasID = env["TALON_SHOT_ID"]
        }
        session.signIn(a, password: password, access: GatePass())
    }
}
#endif
