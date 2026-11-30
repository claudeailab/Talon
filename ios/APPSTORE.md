# Publishing Talon on the App Store

GitHub builds, signs and uploads the app; no Mac is needed. You do the Apple account
steps once, in a browser. Then each upload is one click.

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

Every change to the app (ios/) is uploaded by itself after Apple's validation passes. To upload by hand:

<https://github.com/claudeailab/Talon/actions/workflows/ci.yml> → **Run workflow** → tick
**Upload the iPhone app to App Store Connect** → **Run workflow**. About 10 minutes.
The build appears in App Store Connect → **TestFlight** 5–30 minutes later (first time:
answer the export compliance question: the app uses only standard HTTPS, so **None of
the algorithms mentioned above**; it is already declared in the app).

You can install it on your iPhone straight away with **TestFlight** (internal testing),
no sideloading.

## 5. The store page

App Store Connect → your app → **iOS App 1.0**:

**Subtitle** (30 characters): `Your home NAS, from anywhere`

**Promotional text**: `Browse your Talon NAS from anywhere and back up your camera roll automatically.`

**Description**:

```
Talon is the companion app for Talon, the free, open-source NAS software for Raspberry Pi and Linux computers.

• Browse the shared folders on your NAS, with picture previews
• Open, preview and share files: photos, videos, PDFs, documents
• Upload files and photos, create folders
• Search your files by name
• Back up your camera roll to a folder on your NAS, sorted by year and month, with the original files and dates
• Automatic backup in the background
• Recently deleted: restore files you deleted, for 30 days
• Works at home and away, also through Cloudflare Tunnel and Cloudflare Access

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

**Screenshots**: iPhone 6.9" (1320 × 2868) or 6.5" (1284 × 2778), 3 to 10 of them. Take
screenshots on your iPhone (Files, a folder with picture previews, Photos backup,
Recently deleted) and send them to Claude: they will be resized to the size Apple wants.

## Subscription (Talon Pro)

Group **Talon Pro**, subscription **Talon Pro Monthly**, product ID `io.github.claudeailab.talon.pro.monthly`, 1 month, 0.99 USD. It unlocks photo backup in the app (Photos tab). Its **Review Information** needs a screenshot of the Talon Pro screen (Photos tab of a TestFlight build). Submit it together with the first app version. The sideloaded build has Talon Pro unlocked (no App Store there).

## 6. Review access (important)

Apple's reviewers must be able to sign in, or the app is rejected. Make an account on
your NAS just for them:

1. Talon → **Users & Groups** → **Add user**: `appreview`, a strong password.
2. **Shared Folders** → **New share** `Review`, give `appreview` **Read & write**; put a
   few sample photos and a PDF in it.
3. Make sure the NAS is reachable from the internet (your Cloudflare Tunnel address)
   and **WebDAV** is on. If the address is behind Cloudflare Access, add a bypass for
   `/dav` or the reviewers cannot sign in.

In App Store Connect → **App Review Information**: sign-in required → user name
`appreview` and its password, and in **Notes**:

```
Talon is a companion app for a self-hosted NAS (open source: https://github.com/claudeailab/Talon). It needs the address of a Talon server; please use:

Server: https://<your Cloudflare address>
User: appreview / Password: (above)

On first launch enter the server address, then the user name and password. Files tab: browse, preview, upload, search, delete and restore from Recently deleted (bin button). Photos tab: choose the folder "Review" and tap Back up now.

NSAllowsArbitraryLoads is set because users connect to their own NAS on their home network, which often has a self-signed certificate; the app shows its SHA-256 fingerprint and only accepts it after the user confirms.
```

Contact information: your name, email and phone (only Apple sees them).

## 7. Submit

Pick the build under **Build**, **Save**, **Add for Review** → **Submit**. Review usually
takes 1–3 days. If Apple asks something, the answer is in App Store Connect →
**App Review** (you also get an email).
