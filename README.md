<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/banner-dark.svg">
  <img src="docs/banner-light.svg" width="100%" alt="Talon: Turn any Debian or Ubuntu computer into a NAS, with a modern web interface, software RAID, shared folders and users.">
</picture>

---

**Talon is self-hosted NAS software for Debian, Ubuntu and Raspberry Pi OS.** It turns a PC, mini-PC or Raspberry Pi into a home NAS that you manage from your browser.

RAID, shared folders, users, OneDrive backup and alerts. One command installs it; updates install from the web interface.

[![Dashboard](docs/screenshots/dashboard.png)](https://claudeailab.github.io/Talon/screenshots.html#dashboard)

> [!WARNING]
> **Use at your own risk.** Talon is free software, provided as is, without any warranty. The authors are not responsible for any data loss.
>
> **Always keep a backup** of your important files on another device or in the cloud. **RAID is not a backup:** it keeps the NAS running when a disk fails, but it does not protect against deleted files, ransomware, theft, fire or a failed NAS.

> [!TIP]
> 💜 **Made with love**
>
> 🤖 Every line of Talon was written by AI, 🧑‍💻 guided, reviewed and tested with great love and care by a systems engineer with 🏗️ **more than 25 years** of infrastructure experience. 🔍 The code is open: you are welcome to inspect it, [raise an issue](https://github.com/claudeailab/Talon/issues) or [open a pull request](https://github.com/claudeailab/Talon/pulls).

## Getting started

Talon runs on **your own computer**: a PC, mini-PC or Raspberry Pi becomes your NAS. You manage it from your browser.

### 1. Install Talon on the computer that will be your NAS

```bash
curl -fsSL https://raw.githubusercontent.com/claudeailab/Talon/main/install.sh | bash
```

### 2. Open Talon in your browser

```text
https://<nas-ip>/
```

Sign in, then create your storage (RAID, volumes), shared folders and users. The built-in guide walks you through each step ([read it online](https://claudeailab.github.io/Talon/docs.html)).

### 3. Optional: add your iPhone

Turn on **Services → WebDAV** in Talon, install the [iPhone app](#iphone-app) and sign in.

## Support

<div align="center">

| Supported OS | Architectures |
|---|---|
| Debian 12 (bookworm), 13 (trixie) | amd64, arm64 |
| Ubuntu Server 22.04, 24.04, 26.04 LTS | amd64, arm64 |
| Raspberry Pi OS 64-bit (bookworm, trixie) — Pi 3/4/5 | arm64 |

</div>

## Features

<div align="center">

| Disks | Layouts offered |
|---|---|
| 1 | Single disk |
| 2 | RAID 0, RAID 1 |
| 3 | RAID 0, RAID 1, RAID 5 |
| 4+ | RAID 0, RAID 1, RAID 5, RAID 6, RAID 10 |

</div>

- **Dashboard:** live stats, graphs and storage health
- **Disks:** S.M.A.R.T. health, temperatures and self-tests
- **RAID:** levels 0, 1, 5, 6 and 10 with hot spares
- **RAID expansion:** add disks to grow an array
- **Volumes:** ext4 or XFS, several on one array
- **Backup:** to a USB or internal disk, with versions
- **Browser:** files on volumes, USB disks and OneDrive
- **Recycle bin:** deleted files kept for 30 days
- **OneDrive:** backup or two-way sync
- **Shared Folders:** SMB, NFS and Time Machine
- **Folder permissions:** per user and group
- **WebDAV:** shared folders over HTTPS
- **Users & Groups:** for shares and the web interface
- **Entra ID:** sign in with Microsoft
- **Discovery:** Windows Network and macOS Finder
- **Activity:** one searchable log
- **Usage history:** a year of graphs
- **Updates:** Talon and the OS, optionally automatic
- **Changelog:** what changed in each version
- **Antivirus:** ClamAV scans with quarantine
- **Network:** DHCP or static IP
- **HTTPS:** on by default, http:// redirects
- **Scheduled:** scripts on a schedule
- **Notifications:** email alerts with thresholds
- **SD cards:** fewer writes to flash system disks
- **Mobile:** phones, tablets, light and dark mode
- **[iPhone app](#iphone-app):** files and camera roll backup
- **Documentation:** built-in searchable guide

## Screenshots

Click a screenshot to open the [gallery](https://claudeailab.github.io/Talon/screenshots.html). More on the [website](https://claudeailab.github.io/Talon/).

<table>
  <tr>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#volumes"><img src="docs/screenshots/volumes.png" alt="Volumes on RAID or single disks"></a><br><sub>Volumes on RAID or single disks</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#raid-wizard"><img src="docs/screenshots/raid-wizard.png" alt="RAID wizard"></a><br><sub>RAID wizard</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#files"><img src="docs/screenshots/files.png" alt="Browser with picture previews"></a><br><sub>Browser with picture previews</sub></td>
  </tr>
  <tr>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#recycle-bin"><img src="docs/screenshots/recycle-bin.png" alt="Recycle bin"></a><br><sub>Recycle bin</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#backup"><img src="docs/screenshots/backup.png" alt="Backup to a USB or internal disk"></a><br><sub>Backup to a USB or internal disk</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#onedrive"><img src="docs/screenshots/onedrive.png" alt="OneDrive backup and sync"></a><br><sub>OneDrive backup and sync</sub></td>
  </tr>
</table>

<details>
<summary><b>More screenshots</b> (11)</summary>
<br>

<table>
  <tr>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#onedrive-wizard"><img src="docs/screenshots/onedrive-wizard.png" alt="OneDrive task wizard"></a><br><sub>OneDrive task wizard</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#new-share"><img src="docs/screenshots/new-share.png" alt="New shared folder wizard"></a><br><sub>New shared folder wizard</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#users"><img src="docs/screenshots/users.png" alt="Users &amp; Groups"></a><br><sub>Users &amp; Groups</sub></td>
  </tr>
  <tr>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#services"><img src="docs/screenshots/services.png" alt="Services"></a><br><sub>Services</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#antivirus"><img src="docs/screenshots/antivirus.png" alt="Antivirus"></a><br><sub>Antivirus</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#updates"><img src="docs/screenshots/updates.png" alt="Updates"></a><br><sub>Updates</sub></td>
  </tr>
  <tr>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#activity"><img src="docs/screenshots/activity.png" alt="Activity log"></a><br><sub>Activity log</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#scheduled"><img src="docs/screenshots/scheduled.png" alt="Scheduled scripts"></a><br><sub>Scheduled scripts</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#notifications"><img src="docs/screenshots/notifications.png" alt="Thresholds"></a><br><sub>Thresholds</sub></td>
  </tr>
  <tr>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#documentation"><img src="docs/screenshots/documentation.png" alt="Built-in documentation"></a><br><sub>Built-in documentation</sub></td>
    <td width="33%" align="center"><a href="https://claudeailab.github.io/Talon/screenshots.html#dashboard-dark"><img src="docs/screenshots/dashboard-dark.png" alt="Dark mode"></a><br><sub>Dark mode</sub></td>
    <td width="33%"></td>
  </tr>
</table>

</details>

## iPhone app

> [!NOTE]
> The iPhone app is a companion for a Talon NAS. It needs a computer running Talon (see [Getting started](#getting-started)).

**Talon NAS** for iPhone: Browse, preview, search, upload your files from anywhere, and restore deleted files, all for free! **Talon Pro** adds automatic camera roll backup, from your iPhone to your NAS.

<p align="center">
  <a href="https://apps.apple.com/app/id6840921489"><img src="docs/app-store-badge.svg" height="44" alt="Download on the App Store"></a>
</p>

<p align="center">
  <a href="https://claudeailab.github.io/Talon/screenshots.html#iphone-files"><img src="docs/screenshots/iphone-files.png" width="180" alt="Files"></a>&nbsp;
  <a href="https://claudeailab.github.io/Talon/screenshots.html#iphone-photos"><img src="docs/screenshots/iphone-photos.png" width="180" alt="Photo backup"></a>&nbsp;
  <a href="https://claudeailab.github.io/Talon/screenshots.html#iphone-deleted"><img src="docs/screenshots/iphone-deleted.png" width="180" alt="Recently deleted"></a>
</p>

## Updates

Updates are detected automatically and installed from the web interface.

## Uninstall

```bash
/opt/talon/uninstall.sh
```

Add `--purge` to also remove the settings. Your data is never touched.
