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

## Move to another Mac

1. On the original Mac, open **Settings → Privacy & data → Export Data**. Save the `.zdraft` file somewhere private and transfer it to the new Mac.
2. On the new Mac, choose **Import Data** in the same settings. Check the export date and message counts. Choose **Import & Replace** to open the imported workspace.

Import permanently replaces the destination’s drafts, archive, recovery snapshots, activity, vocabulary, preferences and shortcuts. To keep that Mac’s existing work, export it separately first. zDraft makes no automatic copy. Exports are unencrypted and exclude AI connections and API keys. Set up your provider separately on a new Mac.

## Build from source

With Xcode and Swift 6 or later installed, run the following commands.

```sh
git clone https://github.com/z08-studio/zdraft.git
cd zdraft
swift run zdraft
```

See [Contributing](CONTRIBUTING.md) for tests and a signed development app, and [Security](SECURITY.md) for private reports.

[MIT License](LICENSE) · [Third-party notices](NOTICE.md)
