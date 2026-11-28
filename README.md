# ClaudePad

Use a [Work Louder Codex Micro](https://worklouder.cc) with Claude instead of Codex.
ClaudePad is a small macOS helper that turns the pad into a Claude controller for
the Claude desktop app (Code tab) and for Claude Code in a terminal:

- The six top keys show your six most recent Claude sessions and light up with
  each one's state. Press a key to jump to that session.
- The mic bar is hold-to-talk dictation.
- The dial changes effort, and the bottom key submits.

It works with the pad's stock firmware, so there's nothing to flash. While ClaudePad
runs it takes the pad exclusively, so the Codex / ChatGPT app gets no input from
it even when that app is open.

> Unofficial. Not affiliated with Anthropic, Work Louder or OpenAI.

## Requirements

- macOS 14 or later, on Apple silicon or Intel
- Xcode command line tools (`xcode-select --install`)
- A Work Louder Codex Micro on stock firmware, plugged in over USB
- The Claude desktop app, Claude Code in a terminal, or both

## Install

```bash
git clone https://github.com/ethank/claudepad.git && cd claudepad
./install.sh
```

The installer does four things:

1. Builds `~/Applications/ClaudePad.app`.
2. Starts it at login (`~/Library/LaunchAgents/app.claudepad.plist`).
3. Adds status hooks to `~/.claude/settings.json`, keeping your existing hooks
   and saving a backup first.
4. Asks macOS for permission.

Then:

1. **Accessibility.** In System Settings > Privacy & Security > Accessibility,
   switch ClaudePad on. ClaudePad needs it to send keystrokes. On newer macOS the
   list has no + button, so the installer adds ClaudePad for you. To add it again,
   run `open -n ~/Applications/ClaudePad.app --args request-access`.
2. **Automation.** The first time a top key opens a desktop session, allow
   ClaudePad to control Claude.
3. **Terminal push-to-talk.** Run `/voice hold` once in Claude Code.

To check that it's working, run
`~/Applications/ClaudePad.app/Contents/MacOS/claudepad status`. If the pad does
nothing, see Troubleshooting.

## What the pad does

| Control | Terminal (Ghostty, iTerm2, Terminal, kitty, Warp, WezTerm, Alacritty) | Claude desktop app |
| --- | --- | --- |
| Top keys 1–6 (`AG00`–`AG05`) | Jump to that key's session (from any app) | Same |
| ⚡ key (`ACT06`) | Shift+Tab: cycle permission mode | none |
| ✓ key (`ACT07`) | Return: approve a permission prompt, or submit | Return |
| ✕ key (`ACT08`) | Escape: reject a permission prompt, or interrupt | Escape |
| ↗↘ key (`ACT09`) | New Claude Code session (from any app) | Same |
| Mic bar (`ACT10`) | Hold to talk (holds Space) | Hold to talk (⌘D on press and again on release) |
| Bottom key (`ACT12`) | Return: submit | Return |
| Dial turn (`ENC_CW` / `ENC_CC`) | Shift+Up / Shift+Down: effort | Moves through the effort menu |
| Dial press (`ENC_CLK`) | none | ⇧⌘E: opens the effort menu |
| Joystick up / down (`JOY_UP` / `JOY_DOWN`) | Up / Down arrow: move through prompt options | Same |
| Joystick left (`JOY_LEFT`) | Open "Sessions waiting for you" (from any app) | Same |
| Joystick right (`JOY_RIGHT`) | Types "Keep going." without sending it (any app) | Same |

The top-key lights show each session's state:

| Light | Meaning |
| --- | --- |
| Blue, breathing | Claude is working |
| Green | Claude finished and you haven't looked yet |
| Amber | Claude needs you (a permission prompt or a question) |
| Dim white | Idle |

The ring around the dial shows the most urgent state across all sessions: amber
first, then blue, then green.

Desktop sessions fill the top keys from the app's own session list, most recent
first. A terminal session gets a key once its first hook fires.

## Configuration

Every binding lives in `~/.config/claudepad/config.json`, written on first run.
Edits apply on the next key press. The `_doc` field in that file lists the
input names and binding forms:

- `"none"`: the input does nothing.
- `"slot"`: a top key jumps to its session.
- `{"key": "shift+up"}`: sends a keystroke.
- `{"key": "space", "hold": true, "repeat": true}`: holds the key while the input is held.
- `{"key": "cmd+d", "tapOnRelease": true}`: taps the key on press and again on release.
- `{"open": "claude://..."}`: opens a link.
- `{"text": "Keep going."}`: types the text. Add `"submit": true` to press Return after it.

Profiles are matched by the frontmost app's bundle ID. Add your terminal to the
`terminal` profile's `apps` list if it isn't there.

## Two Claude accounts at once

If you run two copies of the desktop app, each with its own `--user-data-dir`,
ClaudePad shows sessions from both on the top keys. A key sends its session link
to the copy that owns it. For example:

```bash
open -n -a Claude --args --user-data-dir="$HOME/Library/Application Support/Claude-Work"
```

## How it works

- `claudepad daemon` opens the pad through IOKit and talks to it over the
  vendor HID protocol (JSON-RPC over 64-byte reports). It reads key events,
  sets the key and ring LEDs, and sends keystrokes with CGEvent.
- `claudepad hook` runs from Claude Code hooks and sends one datagram to the
  daemon over a Unix socket, then exits 0. It never blocks Claude.
- Top keys open `claude://code/continue?session=…` for desktop sessions. For
  terminal sessions they bring the terminal app forward.

Other modes:

- `claudepad status`: prints the current slots.
- `claudepad probe [seconds]`: prints raw pad events.
- `claudepad focus N`: acts as if you pressed top key N.

Log: `~/Library/Logs/claudepad.log`.

## Troubleshooting

- **Keys do nothing.** Check that ClaudePad is switched on in Accessibility. If you
  built without a signing identity, macOS forgets that permission on every rebuild:
  switch ClaudePad off and on again.
- **Lights never change.** Check that `~/.claude/settings.json` has the ClaudePad
  hooks (`python3 scripts/hooks.py add` adds any that are missing), then start a
  new Claude Code session.
- **The Codex app should have the pad back.** Stop ClaudePad:
  `launchctl bootout gui/$(id -u)/app.claudepad`.

## Limitations

The desktop features rely on parts of the Claude app that aren't public APIs:

- the `claude://` links
- the local session files under `~/Library/Application Support/Claude*/claude-code-sessions`
- the ⌘D and ⇧⌘E shortcuts

A Claude update can change any of these.

## Uninstall

```bash
./uninstall.sh
```

The script removes the app, the login agent and the hooks. It leaves your config
and log in place.

## Credits

The pad's HID protocol comes from the notes in
[alasano/house-of-herdr](https://github.com/alasano/house-of-herdr) (MIT).

## License

MIT. See [LICENSE](LICENSE).
