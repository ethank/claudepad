#!/usr/bin/env python3
"""Add or remove ClaudePad's hooks in Claude Code's user settings.

  hooks.py add      append one ClaudePad hook per event (skips events that have one)
  hooks.py remove   delete every ClaudePad hook, leave all other hooks alone

The file is backed up first. Key order and other settings are preserved.
Override the path with CLAUDE_SETTINGS=/path/to/settings.json.
"""
import json, os, shutil, sys, time

EVENTS = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
          "PermissionRequest", "Notification", "Stop", "StopFailure", "SessionEnd"]
MARKER = "ClaudePad.app/Contents/MacOS/claudepad"
COMMAND = ('P="$HOME/Applications/ClaudePad.app/Contents/MacOS/claudepad"; '
           '[ -x "$P" ] && "$P" hook; true')


def ours(hook):
    return MARKER in str(hook.get("command", ""))


def main(action):
    path = os.environ.get("CLAUDE_SETTINGS", os.path.expanduser("~/.claude/settings.json"))
    settings = {}
    if os.path.exists(path):
        with open(path) as f:
            text = f.read()
        settings = json.loads(text) if text.strip() else {}
        backup = f"{path}.claudepad-backup-{time.strftime('%Y%m%d%H%M%S')}"
        shutil.copy2(path, backup)
        print(f"backed up {path} -> {backup}")
    hooks = settings.setdefault("hooks", {})
    changed = 0
    for event in EVENTS:
        groups = hooks.get(event, [])
        if action == "add":
            if any(ours(h) for g in groups for h in g.get("hooks", [])):
                continue
            groups.append({"hooks": [{"type": "command", "command": COMMAND, "timeout": 3}]})
            hooks[event] = groups
            changed += 1
        else:
            kept = []
            for g in groups:
                inner = [h for h in g.get("hooks", []) if not ours(h)]
                changed += len(g.get("hooks", [])) - len(inner)
                if inner:
                    kept.append({**g, "hooks": inner})
            if kept:
                hooks[event] = kept
            elif event in hooks:
                del hooks[event]
    if not hooks:
        del settings["hooks"]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".claudepad-tmp"
    with open(tmp, "w") as f:
        json.dump(settings, f, indent=2)
        f.write("\n")
    if os.path.exists(path):
        shutil.copymode(path, tmp)
    os.replace(tmp, path)
    verb = "added" if action == "add" else "removed"
    print(f"{verb} {changed} ClaudePad hook(s) in {path}")


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in ("add", "remove"):
        sys.exit(__doc__)
    main(sys.argv[1])
