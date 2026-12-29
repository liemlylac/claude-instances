<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="Claude Instances icon">
</p>

<h1 align="center">Claude Instances</h1>

<p align="center">
  A small macOS app for running several Claude Desktop instances side by side, each signed in to its own account.
</p>

---

## How it works

Claude Desktop is an Electron app. Starting it with `--user-data-dir=<folder>` gives that instance its own data folder, so it has its own sign-in, settings and history. Claude Instances keeps a list of these folders as **profiles**. Pick a profile and press **Play** to open Claude with that folder.

The **Default** profile opens Claude normally, with no extra flag, using its usual data in `~/Library/Application Support/Claude`.

Claude Code normally keeps the sessions of every instance in the shared `~/.claude` folder, so deleting a session in one instance also removes it from the others. To keep profiles apart, every profile except Default is started with `CLAUDE_CONFIG_DIR=<folder>/.claude`. The first time such a profile is launched from this version, the app copies into that folder:

- your settings, `CLAUDE.md`, skills, agents, commands, plugins, MCP servers and project trust
- the sessions that profile already lists, with the memory of their projects

Nothing in `~/.claude` is changed. After that the copies are independent: a session deleted, or a setting changed, in one profile does not affect another.

## Features

- **Profiles**: each has a name and a folder. Two are created on first run:
  - **Default**: `~/.claude` (opens Claude normally; cannot be edited or deleted)
  - **Personal**: `~/.claude-instances/personal`
- **Play**: select a profile and press Play, double-click it, or use the row's Play button. A running instance is brought to the front instead.
- **Live status**: running instances are found automatically by reading each Claude process's `--user-data-dir`, so a green dot shows even for instances started elsewhere.
- **Signed-in account**: each profile shows the account it's signed in to, e.g. `Default (John)`, with the email underneath.
- **Reading voice**: when reply reading is on and the local VieNeu-TTS server answers, each profile has its own voice menu and a **Preview** button. The choice is saved to the hook's `voices.json` and applies from the next message. Profiles outside `~/.claude-instances` always use the Default voice.
- **Now reading**: while a reply is read aloud, its profile shows a yellow waveform with the title of the session. The hook reports the session and the sentences being read in `~/.claude/hooks/reply-reader/reading`, which the `reply-reader` mod also uses to mark those sentences in the conversation. The pause button next to the title stops at the current word and continues from there; while a reply is paused, other replies in the same queue wait. The mod shows the same button in the conversation. Needs a `reader.py` that supports the `pause` action.
- **Tables**: the hook reads the column names, then each row cell by cell as "column: content", with a 0.25 second pause between columns and a longer one between rows. Empty cells are skipped.
- **Safe delete**: type the profile name, press Continue, then confirm. By default this only removes the profile from the list and keeps its folder on disk. Tick **Also move its data to the Trash** to also move the folder, the profile's sessions in the shared `~/.claude` that no other listed profile has, its Claude Code cache, and its reading voice and speed. The option is off by default, and unavailable while the profile is running or when the folder also holds other profiles or isn't a Claude data folder. The sign-in Claude Code keeps in the macOS Keychain and the project entries in `~/.claude.json` are left in place.
- **Menu bar item**: launch any profile, or start and stop the TTS server, from the menu bar. The TTS button is also in the main window, next to **New Profile**.
- **Restart**: the ↻ button, the menu bar item and the app menu restart Claude Instances itself. Running Claude instances stay open; a TTS server started by the app stops and must be started again.
- **Settings** (⌘,), in two tabs, **General** and **Audio**. Audio has the pages Reply reading, Pronunciation and Reading rules:
  - Language: English, 日本語, 한국어, ไทย, 中文, Tiếng Việt
  - Hide from Dock, Hide from menu bar, Launch at login, Start hidden
  - Read Claude's replies aloud: adds the missing `reply-reader` hook entries to `~/.claude/settings.json` and to the settings of each separated profile (the script itself must already be in `~/.claude/hooks/reply-reader`). Turning it off sets the hook's own off flag and leaves the entries in place
  - Voice server address: address and port of the VieNeu-TTS server (default `http://127.0.0.1:8765`), saved to the hook's `config.json` and used by both the app and the hook. Plain `http` works for local network addresses; use `https` for others. **Test** checks the typed address before you save it
  - When another session is being read: wait in one queue shared by all profiles (default), stop it and read the new reply, or read at the same time (one queue per profile). Stop only clears the replies of its own profile
  - Announce the profile: before each reply, pauses 3 seconds after the previous one and says the profile name (on by default). Both are saved to the hook's `queue.json`
  - Read faster: speeds up reading for every profile without changing the pitch (on by default, 1.15×). Each profile has a speed menu next to its voice in the main window: follow this global speed (default) or use its own, from 1× to 1.5×. A profile's own speed also applies when this is off. Saved to the hook's `speed.json`
  - TTS server (VieNeu): starts or stops the local VieNeu-TTS server, with a checkbox to also load speech-to-text (Whisper turbo). Needs [uv](https://docs.astral.sh/uv/), which runs the bundled server script and downloads its Python packages and voice model on first start. The server uses the port of the voice server address when that is on this Mac, otherwise 8765, and stops when Claude Instances quits. A server started elsewhere is detected but left alone. **Show Log** opens a window that follows the server's log (`~/Library/Logs/ClaudeInstances/tts-server.log`)
  - Pronunciation: a table of words and how to read them, in Vietnamese or English (for example `A.I` read as `ây ai`), each with Preview and Delete buttons
  - Reading rules: up to how many letters an all-caps word is spelled out, whether to recognize English words with the macOS dictionary, and the lists of words to read whole, spell out, read in English or leave unchanged. Both pages are saved to the hook's `terms.json` and apply from the next reply
  - Try a paragraph: reads any text with the current pronunciations and rules, in a voice you pick. Needs a `reader.py` that supports the `spell` action
  - Path to Claude.app (default `/Applications/Claude.app`)
  - Hide Claude's menu bar icon: sets Claude Desktop's own `menuBarEnabled` preference in each profile's `claude_desktop_config.json`; takes effect the next time that instance starts

If both the Dock icon and the menu bar icon are hidden, open the app again from Finder or Launchpad to show the window.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools (Swift 5.9+)
- Claude Desktop

## Build

```bash
./build-app.sh
open "build/Claude Instances.app"
```

The script builds a universal (arm64 and x86_64) release, packages `build/Claude Instances.app` and signs it ad-hoc. Drag it to `/Applications` to install.

For a quick run without packaging, use `swift run`. Launch at login only works from the packaged `.app`.

To regenerate the icon (`Resources/AppIcon.icns`):

```bash
swift scripts/make-icon.swift
```

## Chrome extension

`chrome-extension/` (**Page Reader**) reads web pages aloud with the same local voice server. It sends the text to the server's `/read`, which hands it to `reader.py`, so pronunciations, reading rules, tables, the queue and the speed work as they do for Claude's replies.

To install, open `chrome://extensions`, turn on **Developer mode**, press **Load unpacked** and pick the `chrome-extension` folder. The TTS server must be running from a build that has `/read`.

- **Read this page** (toolbar popup, right-click menu, ⌥⇧R) reads the main content and skips menus, sidebars, footers, code blocks and lists of links.
- **Read selection** (toolbar popup, right-click menu) reads only the selected text.
- **Pause**, **Resume** and **Stop** are in the popup, with the sentences being read. ⌥⇧S also stops. Shortcuts can be changed in `chrome://extensions/shortcuts`.
- A page follows the "When another session is being read" setting. With the default one, replies wait until the whole page is read or stopped.
- **Voice** and **Speed** in the popup set the pages' own voice and speed; by default they follow the Default voice and the global speed. A new speed applies from the next passage, a new voice from the next reading. They are saved as `web-page` in the hook's `voices.json` and `speed.json`.

## Project layout

```
Sources/ClaudeInstances/
  main.swift            app entry point
  AppDelegate.swift     windows, menu bar item, main menu, Dock/menu bar settings
  Profiles.swift        profile model and store, launching, running-instance detection
  ClaudeCodeData.swift  separate Claude Code data folder of each profile
  ProfileCleanup.swift  moves the data of a deleted profile to the Trash
  AccountReader.swift   reads the signed-in account from a Claude data folder
  ReplyReaderHook.swift checks, adds and switches the reply reading hook
  VoiceStore.swift      reading voice of each profile (reply-reader hook)
  NowReading.swift      session being read aloud, shown on its profile
  TTSServer.swift       starts, stops and watches the local VieNeu-TTS server
  TTSServerButton.swift start/stop button shared by the main and settings windows
  TTSLogView.swift      live log window of the TTS server
  AppSettings.swift     user settings and launch at login (SMAppService)
  Localization.swift    strings for all 6 languages
  MainView.swift        profile list, editor and delete confirmation
  SettingsView.swift    settings window and its General tab
  AudioSettingsView.swift Audio tab: pronunciation table, reading rules, paragraph preview
  ReplyReadingView.swift  Audio tab: reply reading, speed and voice server
  ReadingRules.swift    pronunciations and reading rules (reply-reader hook)
scripts/make-icon.swift draws the app icon
build-app.sh            builds and packages the .app
chrome-extension/       reads web pages aloud through the TTS server
Resources/long-tieng-server.py  VieNeu-TTS server, based on
                        https://gist.github.com/phuongdm1987/77b4ca6131ce62101f4e642dcba986e5 (revision 3577acd)
```

## Notes

- This is an unofficial workaround and may break when Claude Desktop updates.
- The signed-in account is read from Claude's internal cache (`config.json` plus the claude.ai IndexedDB). If that format changes, profiles simply show without an account name.
- `~/Library/Application Support/Claude` can't be used as a profile folder, because it belongs to the normal instance and would clash with its lock.
- A profile opened without Claude Instances (for example with `open -n … --user-data-dir`) uses the shared `~/.claude` unless `CLAUDE_CONFIG_DIR` is set too.
- MCP servers that need a sign-in may ask for it again in a separated profile.
- All instances share the same "Claude" icon in the Dock.

## License

[MIT](LICENSE)
