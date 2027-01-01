# Engram

An independent, clean-room, open-source Markdown notes app for **macOS, iPhone, iPad, and Linux**, written **100% in Swift** (SwiftUI + AppKit/UIKit + pure TextKit 2 on Apple; native GTK4 / Libadwaita + WebKitGTK 6.0 on Linux).

## Install (macOS)

Engram is distributed as a signed, notarized universal app (`arm64` + `x86_64`) with `engram-cli` through Homebrew:

```sh
brew tap zachfleeman/engram https://github.com/zachfleeman/engram
brew trust zachfleeman/engram
brew install --cask engram
```

To upgrade later: `brew update && brew upgrade engram`.

## Install (Linux)

Prebuilt Linux releases (with the Swift runtime bundled — no Swift toolchain required) are published to [GitHub Releases](https://github.com/zachfleeman/engram/releases) on every `v*` tag for **Arch / Omarchy**, **Ubuntu / Debian**, and **Fedora**.

### Quick Install from GitHub Releases (SHA-256 Verified)

```sh
# User-local install into ~/.local/bin (no sudo required)
curl -fsSL https://raw.githubusercontent.com/zachfleeman/engram/main/Scripts/install-linux-release.sh | bash

# Or install the native system package (.pkg.tar.zst / .deb / .rpm) via sudo
curl -fsSL https://raw.githubusercontent.com/zachfleeman/engram/main/Scripts/install-linux-release.sh | bash -s -- --system
```

Or download directly from [GitHub Releases](https://github.com/zachfleeman/engram/releases):
- **Arch / Omarchy**: `sudo pacman -U ./engram-bin-<version>-1-x86_64.pkg.tar.zst` (or build with the attached `PKGBUILD`)
- **Ubuntu / Debian**: `sudo apt install ./engram_<version>_amd64.deb`
- **Fedora**: `sudo dnf install ./engram-<version>-1.x86_64.rpm`

Runtime dependencies: `gtk4`, `libadwaita`, `webkitgtk-6.0`, `sqlite`, `openssl`, `zlib`, `libcurl`, `libxml2`, and `libsecret`.

### Build from Source (Linux)

Requires Swift 6.0+ and the corresponding `-dev` / `-devel` headers:

```sh
./Scripts/install-linux.sh
```

To build self-contained release packages locally:

```sh
./Scripts/package-linux.sh 0.1.3 --formats tar,arch   # Arch / Omarchy
./Scripts/package-linux.sh 0.1.3 --formats tar,deb    # Ubuntu / Debian
./Scripts/package-linux.sh 0.1.3 --formats tar,rpm    # Fedora
```

## Highlights

- **Universal Apple Native (macOS 15+, iOS/iPadOS 18+)**:
  - **macOS**: 3-pane unified-chrome layout (`⌃1`/`⌃2`/`⌃3`), floating `BIU` formatting bar, detached floating note windows, split editor, Quick Capture, Vim mode, and native macOS Settings.
  - **iPhone & iPad**: Fluid horizontal slide-over dark sidebar + push editor on iPhone, adaptive 3-column layout on iPad, thumb-reachable floating compose button (long-press for New Note, Daily Note, or Canvas), custom themed keyboard formatting bar with Undo/Redo, and right-edge swipe for Note Info / TOC / Backlinks.
- **Pure TextKit 2 Live Markdown Editor**: Canonical Markdown storage with **Hide / Dim / Show Markdown**, reveal-on-touch syntax, clickable checkboxes, multi-level bullets, 5 Callout cards (`NOTE`, `TIP`, `IMPORTANT`, `WARNING`, `CAUTION`), syntax-highlighted code blocks, LaTeX math blocks, Mermaid diagrams, interactive grid tables, horizontal rules, tag pills, section & list folding, Typewriter Mode, Read-Only Mode, and clean raw-Markdown clipboard export.
- **Organization & Knowledge Graph**:
  - Nested `#tags` & `#multi word tags#`, auto-matched & customizable SF Symbol **TagCons**, **Tag as Workspace**, global & per-tag pinning, Saved Searches, 3 note-list densities, circular todo rings, and **YAML Frontmatter Properties + Table View**.
  - Wiki-links (`[[Note]]`, `[[Note#Heading]]`, `[[Note|Alias]]`), note transclusion embeds (`![[Note]]`), live Backlinks & Unlinked Mentions, interactive **Knowledge Graph**, **Spatial Canvas**, Daily Notes, and Templates.
- **Full-Text Search (SQLite3 + FTS5)**: Full operator syntax (`#tag`, `!#tag`, `#tag/*`, `#*/sub`, `OR`, `"phrase"`, `-exclude`, `@todo`, `@done`, `@task`, `@today`, `@yesterday`, `@lastXdays`, `@date(...)`, `@cdate(...)`, `@pinned`, `@untagged`, `@locked`, `@readonly`, `@code`, `@wikilinks`, `@backlinks`, `@title`, `@ocr`, `@images`, `@attachments`, `@pdf`, `@audio`, `@sketch`).
- **Attachments, Media & On-Device Intelligence**: Content-addressed SHA-256 blob store, resizable inline images (`{width=N}`), animated GIFs, inline PDFKit previews, AVKit video cards, Quick Look, inline **Sketch Canvas**, **Voice Recorder + on-device Speech transcription**, and background **Apple Vision OCR + PDF text indexing** with match highlight overlays.
- **Privacy & Encryption**: Zero-knowledge Note Password (PBKDF2-HMAC-SHA512 + CryptoKit ChaCha20-Poly1305) sealing both note text and attachment blobs, FTS5/WAL plaintext scrubbing, multi-key keyring sync safety, Keychain + Face ID / Touch ID unlock, and auto-lock timeout.
- **Real-Time Sync (iCloud CloudKit + Linked Folder / Obsidian Vault Mirror)**:
  - **Native CloudKit (`CKSyncEngine` + APNs silent push)**: Private database, custom `EngramZone`, ADP-compatible `encryptedValues`, `CKAsset` overflow for large notes & attachments, multi-record sync (`ENNote`, `ENVaultKey`, `ENTag`, `ENAttachment`), and near-instant cross-device updates.
  - **Two-Way Linked Folder (Obsidian-compatible)**: Live file watcher + deterministic 3-way merge + frontmatter preservation + conflict copy comparison.
  - **Folder Sync**: Snapshot exchange through iCloud Drive, Dropbox, or any local folder.
- **Import, Export, Version History & Backup**: Export Markdown, TXT, TextBundle v2, HTML, RTF, DOCX, ePub 3, PDF (WebKit), and tag-as-folders. Import Markdown/TXT folders, Obsidian vaults, TextBundle/TextPack archives, HTML, Evernote `.enex`, Day One JSON, Drafts. Throttled encrypted version history and full `.engrambk` ZIP backup/restore.
- **CLI, MCP Server & Apple Ecosystem**: Bundled `engram-cli`, native JSON-RPC **`engram-cli mcp-server`** (read-only default, `--allow-writes`, `--only-tags`, `--exclude-tags`, locked notes strictly excluded), `engram://` x-callback-url scheme, CoreSpotlight, Handoff, macOS Services, and 21 Siri / Shortcuts App Intents.

## Build & Run

```sh
# Run the full Swift test suite (EngramCore, EngramSync, EngramEditor, EngramCLI)
./Scripts/run-tests.sh

# Generate Engram.xcodeproj from project.yml
./Scripts/generate-project.sh

# Build macOS Engram.app + bundled engram-cli
./Scripts/build-app.sh

# Build signed, notarized universal release zip + Casks/engram.rb
./Scripts/release.sh 0.1.0

# Build universal iPhone & iPad Engram.app (iOS Simulator)
./Scripts/build-ios.sh

# Regenerate all macOS & iOS AppIcon variants from Resources/IconMaster.png
swift Scripts/generate-app-icon.swift
```

### Enabling Live iCloud CloudKit Sync
Set your Apple Developer `DEVELOPMENT_TEAM` in [project.yml](project.yml) (and [Config/Signing.xcconfig](Config/Signing.xcconfig)), open `Engram.xcodeproj` in Xcode, and run:
- **`EngramCloudKit`** scheme on macOS
- **`EngramIOSCloudKit`** scheme on iPhone or iPad

Both schemes configure CloudKit (`iCloud.com.zfleeman.engram`), silent push notifications (`aps-environment`), and App Groups automatically via Xcode automatic signing.

### Connecting AI Agents (MCP Server)
Engram ships a full native **Model Context Protocol (MCP)** server inside `engram-cli` — read-only by default, with strict locked-note isolation, tag scoping (`--only-tags` / `--exclude-tags`), line-level anchors (`engram://note/<id>#L1-L40`), surgical `patch_note` editing with automatic version-history snapshots, knowledge-graph backlinks, todos, frontmatter properties, templates, MCP resources (`skill://engram/SKILL.md`), prompts, and live cross-process app + iCloud sync while Engram is running.

Configure and copy client snippets directly from **Settings → Agents** (macOS & Linux), or generate them from the CLI:
```bash
# Claude Code (read-only by default; add --allow-writes to permit edits)
engram-cli mcp-config --client claude-code

# Codex CLI
engram-cli mcp-config --client codex --allow-writes --only-tags work

# Claude Desktop / Cursor / Antigravity JSON
engram-cli mcp-config --client claude-desktop
```

Manual JSON configuration:
```json
{
  "mcpServers": {
    "engram": {
      "command": "engram-cli",
      "args": ["mcp-server"]
    }
  }
}
```
