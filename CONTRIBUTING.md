# Contributing to zDraft

Issues and pull requests are welcome. For a bug, include your macOS version, app version, steps and a minimal example using invented text. Discuss large changes first. Use [private reporting](SECURITY.md) for security issues.

## Local development

Use macOS 14 or later and Xcode with a Swift 6 toolchain. Swift Package Manager resolves the pinned Sparkle dependency. The Mac client runs independently. Writing and search work without provider credentials.

- Run `swift run zdraft` for a development build, or `make dev-app` for an app bundle.
- For local signing, run `make configure-dev-signing` once with an Apple Development certificate. Without one, `make setup-dev-signing` creates a local self-signed development identity. Then run `make open-dev`.
- The development build uses a separate bundle identifier and the `zdraft Dev` data directory. Use synthetic data when testing imports, privacy controls and upgrades.
- Run `make test` and `swift build -c release`. Keep ordinary tests offline after dependency resolution. Leave live model tests disabled. Run `make verify-logo-assets` for artwork changes.

Keep changes focused and include regression tests. Never commit keys, signing credentials, private drafts, databases or generated bundles. Run checks locally. Hosted jobs are disabled.

See [packaging](Packaging/README.md) for distribution and fork settings.
