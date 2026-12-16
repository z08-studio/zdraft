# zDraft

A free, open-source writing app for macOS. Keep drafts, prompts and replies together, search your archive, and polish or translate text with your own AI provider.

**[Download for Mac](https://zdraft.app/download)** · [Website](https://zdraft.app) · [Release notes](https://zdraft.app/release-notes) · [Help](https://zdraft.app/help)

![Draft sessions and an editable bilingual message in zDraft](Design/workspace.png)

## Write on your Mac

- Organize messages into sessions. Press **⌘K** to search or **⌘D** to flag a to-do.
- Recover earlier edits from snapshots and find archived messages offline.
- Review suggested corrections before applying a rewrite. Translate with **⌘T** and compare alternative versions below the original.

## Get started

Install the signed app on macOS 14 or later, on Apple silicon or Intel. No sign-in or activation is required.

For optional AI tools, open **Settings → AI Providers**. Add OpenAI, Claude, Gemini, DeepSeek or an OpenAI-compatible endpoint, enter your API key and choose a model. Upgrading from an earlier release? Choose **Import** to reuse a connection on this Mac.

Your provider may charge for requests. Polish can send related excerpts from your writing history. [See what leaves your Mac](PRIVACY.md).

## Build from source

With Xcode and Swift 6 or later installed, run the following commands.

```sh
git clone https://github.com/z08-studio/zdraft.git
cd zdraft
swift run zdraft
```

See [Contributing](CONTRIBUTING.md) for tests and a signed development app, and [Security](SECURITY.md) for private reports.

[MIT License](LICENSE) · [Third-party notices](NOTICE.md)
