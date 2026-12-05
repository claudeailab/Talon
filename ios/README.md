# Talon NAS for iPhone

Browse the files on your Talon NAS and back up your camera roll to it.

**Get it on the App Store:** <https://apps.apple.com/app/id6840921489>. Browsing, opening, sharing and uploading files are free;
**Talon Pro** (0.99 USD a month) adds automatic camera roll backup.

- **Files:** the shared folders you may open, their folders and files, sorted by name, date,
  size or kind. Tap a file to preview it (photos, videos, PDFs, documents) and share it;
  pictures and videos open full screen (videos stream from the NAS; swipe left/right for the next,
  down to close). Upload files and photos (with their original names and dates), create folders;
  touch and hold, or **Select** several, to share, save to Photos, rename, move, copy or delete.
  An upload whose name is already there asks: **Keep both**, **Replace** or **Skip**.
- **Photos:** backs up the camera roll to a folder you choose (administrators: any
  folder on a volume, listed as **Volume <name>**; others: a shared folder), sorted into
  `<folder>/<year>/<month>/` (the month written like the NAS's date format, e.g. `2026/11-2026`), as the original files with their original dates.
  Each photo is uploaded once. **Backup Photos** and **Backup Videos** choose what is sent;
  **Backup Automatically** sends new ones each time the app opens and in the background.
  Optional: **Backup Live Photos** and **Backup Edited Versions**. A file that can't be sent
  (e.g. refused as too large at the address in use) is skipped and listed under **Not backed up**; the rest
  goes on. Leaving the app during **Back up now** hands the rest to iOS. Notifications say when
  a background backup is done or paused (password changed, sign-in expired).
- **Home & away** (Settings): a second address of the NAS; the app uses the home address when it
  answers and the other one elsewhere. Both must answer with the same NAS id (`X-Talon-Id`,
  asked without the password) before the password is sent there.
- **Recently deleted** (bin button in Files): restore what you deleted, for 30 days.

It talks to Talon over WebDAV (`https://<nas>/dav/`) with a Talon user name and
password, so each user sees exactly the shared folders they may open, read-only or
read & write. Turn **WebDAV** on under **Services** in Talon first.

Talon's own HTTPS certificate is trusted once: the app shows its SHA-256 fingerprint
when you connect for the first time.

## App Store

The App Store version is the normal way to install it. The sideloaded build below has Talon Pro unlocked, for testing.

Publishing and new versions (built, signed and uploaded by GitHub, no Mac needed): [APPSTORE.md](APPSTORE.md).

## Install it from Windows (sideloading)

Download the unsigned app: **https://github.com/claudeailab/Talon/releases/download/ios-app/Talon.ipa**
(rebuilt by GitHub each time the app changes).

Open it with a sideloading tool such as **Sideloadly** (Windows or Mac), connect the
iPhone with a cable, sign in with your Apple ID and start. A free Apple ID keeps the app
working for 7 days; sideload it again to renew. On the iPhone, trust your Apple ID under
**Settings → General → VPN & Device Management**, and on iOS 16 or later turn on
**Settings → Privacy & Security → Developer Mode**.

## Install it from a Mac with Xcode

You need a Mac with Xcode 15 or later.

```bash
brew install xcodegen
cd ios && xcodegen && open Talon.xcodeproj
```

In Xcode: select the **Talon** target → **Signing & Capabilities** → choose your
**Team** (a free Apple ID works; it is valid for 7 days, a paid Apple Developer account
for a year and for TestFlight). Connect the iPhone, select it at the top and press
**Run**. On the iPhone, allow the developer under **Settings → General → VPN & Device
Management** the first time.

## Backing up without opening the app

With **Backup Automatically** on:
- the app sends new photos each time it opens;
- a backup started in the app goes on after you leave it (iOS 26 and later, with its
  progress shown by iOS; earlier versions hand what is left to iOS);
- iOS wakes the app in the background now and then, usually at night while the iPhone
  charges: the app sends the new photos itself for a few minutes, then hands the rest to
  iOS, which uploads them when it sees fit (usually while the iPhone charges on Wi-Fi).

**Photos → Background backups** lists every background run: when it happened and what it
sent. For a moment you choose, the Shortcuts app has the action **Backup Photos with Talon**
(e.g. in an automation when the iPhone starts charging).

iOS decides when background work runs: not in Low Power Mode, not after the app was
swiped away in the app switcher (open it once again), and only with Background App
Refresh on for Talon (the Photos tab says so when it is off). A sign-in page in front of
the NAS can pause it (see below).

## Behind a sign-in page

- **A tunnel without a sign-in** (e.g. Cloudflare Tunnel): enter the public address, e.g.
  `https://nas.example.com`. Its certificate is trusted automatically.
- **A sign-in page in front of Talon** (Cloudflare Access, Authentik, Authelia…): the app
  shows that page when it is needed and keeps the sign-in until your provider ends it.
  Automatic backups pause when it ends, until you open the app and sign in again; to avoid
  this, lengthen the session time with your provider, or add an app token from your provider
  under **Settings → Advanced → Sign-in tokens** (one per provider, with the headers it names).
  Nothing in the app is tied to one provider.
- Some services accept at most **100 MB per upload** (e.g. Cloudflare's free plan), so very large videos
  only back up at home, over the NAS's own address: add it under **Settings → Home & away**.
