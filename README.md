<p align="center">
  <img src="docs/icon.png" width="112" alt="Satchel icon">
</p>

<h1 align="center">Satchel</h1>

<p align="center">
  <b>Back up your iPhone or iPad to your Mac, and look inside:<br>
  messages, WhatsApp, photos, notes, calls, files and more.</b>
</p>

<p align="center">Native macOS app in Swift. No account, no cloud.</p>

![Overview of a backup, with sample data](docs/backup.png)

> [!WARNING]
> This is an early version. Reading a phone's wallpaper, home screen, apps and photos was tried on a real iPhone. **A complete backup, restoring, changing backup encryption and copying files to a phone have only been tested with sample data.** Restoring overwrites what is on the device, so don't use it on a phone you can't afford to lose data from, and keep another backup.

## Download

Get `Satchel-…-arm64.zip` from [Releases](https://github.com/IonicaBizau/satchel/releases), unzip it and move Satchel to Applications. It needs **macOS 27.2 or later on Apple silicon**.

The app isn't signed with an Apple developer certificate, so macOS blocks it the first time. After trying to open it, go to System Settings > Privacy & Security and click **Open Anyway**.

No device at hand? File > Explore Sample Backup shows everything with made-up data.

## Features

![WhatsApp chats in a backup, sample data](docs/whatsapp.png)

- **Backups:** full, incremental, encrypted, over cable or Wi-Fi; snapshots; daily or weekly schedule from the menu bar; a check after every backup that all files are there in full and the main databases are sound
- **Restore:** whole backups, also to another device; a single app's data (experimental)
- **Messages and WhatsApp:** photos, voice messages, documents, starred messages, statistics, go to date, export with media
- **Everything else in a backup:** photos (HEIC to JPEG on export), contacts, calls, voicemail, voice memos, notes, Safari, calendar, files
- **One search** over a whole backup, ignoring accents
- **Tools:** largest files, comparison of two backups, check for traces of known spyware
- **Connected devices:** wallpaper and home screen, live screen with screenshots and recording (cable), photos, apps, files, crash reports, console, music export, adding songs to player apps, ringtone maker

![A connected device, sample data](docs/device.png)

## Good to know

- iOS only gives access to messages and WhatsApp through a backup, and asks for the passcode on the device each time one starts.
- Backups go to `~/Library/Application Support/Satchel/Backups` unless you choose another folder in Settings. Seeing the backups Finder made needs Full Disk Access.
- Backups are never modified while browsing. Decrypted copies live in a private temporary folder, removed on quit.
- Satchel goes online only for the spyware check, to download public lists of known traces. Your data isn't sent anywhere.

## Build

    brew install libimobiledevice
    ./scripts/build-app.sh      # makes build/Satchel.app, self-contained
    ./scripts/check.sh          # runs all checks
    .build/debug/satchel-check probe   # sizes and counts from a connected device
    ./scripts/screens.sh OUT    # pictures of every screen, sample data only
    ./scripts/release.sh 0.1.0  # files for a release

Xcode isn't needed; the Command Line Tools are enough. `@Local` in the code is SwiftUI's `@State` (see `Theme.swift`).

- `SatchelCore`: backup format, decryption, data parsers, exporters, sample backup
- `SatchelDevice`: USB and Wi-Fi devices through libimobiledevice, backup and restore
- `Satchel`: the interface
- `satchel-check`: checks, run as a plain program

## Licence

Satchel's own code is under the [MIT licence](LICENSE).

The app also contains [libimobiledevice](https://libimobiledevice.org) with its backup program `idevicebackup2`, libplist, libusbmuxd and libimobiledevice-glue (GPL and LGPL), and OpenSSL (Apache 2.0). Their licences are in the app under `Contents/Resources/Licenses`, and their source code is attached to every release.

Satchel isn't affiliated with Apple or WhatsApp. iPhone, iPad and macOS are trademarks of Apple Inc.
