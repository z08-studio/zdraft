# Privacy

zDraft runs on your Mac without sign-in. Writing, search, archives, snapshots, vocabulary and activity work locally. No keystrokes or drafts are sent to zDraft for processing.

## Local storage

The app stores settings and vocabulary in `config.json` and drafts, history, recovery snapshots and writing statistics in `local-data.sqlite` under `~/Library/Application Support/zdraft`. Development builds use `zdraft Dev`. Older installations may retain attachments, writing memory or legacy files. Settings → Privacy & data lets you reset activity, clear old memory or delete snapshots independently. Keep private backups.

Provider connections, including API keys, are stored in `AI Providers/local.json` with user-only file permissions. These files and the database are not encrypted by the app. Other software running as you may read them.

When upgrading, choose **Import** under Settings → AI Providers to copy a previous set of connections. Nothing is sent during import. Remove a connection to delete its current entry. Earlier files are kept separately, including when you remove an imported connection. Old sign-in credentials are no longer used. Revoke a provider key with the provider if it should no longer work.

## Manual exports

**Settings → Privacy & data → Export Data** writes one unencrypted `.zdraft` file to the location you choose. It is a ZIP archive containing `workspace.json` with a format version, export date, sessions, messages, archive history, recovery snapshots, writing activity, preferences, shortcuts and vocabulary. Keep it private. Anyone who can read the file can read your writing, including earlier edits. The uncompressed data limit is 512 MiB.

**Import Data** checks the file locally and asks before replacing those records. There is no merge, automatic backup or undo. AI provider files, window positions, caches and retired data such as old writing memory or legacy attachments stay on their original Mac. Exporting and importing make no AI requests.

## AI requests

The app connects directly to the provider you select, authenticating with your key. Your provider’s pricing and retention policies apply. Testing sends a short sample. Canceling may not prevent a provider from processing a request already sent.

- **Polish** checks meaning and punctuation, then rewrites the draft. Both requests can include preferences and matching vocabulary. The first may include earlier edits, likely spellings and related archive excerpts. The second may include your corrections and up to two examples from your archive. Canceling during review stops the second request.
- **Translate** sends the current text and target language. An alternative translation can also include the opening of the previous model response. Your edits to the translation stay local.

## Updates

Official builds use Sparkle to check for signed updates on zdraft.app daily. The server receives normal connection details and app and updater versions. Update requests exclude drafts and API keys. Change automatic checks and downloads in Settings → About. Development builds check the website only when you ask.
