# App Store screenshots

Taken on GitHub's Mac, in the iPhone simulator (iPhone 16 Pro: 1206 × 2622, the 6.3" size Apple
requires), against a demo Talon. Nothing is sent to Apple.

<https://github.com/claudeailab/Talon/actions/workflows/ci.yml> → **Run workflow** → tick
**Take the App Store screenshots** → **Run workflow**. About 10 minutes. The pictures are the
run's artifact **screenshots**: `1-folder.png` … `7-deleted.png`, and `test/` with the
test's screen recordings, useful when a step failed.

- `serve.py`: Talon in demo mode over HTTPS, at `https://203.0.113.10` (the address away
  from home; a range for documentation only) and `https://192.168.1.50` (at home); both lead to
  the runner itself. Both are IP addresses: for a domain name, iOS's App Transport Security does
  not let the app accept the NAS's own certificate.
- `seed.py`: turns on WebDAV, lets the demo user **alice** (password `talon`) write to Media,
  and adds photos (from picsum.photos, Unsplash licence) to Media/Photos. The same photos go
  into the simulator's photo library for the backup.
- `../TalonScreenshots/Screenshots.swift`: the UI test that taps through the app and takes each
  picture. Each test starts the app again, so one that fails does not stop the others.
- `../Talon/ScreenshotSignIn.swift`: compiled only into this build (flag `SCREENSHOTS`): the app
  signs in to the demo NAS by itself, with both addresses and the certificate's fingerprint,
  instead of typing (the simulator does not reliably type into password fields).
