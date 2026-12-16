# Packaging the Mac client

Use [the development build](../CONTRIBUTING.md) for local testing. The production identity shares the official app’s files and update channel. For an independent distribution, use your own bundle identifier, data directory, name, icons, signing keys and update endpoint. Do not ship a fork pointing at the official Sparkle feed.

## Release checklist

1. Set a new stable version in `VERSION`, run `make test` and `swift build -c release` and tag the clean commit as `v<version>`. Build the release from this tag. Use the same signing identity and update key across official upgrades.
2. Compare the public key in `Packaging/Sparkle.plist` with the release key’s public value. Keep private keys outside the repository and web server. Use a local Developer ID Application certificate and a notarytool Keychain profile.
3. Run `make release ARCHS="arm64 x86_64" SIGNING_IDENTITY="Developer ID Application: Example (TEAMID)" NOTARY_PROFILE="example-notary"`. The release target builds the universal bundle, signs it, submits the disk image for notarization, staples it, and signs the final image and feed for Sparkle. An ad hoc archive is for local validation only.
4. Verify both architectures, the stapled ticket and signatures. Run `Scripts/render-homebrew-cask.sh "$(cat VERSION)" "dist/zdraft-$(cat VERSION).dmg"` against the final bytes. Publish the verified DMG, signed feed, checksums and cask.
5. Keep the signed feed at `/downloads/appcast.xml` and serve the exact DMG at both its versioned URL and `/downloads/zdraft.dmg`. Maintain the download version at `/web/config` for older clients. Check a clean install, an upgrade from 0.8.0 or later, and a manual update from an earlier release.
6. Publish the dated release entry on [the website](https://zdraft.app/release-notes) once the release is available. Verify its permanent link and the download.
