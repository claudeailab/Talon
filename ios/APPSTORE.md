# Publishing Talon on the App Store

**Status:** Talon NAS 1.0 is live since 2 December 2026: <https://apps.apple.com/app/id6840921489> (app ID 6840921489).

GitHub builds, signs and uploads the app; no Mac is needed. You do the Apple account
steps once, in a browser. Nothing is sent to Apple unless the owner asks for it.

## 1. Join the Apple Developer Program (once)

- Go to <https://developer.apple.com/programs/enroll/> (or use the **Apple Developer**
  app on your iPhone, which is quickest). Sign in with your Apple ID (two-factor on).
- Enrol as an **Individual** (your own name shows as the seller) or as an
  **Organization** (needs a D-U-N-S number). 99 USD per year.
- Approval usually takes a day or two. You get an email.
- Your **Team ID** (10 characters) is under <https://developer.apple.com/account> →
  **Membership details**.

## 2. Create the app in App Store Connect (once)

<https://appstoreconnect.apple.com> → **Apps** → **+** → **New App**:

| Field | Value |
| --- | --- |
| Platforms | iOS |
| Name | **Talon NAS** (the name must be unique on the App Store; "Talon" alone is likely taken) |
| Primary language | English (U.K.) or English (U.S.) |
| Bundle ID | Register it first: <https://developer.apple.com/account/resources/identifiers/add/bundleId> → App IDs → App → Explicit: `io.github.claudeailab.talon`, description "Talon". Then pick it here. |
| SKU | `talon-ios` |
| User access | Full access |

## 3. Create an API key for GitHub (once)

App Store Connect → **Users and Access** → **Integrations** → **App Store Connect API** →
**Team Keys** → **+**:

- Name: `GitHub`, Access: **Admin** (needed so GitHub can create the signing
  certificate and profile by itself).
- Download the `.p8` file (only possible once). Note the **Key ID** and the **Issuer ID**
  shown at the top of the page.

Add four secrets on GitHub: <https://github.com/claudeailab/Talon/settings/secrets/actions>
→ **New repository secret**:

| Secret | Value |
| --- | --- |
| `ASC_KEY_ID` | the Key ID |
| `ASC_ISSUER_ID` | the Issuer ID |
| `ASC_KEY` | the whole content of the `.p8` file (open it with Notepad, copy everything) |
| `APPLE_TEAM_ID` | your Team ID |

## 4. Upload a build (each time)

Nothing is uploaded by itself: a push to ios/ only builds the sideloaded IPA. Only when the owner says so, start the upload:

<https://github.com/claudeailab/Talon/actions/workflows/ci.yml> → **Run workflow** → tick
**Upload the iPhone app to App Store Connect** → **Run workflow**. The run does the rest:

1. **appstore-check** (Linux, before the Mac starts) asks Apple which version it still takes.
   If the version in `ios/project.yml` is already approved, in review or live, it uses the next
   one (1.5 → 1.6) and raises `ios/project.yml` after the upload. No version bump by hand.
2. **appstore** (Mac, about 10 minutes) builds, signs, has Apple check and uploads the app.
3. **appstore-finish** (Linux) waits until Apple has processed the build (5–30 minutes), gives it
   the text of `ios/WHATS_NEW.md` as TestFlight's "What to Test", and gets the App Store version
   ready: creates it (or renames the one being prepared), sets **What's New** from the same file
   and picks the build.

After every upload **appstore-clean** revokes the signing certificates the run added (their keys are
gone with GitHub's Mac; apps on the App Store and in TestFlight are not affected).

Submitting for review: only after the owner said yes to that exact version and build. Then **Run workflow** →
**Submit for Apple's review** → `1.5 304` (version, build). It refuses when the version has another build.
Or by hand: App Store Connect → Talon NAS → the new iOS version →
check it → **Add for Review** → **Submit for Review**. The run's summary says what was done.
If Apple refused a step (for example a version is still waiting for review), the summary says so
and that step is done by hand. Keep `ios/WHATS_NEW.md` up to date with each app change.

For a build already uploaded: **Run workflow** → type its build number in **Only get the App Store
version ready with a build already uploaded** (box unticked). Nothing is uploaded; step 3 runs for that build.

You can install it on your iPhone straight away with **TestFlight** (internal testing),
no sideloading.

The app contains the Share extension ("Save to Talon", bundle ID `io.github.claudeailab.talon.share`).
The upload registers that App ID by itself (automatic signing with the API key). The app and the
extension share the sign-in through a keychain group (`TEAMID.io.github.claudeailab.talon.shared`),
which every provisioning profile allows: nothing to set up on the developer site. The upload
checks that both kept the group before anything is sent.

It also contains the Files extension (Talon under Locations in the Files app, bundle ID
`io.github.claudeailab.talon.files`). The Files app requires an **App Group** shared by the app
and that extension, `group.io.github.claudeailab.talon`. The API key cannot set that up, so it is
done once on developer.apple.com → Certificates, Identifiers & Profiles:
1. Identifiers → **+** → App Groups → description `Talon`, identifier `group.io.github.claudeailab.talon`.
2. Identifiers → `io.github.claudeailab.talon` → tick **App Groups** → Configure → the group → Save.
3. Identifiers → **+** → App IDs → App → description `Talon Files`, explicit bundle ID
   `io.github.claudeailab.talon.files` → tick **App Groups** → Continue → Register; then open it →
   App Groups → Configure → the group → Save.

## 5. The store page

App Store Connect → your app → **iOS App 1.0**:

**Subtitle** (30 characters): `Your home NAS, from anywhere`

**Promotional text**: `Browse your Talon NAS from anywhere and back up your camera roll automatically.`

**Description**:

```
Talon is the companion app for Talon, the free, open-source NAS software for Raspberry Pi and Linux computers.

• Browse the shared folders on your NAS, with picture previews
• Open, preview and share files: photos, videos, PDFs, documents
• Upload files and photos with their original names and dates, create folders
• Rename, move, copy, share and save to Photos, also several at once
• Videos play straight from your NAS
• Search your files by name
• Back up your camera roll to a folder on your NAS, sorted by year and month, with the original files and dates
• Automatic backup in the background, with Live Photos and edits if you like
• Recently deleted: restore files you deleted, for 30 days
• Works at home and away, also behind tunnels and sign-in pages, and switches between your home and internet address by itself

Your files go straight between your iPhone and your own NAS over HTTPS. No account with us, no cloud, no tracking.

Talon is free. Browsing, opening, sharing and uploading your files cost nothing. The only paid feature is Talon Pro: automatic camera roll backup of your photos and videos to your NAS, a monthly subscription that renews automatically until you cancel it in your Apple ID settings.

Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
Privacy Policy: https://claudeailab.github.io/Talon/privacy.html

Requires a computer running Talon with WebDAV turned on (Services → WebDAV). Get Talon free at https://claudeailab.github.io/Talon/
```

**Keywords** (100 characters): `nas,raspberry pi,webdav,file manager,photo backup,home server,self-hosted,files,backup,camera roll`

**Support URL**: `https://github.com/claudeailab/Talon/issues`
**Marketing URL**: `https://claudeailab.github.io/Talon/`
**Privacy Policy URL**: `https://claudeailab.github.io/Talon/privacy.html`
**Category**: Utilities (secondary: Productivity) · **Copyright**: `2026 <your name>`
**Age rating**: answer **None** to everything → 4+
**Price**: Free

**App Privacy** (left menu): **Data Not Collected**. The app talks only to the user's
own NAS.

**Screenshots**: Apple requires the **iPhone 6.3"** size (1206 × 2622 or 1179 × 2556, no
transparency); 6.9" and 6.5" are optional. 3 to 10 of them. Take screenshots on your iPhone
(Files, a folder with picture previews, Photos backup, Recently deleted) and send them to
Claude: they will be resized to the size Apple wants. The 1.0 set is in
`docs/screenshots/iphone-*.png` (half size).

## Subscription (Talon Pro)

Group **Talon Pro**, subscription **Talon Pro Monthly**, product ID `io.github.claudeailab.talon.pro.monthly`, 1 month, 0.99 USD. It unlocks photo backup in the app (Photos tab). Its **Review Information** needs a screenshot of the Talon Pro screen (Photos tab of a TestFlight build). The first subscription is reviewed together with an app version: on its page click **Add for Review**, also add the **Talon Pro** group, then add the app version to the same draft submission (done for 1.0). The sideloaded build has Talon Pro unlocked (no App Store there).

## 6. Review access (important)

Apple's reviewers must be able to sign in, or the app is rejected. Make an account on
your NAS just for them:

1. Talon → **Users & Groups** → **Add user**: `appreview`, a strong password.
2. **Shared Folders** → **New share** `Review`, give `appreview` **Read & write**; put a
   few sample photos and a PDF in it.
3. Make sure the NAS is reachable from the internet (your tunnel address) and **WebDAV**
   is on. If the address is behind a sign-in page (e.g. Cloudflare Access), let `/dav`
   through without it, or the reviewers cannot sign in.

In App Store Connect → the version page → **App Review Information**: sign-in required →
user name `appreview` and its password. Apple asked for 1.0 (guideline 2.1, information
needed) for a **screen recording** on a real iPhone that starts at app launch and shows the
sign-in, the files and Talon Pro; attach it under **Attachment** and link it in **Notes**:

```
1. SCREEN RECORDING (iPhone, latest iOS; starts at app launch, shows sign-in, files and the paid Talon Pro feature):
<link to a screen recording, also attached under Attachment>

2. PURPOSE AND AUDIENCE
Talon NAS is the iPhone companion for Talon, free open-source NAS software (https://github.com/claudeailab/Talon) that people install on their own Raspberry Pi or Linux computer at home. It is for people who keep their files and photos on their own home server instead of a cloud service. The app lets them browse, open, share, upload, search and restore their files from anywhere, and back up their camera roll to their own NAS (Talon Pro).

3. HOW TO TEST
Server: https://<your NAS address>
User: appreview / Password: (in the sign-in fields above)
- Launch the app, enter the server address, then the user name and password.
- Files tab: open the folder Review (sample image and PDF), open files, search, upload with +, swipe left to delete, open the bin button (Recently deleted) to restore.
- Photos tab: Talon Pro (auto-renewable subscription, 1 month) unlocks camera roll backup. Subscribe with a sandbox account, choose the folder Review, tap Back up now.
Accounts are created by the NAS owner in the Talon web interface; the app has no sign-up, so there is no in-app account creation or deletion. There is no user-generated content shared with other users: each user only sees files on their own NAS.

4. EXTERNAL SERVICES
None of ours. The app only talks to the user's own NAS (WebDAV over HTTPS). Payments use Apple In-App Purchase (StoreKit). No analytics, no ads, no AI services, no third-party login.

5. REGIONS
The app works the same in all regions. It has no AI-generated content and no messaging.

6. REGULATED INDUSTRY / THIRD-PARTY MATERIAL
Not applicable. The app shows only the user's own files.

NSAllowsArbitraryLoads is set because users connect to their own NAS on their home network, which often has a self-signed certificate; the app shows its SHA-256 fingerprint and only accepts it after the user confirms.
```

Contact information: your name, email and phone (only Apple sees them).

## 7. Before the first submission (once)

- **App Information → Content Rights:** No, it does not contain, show or access third-party content.
- **App Privacy → Privacy Policy:** `https://claudeailab.github.io/Talon/privacy.html`.
- **App Compliance** (China mainland): **No** to AI-generated content and **No** to Security Assessment.
- **Business:** Paid Apps agreement, bank account and tax forms **Active**; **DAC7**: no personal services.

## 8. Submit

The submission must hold the app version, and with a first subscription also the
subscription and its group (see above). Then **Submit for Review**: always the owner's own
click. Apple reviews half of all submissions within 24 hours, 90% within 48 hours. Questions
from Apple appear under **App Review** (you also get an email); after changing Notes, use
**Update Review** on the version page and **Resubmit to App Review** on the submission page.

## Next versions

**What's New in 1.3** (draft):

```
• Save to Talon: share photos, videos and files from any app straight to a folder on your NAS
• Talon in the Files app: open, save and delete files on your NAS from any app
• Photos → Background backups shows when Talon last backed up in the background and what it sent
• A backup you start goes on after you leave the app (iOS 26 and later)
• A short tour of Talon the first time you open it
```

**What's New in 1.2** (4000 characters max):

```
• Videos play straight from your NAS, no waiting for the download
• Select several files: share, save to Photos, move, copy or delete them together
• Rename, move and copy files and folders; save pictures and videos to Photos
• Uploaded photos keep their original names and dates
• Same name already there? Choose Keep both, Replace or Skip
• Home & away: add your NAS's second address and Talon picks the right one at home and away
• Photo backup skips files it can't send and goes on; see them under Not backed up
• Leave the app during a backup: iOS finishes it in the background
• Notifications when a background backup is done or needs you
• New options: Backup Live Photos and Backup Edited Versions
• Password changed on the NAS? Enter the new one, no need to sign out
• A Shortcuts button on the Photos tab, and "Backup Photos" shows up in Shortcuts right after installing
```

1. Raise `MARKETING_VERSION` in `ios/project.yml` (e.g. 1.1); the build number comes from CI.
2. Push the change, then (when the owner says so) start the upload (step 4).
3. App Store Connect → **+** next to iOS App → the new version: **What's New**, pick the build,
   **Add for Review** → **Submit for Review** (the owner's click).
