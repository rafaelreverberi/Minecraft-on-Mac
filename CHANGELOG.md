# Changelog

## 0.5.2 — 2026-12-13

- Set Dungeons II 1.2.2.0 and Bedrock 1.26.7003.0 as the verified defaults. Pin the exact Microsoft package revisions and SHA-256 checksums, and recognise matching installations already on disk.
- Use one Microsoft sign-in for both games in Settings. Restore it from macOS Keychain and retain the connected state when an update check fails.
- Keep the optional Xbox profile lookup from interrupting sign-in and retry a rejected compact JWE ticket during Xbox authorisation. Show a more specific error when package metadata is unavailable.
- Fix Bedrock extraction when the executable is already in an unencrypted package region. Continue verifying the Microsoft licence and package before extraction.
- Replace the launcher icon in the app, Finder and Dock.
- Add optional Discord Rich Presence with a preview, official game covers, session time and a link to the launcher downloads. The app manages the Discord Application IDs.

## 0.4.0 — 2026-10-18

- Promote user-tested Dungeons II 1.1.2.0 to the latest tested, pinned release while retaining the 1.1.1.0 profile.
- Offer tested game upgrades when the new launcher opens, with reuse of installed copies and an explicit Later option.
- Reorganize version selection/downloads for both Dungeons and Bedrock; separate Advanced maintenance.
- Support explicitly requested untested versions in separate owned environments.
- Verify Microsoft retail signatures and complete signed hash trees for unknown packages; fix legacy-CDN download rejection.
- Mitigate Advanced split-view layout crashes and add hosted layout coverage (exact macOS 27.2 confirmation pending).
- Add GitHub error-report links, safe error codes and AI-assisted development disclosure.
- Ship Apple silicon app ZIP and drag-to-Applications DMG, source and checksums. See [full release notes](docs/RELEASE-0.4.0.md).

## 0.3.1 — 2026-10-02

Restore Bedrock WinRT registrations after CrossOver updates to fix startup status 99. Add an API regression probe and verified helper reuse. [Release notes](docs/RELEASE-0.3.1.md).

## 0.3.0 — 2026-10-02

Native per-game launcher redesign, artwork, guarded game termination and packaged runtime provenance. [Release notes](docs/RELEASE-0.3.0.md).

## 0.2.1 — 2026-10-02

Managed Dungeons installation, native account/download helper and reversible version lifecycle.
