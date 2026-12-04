# App Store screenshots

Taken on GitHub's Mac, in the iPhone simulator (iPhone 16 Pro: 1206 × 2622, the 6.3" size Apple
requires), against a demo Talon. Nothing is sent to Apple.

<https://github.com/claudeailab/Talon/actions/workflows/ci.yml> → **Run workflow** → tick
**Take the App Store screenshots** → **Run workflow**. About 10 minutes. The pictures are the
run's artifact **screenshots** (also `test/`, the test's own copies, useful when a step failed).

- `serve.py`: Talon in demo mode over HTTPS, at `https://nas.example.com` (the address away
  from home) and `https://192.168.1.50` (at home); both lead to the runner itself.
- `seed.py`: turns on WebDAV, lets the demo user **alice** (password `talon`) write to Media,
  and adds photos (from picsum.photos, Unsplash licence) to Media/Photos. The same photos go
  into the simulator's photo library for the backup.
- `../TalonScreenshots/Screenshots.swift`: the UI test that signs in and takes each picture.
  Each test starts the app again, so one that fails does not stop the others.
