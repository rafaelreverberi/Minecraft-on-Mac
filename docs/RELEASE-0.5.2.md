# Minecraft on Mac 0.5.2

- **Verified versions.** Minecraft Dungeons II **1.2.2.0** and Minecraft: Bedrock **1.26.7003.0** are the recommended downloads. Both were installed and played successfully by the project owner. Each download uses a pinned Microsoft package revision and SHA-256. Matching installations already on disk are recognised.
- **Microsoft sign-in.** One account in **Settings → Microsoft Account** serves both games. The launcher restores the saved session from macOS Keychain. A failed update check keeps the account connected. The Xbox profile lookup is optional and Xbox package authorisation can retry the affected delegation-ticket format.
- **Bedrock installation.** The installer now correctly handles the executable when it is already unencrypted inside a verified Microsoft package. This fixes the extraction failure reproduced with Bedrock 1.26.7003.0.
- **Discord and artwork.** The launcher has a new app icon. Enable **Settings → Discord Rich Presence** to share the game you start from the launcher. The panel shows a preview for both games. Each card uses the official game cover and includes a download link. The launcher supplies the project’s Discord Application IDs.

## Install

Download the Apple silicon DMG, open it and drag the app to Applications. For upgrades, quit the game and launcher first, then replace the app. The launcher continues to use your existing library and CrossOver environments. The app ZIP is also available.

This is an ad-hoc-signed, unnotarized preview for macOS 14 or later. CrossOver and a Microsoft account with the game licence are required. Bedrock uses CrossOver 26.3.x with D3DMetal. See the [installation guide](https://github.com/rafaelreverberi/Minecraft-on-Mac/blob/v0.5.2/docs/INSTALL.md) and [changelog](https://github.com/rafaelreverberi/Minecraft-on-Mac/blob/v0.5.2/CHANGELOG.md).

The downloads include the app, corresponding source and SHA-256 checksums. Minecraft on Mac is an independent launcher.
