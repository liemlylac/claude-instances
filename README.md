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
- **Claude Code CLI per profile**: press **Update CLI command** (shown when the command is missing or the profile list changed) to get `claude --profile=<name>` in zsh. The name is the profile name or its folder name, in any case, and `--profile` must be the first argument. The app writes `~/.claude-instances/cli.zsh` and adds one `source` line to `~/.zshrc`, keeping a copy of the old file. Open a new terminal afterwards. A profile must have been launched once from the app first.
- **Live status**: running instances are found automatically by reading each Claude process's `--user-data-dir`, so a green dot shows even for instances started elsewhere.
- **Signed-in account**: each profile shows the account it's signed in to, e.g. `Default (John)`, with the email underneath.
- **Reading voice**: when reply reading is on and the voice server of local-tts answers, each profile has its own voice menu and a **Preview** button. The choice is saved to the hook's `voices.json` and applies from the next message. Profiles outside `~/.claude-instances` always use the Default voice.
- **Turn reading off for one profile**: when reply reading is on, each profile has a **Stop reading** button. It stops what that profile is reading or has queued and keeps its later replies silent, while other profiles are still read. **Replay** in the conversation still works. Saved as the flag file `lanes/<profile>/OFF` in the hook's folder. Needs a `reader.py` that checks this flag.
- **Now reading**: while a reply is read aloud, its profile shows a yellow waveform with the title of the session. The hook reports the session and the sentences being read in `~/.claude/hooks/reply-reader/reading`, which the `reply-reader` mod also uses to mark those sentences in the conversation. The pause button next to the title stops at the current word and continues from there; while a reply is paused, other replies in the same queue wait. The mod shows the same button in the conversation. Needs a `reader.py` that supports the `pause` action.
- **Tables**: the hook reads the column names, then each row cell by cell as "column: content", with a 0.25 second pause between columns and a longer one between rows. Empty cells are skipped.
- **Safe delete**: type the profile name, press Continue, then confirm. By default this only removes the profile from the list and keeps its folder on disk. Tick **Also move its data to the Trash** to also move the folder, the profile's sessions in the shared `~/.claude` that no other listed profile has, its Claude Code cache, and its reading voice, speed and on/off choice. The option is off by default, and unavailable while the profile is running or when the folder also holds other profiles or isn't a Claude data folder. The sign-in Claude Code keeps in the macOS Keychain and the project entries in `~/.claude.json` are left in place.
- **Menu bar item**: launch any profile from the menu bar.
- **Restart**: the ↻ button, the menu bar item and the app menu restart Claude Instances itself. Running Claude instances stay open.
- **Settings** (⌘,), in two tabs, **General** and **Audio**. Pronunciations, reading rules and the voice server itself are in local-tts:
  - Language: English, 日本語, 한국어, ไทย, 中文, Tiếng Việt
  - Hide from Dock, Hide from menu bar, Launch at login, Start hidden
  - Read Claude's replies aloud: adds the missing `reply-reader` hook entries to `~/.claude/settings.json` and to the settings of each separated profile (the script itself must already be in `~/.claude/hooks/reply-reader`). Turning it off sets the hook's own off flag and leaves the entries in place
  - Voice server address: address and port of the VieNeu-TTS server (default `http://127.0.0.1:8765`), saved to the hook's `config.json` and used by both the app and the hook. Plain `http` works for local network addresses; use `https` for others. **Test** checks the typed address before you save it
  - When another session is being read: wait in one queue shared by all profiles (default), stop it and read the new reply, or read at the same time (one queue per profile). Stop only clears the replies of its own profile
  - Announce the profile: before each reply, pauses 3 seconds after the previous one and says the profile name (on by default). Both are saved to the hook's `queue.json`
  - Read faster: speeds up reading for every profile without changing the pitch (on by default, 1.15×). Each profile has a speed menu next to its voice in the main window: follow this global speed (default) or use its own, from 1× to 1.5×. A profile's own speed also applies when this is off. Saved to the hook's `speed.json`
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

The script builds a universal (arm64 and x86_64) release, packages `build/Claude Instances.app` and signs it with the first Apple Development certificate in the keychain (set `SIGN_ID` to use another one). Drag it to `/Applications` to install.

For a quick run without packaging, use `swift run`. Launch at login only works from the packaged `.app`.

To regenerate the icon (`Resources/AppIcon.icns`):

```bash
swift scripts/make-icon.swift
```

## local-tts

The voice server, pronunciations, reading rules and the Chrome extension are in a separate app and project, local-tts. Open it to have Claude's replies read aloud.

## Project layout

```
Sources/ClaudeInstances/
  main.swift            app entry point
  AppDelegate.swift     windows, menu bar item, main menu, Dock/menu bar settings
  Profiles.swift        profile model and store, launching, running-instance detection
  ClaudeCodeData.swift  separate Claude Code data folder of each profile
  ProfileCleanup.swift  moves the data of a deleted profile to the Trash
  ShellCommand.swift    installs the claude --profile command for zsh
  AccountReader.swift   reads the signed-in account from a Claude data folder
  ReplyReaderHook.swift checks, adds and switches the reply reading hook
  VoiceStore.swift      reading voice of each profile (reply-reader hook)
  NowReading.swift      session being read aloud, shown on its profile
  AppSettings.swift     user settings and launch at login (SMAppService)
  Localization.swift    strings for all 6 languages
  MainView.swift        profile list, editor and delete confirmation
  SettingsView.swift    settings window and its General tab
  ReplyReadingView.swift  Audio tab: reply reading, speed and voice server address
scripts/make-icon.swift draws the app icon
build-app.sh            builds and packages the .app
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
