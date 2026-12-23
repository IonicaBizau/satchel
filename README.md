# Satchel

A native macOS app (Swift, SwiftUI) for backing up iPhones and iPads and looking through backups and connected devices.

![Backup overview](docs/backup.png)

## Build

    brew install libimobiledevice
    ./scripts/build-app.sh      # makes build/Satchel.app, self-contained
    ./scripts/check.sh          # runs all checks
    .build/debug/satchel-check probe   # sizes and counts from a connected device
    ./scripts/screens.sh OUT    # pictures of every screen, sample data only

Xcode isn't needed; the Command Line Tools are enough. `@Local` in the code is SwiftUI's `@State` (see `Theme.swift`).

## Features

![WhatsApp chats in a backup, sample data](docs/whatsapp.png)

- Full, incremental, encrypted and Wi-Fi backups; snapshots; daily or weekly schedule from the menu bar; restore, also to another device; single-app restore (experimental)
- Messages and WhatsApp: photos, voice messages, documents, starred, statistics, search, go to date, export with media
- Photos (HEIC to JPEG on export), contacts, calls, voicemail, voice memos, notes, Safari, calendar, files
- One search over a whole backup, ignoring accents
- Backup check, also after every backup: all files there in full, main databases sound
- Largest files, comparison of two backups, check for known spyware
- Devices: wallpaper and home screen, live screen with screenshots and recording (cable), music export, adding songs to player apps, apps, files, console

## Layout

- `SatchelCore`: backup format, decryption, data parsers, exporters, sample backup
- `SatchelDevice`: USB and Wi-Fi devices through libimobiledevice, backup and restore
- `Satchel`: the interface
- `satchel-check`: checks, run as a plain program

## Notes

- Backups go to `~/Library/Application Support/Satchel/Backups` unless changed in Settings.
- Seeing Finder's backups needs Full Disk Access.
- Backups are never modified while browsing. Decrypted copies live in a private temporary folder, removed on quit.
- The bundled `idevicebackup2` is GPL and the libimobiledevice libraries are LGPL; keep that in mind before distributing the app.
