// claudepad: drives a Work Louder Codex Micro (stock firmware) for Claude.
//
//   claudepad daemon        listen to the pad, send Claude shortcuts, light the ring
//   claudepad hook          Claude Code hook entry point (reads hook JSON on stdin)
//   claudepad probe [secs]  log raw pad messages and flash the ring once
//   claudepad status        print the daemon's current view of sessions
//
// Wire protocol (community-documented, github.com/alasano/house-of-herdr):
// 64-byte vendor HID reports, report id 6, [6][channel][len][payload <= 61].
// Channel 2 carries JSON-RPC. Device -> host messages end in "\n" and may span
// reports: {"m":"v.oai.hid","p":{"k":"AG00","act":1}}, {"m":"v.oai.rad",...}.
// Host -> device: {"method":"v.oai.thstatus",...} (six key LEDs) and
// {"method":"v.oai.rgbcfg",...} (ambient ring). The firmware never replies.

import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

// MARK: - Paths and logging

let home = FileManager.default.homeDirectoryForCurrentUser.path
let supportDir = home + "/Library/Application Support/claudepad"
let socketPath = supportDir + "/status.sock"
let statePath = supportDir + "/state.json"
let configPath = home + "/.config/claudepad/config.json"
let logPath = home + "/Library/Logs/claudepad.log"

var logToStderr = true
func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    if logToStderr { FileHandle.standardError.write(line.data(using: .utf8)!) }
    if let handle = FileHandle(forWritingAtPath: logPath) {
        handle.seekToEndOfFile()
        handle.write(line.data(using: .utf8)!)
        try? handle.close()
    } else {
        FileManager.default.createFile(atPath: logPath, contents: line.data(using: .utf8))
    }
}

func hex(_ r: IOReturn) -> String { String(format: "0x%08X", UInt32(bitPattern: r)) }

// MARK: - Datagram socket (hook -> daemon)

func withSockaddr<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in bytes.enumerated() where i < buf.count - 1 { buf[i] = b }
    }
    return withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
}

func sendDatagram(_ data: Data) {
    let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
    guard fd >= 0 else { return }
    defer { close(fd) }
    _ = data.withUnsafeBytes { buf in
        withSockaddr(socketPath) { sa, len in sendto(fd, buf.baseAddress, buf.count, 0, sa, len) }
    }
}

// Not every Claude copy passes CLAUDE_CODE_EXECPATH to hooks. Walk up the
// parent processes (hook <- shell <- claude) to find the Claude Code binary.
func claudeExecPathFromParents() -> String? {
    var pid = getppid()
    for _ in 0..<6 {
        guard pid > 1 else { return nil }
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "ppid=,comm=", "-p", String(pid)]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        ps.waitUntilExit()
        guard let space = out.firstIndex(of: " ") else { return nil }
        let parent = pid_t(out[..<space]) ?? 0
        let comm = out[out.index(after: space)...].trimmingCharacters(in: .whitespaces)
        if comm.contains("/claude-code/") { return comm }
        pid = parent
    }
    return nil
}

// MARK: - Hook mode

// Must be quiet, fast and always exit 0: it runs on every hook event in every
// Claude Code session on this Mac.
func runHook() -> Never {
    signal(SIGALRM) { _ in _exit(0) }
    alarm(2)
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let input = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    let env = ProcessInfo.processInfo.environment
    let message: [String: Any] = [
        "sid": input["session_id"] as? String ?? "",
        "event": input["hook_event_name"] as? String ?? "",
        "cwd": input["cwd"] as? String ?? "",
        "ntype": input["notification_type"] as? String ?? "",
        "tool": input["tool_name"] as? String ?? "",
        "host": env["CLAUDE_CODE_HOST_SESSION_ID"] ?? "",
        "bundle": env["__CFBundleIdentifier"] ?? "",
        "entry": env["CLAUDE_CODE_ENTRYPOINT"] ?? "",
        "exec": env["CLAUDE_CODE_EXECPATH"] ?? claudeExecPathFromParents() ?? "",
    ]
    if let out = try? JSONSerialization.data(withJSONObject: message) { sendDatagram(out) }
    _exit(0)
}

// MARK: - Keys

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
    "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
    "3": 20, "4": 21, "6": 22, "5": 23, "equal": 24, "=": 24, "9": 25, "7": 26,
    "minus": 27, "-": 27, "8": 28, "0": 29, "rightbracket": 30, "]": 30, "o": 31,
    "u": 32, "leftbracket": 33, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36,
    "l": 37, "j": 38, "quote": 39, "k": 40, "semicolon": 41, "backslash": 42,
    "n": 45, "m": 46, "period": 47, "tab": 48,
    "space": 49, "grave": 50, "backtick": 50, "delete": 51, "backspace": 51,
    "escape": 53, "esc": 53, "rcmd": 54, "lcmd": 55, "lshift": 56, "lopt": 58,
    "lctrl": 59, "rshift": 60, "ropt": 61, "rctrl": 62, "f17": 64, "f18": 79,
    "f19": 80, "f20": 90, "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100,
    "f9": 101, "f11": 103, "f13": 105, "f16": 106, "f14": 107, "f10": 109,
    "f12": 111, "f15": 113, "home": 115, "pageup": 116, "forwarddelete": 117,
    "f4": 118, "end": 119, "f2": 120, "pagedown": 121, "f1": 122, "left": 123,
    "right": 124, "down": 125, "up": 126,
]
let fixedKeyCodes: [String: CGKeyCode] = ["comma": 43, ",": 43, "slash": 44, "/": 44, ".": 47]

struct KeyCombo {
    var code: CGKeyCode
    var flags: CGEventFlags
    var bareModifier: Bool
}

let modifierFlags: [CGKeyCode: CGEventFlags] = [
    54: .maskCommand, 55: .maskCommand, 56: .maskShift, 60: .maskShift,
    58: .maskAlternate, 61: .maskAlternate, 59: .maskControl, 62: .maskControl,
]

func parseCombo(_ text: String) -> KeyCombo? {
    let parts = text.lowercased().split(separator: "+").map(String.init)
    guard let last = parts.last else { return nil }
    var flags: CGEventFlags = []
    for mod in parts.dropLast() {
        switch mod {
        case "cmd", "command": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "alt", "opt", "option": flags.insert(.maskAlternate)
        case "ctrl", "control": flags.insert(.maskControl)
        default: return nil
        }
    }
    guard let code = fixedKeyCodes[last] ?? keyCodes[last] else { return nil }
    let bare = modifierFlags[code] != nil && parts.count == 1
    return KeyCombo(code: code, flags: flags, bareModifier: bare)
}

func postKey(_ combo: KeyCombo, down: Bool, autorepeat: Bool = false) {
    let source = CGEventSource(stateID: .hidSystemState)
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: combo.code, keyDown: down) else { return }
    if combo.bareModifier {
        event.type = .flagsChanged
        event.flags = down ? (modifierFlags[combo.code] ?? []) : []
    } else {
        event.flags = combo.flags
    }
    if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    event.post(tap: .cghidEventTap)
}

func tapKey(_ combo: KeyCombo) {
    postKey(combo, down: true)
    usleep(20_000)
    postKey(combo, down: false)
}

// Types text into the frontmost app as Unicode key events, a few characters
// per event so emoji and other multi-unit characters are never split.
func typeText(_ text: String) {
    let source = CGEventSource(stateID: .hidSystemState)
    var chunk: [UniChar] = []
    func flush() {
        guard !chunk.isEmpty else { return }
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
            e.flags = []
            e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            e.post(tap: .cghidEventTap)
        }
        chunk.removeAll()
        usleep(8_000)
    }
    for ch in text {
        let units = Array(String(ch).utf16)
        if chunk.count + units.count > 16 { flush() }
        chunk.append(contentsOf: units)
    }
    flush()
}

// MARK: - Config

enum Binding {
    case none
    case key(KeyCombo, hold: Bool, repeats: Bool, tapOnRelease: Bool)
    case open(String)
    case text(String, submit: Bool)
    case slot
}

struct Profile {
    var name: String
    var apps: Set<String>   // empty = any app
    var bindings: [String: Binding]
}

let terminalApps = [
    "com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal",
    "net.kovidgoyal.kitty", "dev.warp.Warp-Stable", "org.alacritty", "com.github.wez.wezterm",
]
let desktopApp = "com.anthropic.claudefordesktop"

// Written to disk on first run so you can see and edit every mapping.
let defaultConfigJSON = """
{
  "_doc": "Codex Micro -> Claude. Profiles are checked in order; the first whose apps include the frontmost app wins, then 'any' fills gaps. Binding forms: \\"none\\", \\"slot\\" (top keys: jump to that key's session), {\\"key\\": \\"shift+up\\"}, {\\"key\\": \\"space\\", \\"hold\\": true, \\"repeat\\": true}, {\\"open\\": \\"claude://...\\"}, {\\"text\\": \\"Keep going.\\", \\"submit\\": true}. Inputs: AG00-AG05 (top keys), ACT06-ACT09 (row below: bolt, check, cross, fork), ACT10 (mic bar), ACT12 (bottom chat key), ENC_CW/ENC_CC (dial turn), ENC_CLK (dial press), JOY_UP/JOY_DOWN/JOY_LEFT/JOY_RIGHT. Edits apply on the next key press.",
  "profiles": [
    {
      "name": "terminal",
      "apps": \(String(data: try! JSONSerialization.data(withJSONObject: terminalApps), encoding: .utf8)!),
      "bindings": {
        "ACT06": {"key": "shift+tab"},
        "ACT07": {"key": "return"},
        "ACT08": {"key": "escape"},
        "ACT10": {"key": "space", "hold": true, "repeat": true},
        "ACT12": {"key": "return"},
        "ENC_CW": {"key": "shift+up"},
        "ENC_CC": {"key": "shift+down"},
        "ENC_CLK": "none",
        "JOY_UP": {"key": "up"},
        "JOY_DOWN": {"key": "down"}
      }
    },
    {
      "name": "desktop",
      "apps": ["\(desktopApp)"],
      "bindings": {
        "ACT07": {"key": "return"},
        "ACT08": {"key": "escape"},
        "ACT10": {"key": "cmd+d", "tapOnRelease": true},
        "ACT12": {"key": "return"},
        "ENC_CLK": {"key": "cmd+shift+e"},
        "ENC_CW": {"key": "down"},
        "ENC_CC": {"key": "up"},
        "JOY_UP": {"key": "up"},
        "JOY_DOWN": {"key": "down"}
      }
    },
    {
      "name": "any",
      "apps": [],
      "bindings": {
        "AG00": "slot", "AG01": "slot", "AG02": "slot",
        "AG03": "slot", "AG04": "slot", "AG05": "slot",
        "ACT11": "none",
        "ACT09": {"open": "claude://code/new"},
        "JOY_LEFT": {"open": "claude://code/needs-input"},
        "JOY_RIGHT": {"text": "Keep going."}
      }
    }
  ]
}
"""

func parseBinding(_ value: Any) -> Binding? {
    if let s = value as? String {
        switch s {
        case "none": return Binding.none
        case "slot": return .slot
        default: return nil
        }
    }
    guard let obj = value as? [String: Any] else { return nil }
    if let url = obj["open"] as? String { return .open(url) }
    if let text = obj["text"] as? String { return .text(text, submit: obj["submit"] as? Bool ?? false) }
    if let key = obj["key"] as? String, let combo = parseCombo(key) {
        let hold = (obj["hold"] as? Bool ?? false) || combo.bareModifier
        return .key(combo, hold: hold, repeats: obj["repeat"] as? Bool ?? false,
                    tapOnRelease: obj["tapOnRelease"] as? Bool ?? false)
    }
    return nil
}

final class Config {
    private(set) var profiles: [Profile] = []
    private var loadedAt: Date?

    func reloadIfChanged() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configPath) {
            try? fm.createDirectory(atPath: (configPath as NSString).deletingLastPathComponent,
                                    withIntermediateDirectories: true)
            fm.createFile(atPath: configPath, contents: defaultConfigJSON.data(using: .utf8))
        }
        let mtime = (try? fm.attributesOfItem(atPath: configPath)[.modificationDate]) as? Date
        if let mtime, let loadedAt, mtime <= loadedAt, !profiles.isEmpty { return }
        guard let data = fm.contents(atPath: configPath),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = root["profiles"] as? [[String: Any]] else {
            log("config: \(configPath) is not valid JSON; keeping the previous config")
            loadedAt = mtime
            return
        }
        var parsed: [Profile] = []
        for p in list {
            var bindings: [String: Binding] = [:]
            for (input, raw) in p["bindings"] as? [String: Any] ?? [:] where !input.hasPrefix("_") {
                if let b = parseBinding(raw) { bindings[input] = b } else { log("config: bad binding for \(input): \(raw)") }
            }
            parsed.append(Profile(name: p["name"] as? String ?? "?",
                                  apps: Set(p["apps"] as? [String] ?? []), bindings: bindings))
        }
        profiles = parsed
        loadedAt = mtime
        log("config loaded: \(parsed.map { "\($0.name)(\($0.bindings.count))" }.joined(separator: ", "))")
    }

    func binding(for input: String, frontmost: String?) -> (Binding, String)? {
        reloadIfChanged()
        for p in profiles where !p.apps.isEmpty {
            if let f = frontmost, p.apps.contains(f) {
                if let b = p.bindings[input] { return (b, p.name) }
                break
            }
        }
        for p in profiles where p.apps.isEmpty {
            if let b = p.bindings[input] { return (b, p.name) }
        }
        return nil
    }
}

// MARK: - Sessions

enum Status: String { case idle, working, blocked, done }

struct Session {
    var sid: String
    var host: String     // desktop session id (local_...) or ""
    var bundle: String   // app that hosts the session
    var cwd: String
    var profileDir: String   // desktop app --user-data-dir that owns the session, or ""
    var title: String = ""
    var status: Status
    var seen: Bool
    var updated: Date
}

// ".../Application Support/Claude-Work/claude-code/2.1.330/.../claude"
// -> ".../Application Support/Claude-Work"
func profileDir(fromExecPath path: String) -> String? {
    guard let r = path.range(of: "/claude-code/") else { return nil }
    return String(path[..<r.lowerBound])
}

// Several Claude app copies can run at once, one per account, each with its
// own --user-data-dir. Find the pid of the copy that owns a profile folder.
func claudeAppPid(forProfile dir: String) -> pid_t? {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "pid=,args="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    guard (try? ps.run()) != nil else { return nil }
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    ps.waitUntilExit()
    for line in out.split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("/Claude.app/Contents/MacOS/Claude"),
              t.contains("--user-data-dir=\(dir)") && (t.hasSuffix("--user-data-dir=\(dir)") || t.contains("--user-data-dir=\(dir) ")),
              let pid = pid_t(t.split(separator: " ").first ?? "") else { continue }
        return pid
    }
    return nil
}

// Delivers a URL to one specific process as a "get URL" Apple Event, the same
// event macOS sends when a link opens, so it reaches the right Claude copy.
func sendURL(_ url: String, toPid pid: pid_t) -> Bool {
    let target = NSAppleEventDescriptor(processIdentifier: pid)
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass),
                                       eventID: AEEventID(kAEGetURL),
                                       targetDescriptor: target,
                                       returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(string: url), forKeyword: keyDirectObject)
    do {
        _ = try event.sendEvent(options: [.noReply], timeout: 5)
        return true
    } catch {
        log("apple event to pid \(pid) failed: \(error.localizedDescription)")
        return false
    }
}

final class Sessions {
    private(set) var all: [String: Session] = [:]
    private(set) var slots: [String?] = Array(repeating: nil, count: 6)
    var onChange: (() -> Void)?

    func handle(_ m: [String: String]) {
        // A desktop session keeps one local_ id while its Claude Code session
        // id can change (resume, compaction), so key by the desktop id.
        let host = m["host"] ?? ""
        let key = host.hasPrefix("local_") ? host : (m["sid"] ?? "")
        guard !key.isEmpty, let event = m["event"] else { return }
        let sid = key
        if event == "SessionEnd" {
            all[sid] = nil
            if let i = slots.firstIndex(of: sid) { slots[i] = nil }
            onChange?()
            return
        }
        var s = all[sid] ?? Session(sid: sid, host: m["host"] ?? "", bundle: m["bundle"] ?? "",
                                   cwd: m["cwd"] ?? "", profileDir: "", status: .idle, seen: true, updated: Date())
        if let h = m["host"], !h.isEmpty { s.host = h }
        if let b = m["bundle"], !b.isEmpty { s.bundle = b }
        if let dir = profileDir(fromExecPath: m["exec"] ?? "") { s.profileDir = dir }
        let before = s.status
        switch event {
        case "UserPromptSubmit", "PostToolUse", "SubagentStart":
            s.status = .working
        case "PreToolUse":
            s.status = (m["tool"] == "AskUserQuestion") ? .blocked : .working
        case "PermissionRequest":
            s.status = .blocked
        case "Notification":
            switch m["ntype"] ?? "" {
            case "permission_prompt", "elicitation_dialog": s.status = .blocked
            case "idle_prompt": if s.status == .working { s.status = .idle }
            default: break
            }
        case "Stop", "StopFailure":
            s.status = .done
            s.seen = false
        case "SessionStart":
            if s.status == .working { s.status = .idle }
        default:
            break
        }
        if s.status != .done { s.seen = true }
        s.updated = Date()
        all[sid] = s
        assignSlot(sid)
        if before != s.status { log("session \(sid.prefix(14)) \(before.rawValue) -> \(s.status.rawValue) (\(event))") }
        onChange?()
    }

    private func assignSlot(_ sid: String) {
        if slots.contains(sid) { return }
        if let i = slots.firstIndex(where: { $0 == nil }) { slots[i] = sid; return }
        // Evict the quietest session that is not waiting on anyone.
        let candidates = slots.enumerated().compactMap { (i, id) -> (Int, Date)? in
            guard let id, let s = all[id] else { return (i, .distantPast) }
            let quiet = s.status == .idle || (s.status == .done && s.seen)
            return quiet ? (i, s.updated) : nil
        }
        if let (i, _) = candidates.min(by: { $0.1 < $1.1 }) { slots[i] = sid }
    }

    // Reads every Claude app profile's session store so the top keys show your
    // most recent desktop sessions from all accounts, not only sessions that
    // happened to send a hook event since ClaudePad started.
    func scanDesktopStores() {
        let fm = FileManager.default
        let base = home + "/Library/Application Support"
        let recent = Date().addingTimeInterval(-3 * 86400)
        var changed = false
        var found: [(Date, Session)] = []
        for profile in (try? fm.contentsOfDirectory(atPath: base)) ?? [] where profile.hasPrefix("Claude") {
            let dir = base + "/" + profile
            let store = dir + "/claude-code-sessions"
            guard let accounts = try? fm.contentsOfDirectory(atPath: store) else { continue }
            for acct in accounts {
                for org in (try? fm.contentsOfDirectory(atPath: store + "/" + acct)) ?? [] {
                    let folder = store + "/" + acct + "/" + org
                    for file in (try? fm.contentsOfDirectory(atPath: folder)) ?? []
                    where file.hasPrefix("local_") && file.hasSuffix(".json") {
                        let path = folder + "/" + file
                        let host = String(file.dropLast(5))
                        let mtime = (try? fm.attributesOfItem(atPath: path)[.modificationDate]) as? Date ?? .distantPast
                        if mtime < recent && all[host] == nil { continue }
                        guard let data = fm.contents(atPath: path),
                              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                        if j["isArchived"] as? Bool == true {
                            if all[host] != nil {
                                all[host] = nil
                                if let i = slots.firstIndex(of: host) { slots[i] = nil }
                                changed = true
                            }
                            continue
                        }
                        let last = (j["lastActivityAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? mtime
                        var s = all[host] ?? Session(sid: host, host: host, bundle: desktopApp,
                                                    cwd: j["cwd"] as? String ?? "", profileDir: dir,
                                                    status: .idle, seen: true, updated: last)
                        s.title = j["title"] as? String ?? s.title
                        if s.profileDir.isEmpty { s.profileDir = dir }
                        if last > s.updated { s.updated = last }
                        found.append((last, s))
                    }
                }
            }
        }
        for (_, s) in found {
            if all[s.sid] == nil { changed = true }
            all[s.sid] = s
        }
        // Fill empty keys with the most recently active sessions.
        for (_, s) in found.sorted(by: { $0.0 > $1.0 }) where !slots.contains(s.sid) {
            guard let i = slots.firstIndex(where: { $0 == nil }) else { break }
            slots[i] = s.sid
            changed = true
        }
        if changed { onChange?() }
    }

    func expire() {
        let cutoff = Date().addingTimeInterval(-12 * 3600)
        var changed = false
        // A session that died mid-turn sends no Stop; don't let it hold the ring blue.
        let staleWork = Date().addingTimeInterval(-45 * 60)
        for (sid, s) in all where s.status == .working && s.updated < staleWork {
            all[sid]?.status = .idle
            log("session \(sid.prefix(14)) working -> idle (no events for 45 min)")
            changed = true
        }
        for (sid, s) in all where s.updated < cutoff {
            all[sid] = nil
            if let i = slots.firstIndex(of: sid) { slots[i] = nil }
            changed = true
        }
        if changed { onChange?() }
    }

    func markSeen(_ sid: String) {
        guard var s = all[sid], s.status == .done, !s.seen else { return }
        s.seen = true
        all[sid] = s
        onChange?()
    }

    func session(inSlot i: Int) -> Session? { slots[i].flatMap { all[$0] } }

    // needs you > working > done (unseen) > nothing
    var aggregate: Status? {
        let st = all.values
        if st.contains(where: { $0.status == .blocked }) { return .blocked }
        if st.contains(where: { $0.status == .working }) { return .working }
        if st.contains(where: { $0.status == .done && !$0.seen }) { return .done }
        return nil
    }
}

// MARK: - Lighting

struct Light { var e: Int; var b: Double; var s: Double; var c: Int }

func light(for status: Status?, seen: Bool = false) -> Light {
    switch status {
    case .blocked: return Light(e: 1, b: 1, s: 0, c: 0xFFAA00)
    case .working: return Light(e: 4, b: 1, s: 0.35, c: 0x2277FF)
    case .done: return seen ? Light(e: 1, b: 0.25, s: 0, c: 0xFFFFFF) : Light(e: 1, b: 1, s: 0, c: 0x22CC55)
    case .idle: return Light(e: 1, b: 0.25, s: 0, c: 0xFFFFFF)
    case nil: return Light(e: 0, b: 0, s: 0, c: 0)
    }
}

func fmt(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(d) }

func ringMessage(_ l: Light) -> String {
    "{\"method\":\"v.oai.rgbcfg\",\"params\":{\"ambient\":{\"e\":\(l.e),\"b\":\(fmt(l.b)),\"s\":\(fmt(l.s)),\"m\":0,\"c\":\(l.c)},\"keys\":{\"e\":0,\"b\":0,\"s\":0,\"m\":0,\"c\":0}}}"
}

func keysMessage(_ lights: [Light]) -> String {
    let items = lights.enumerated().map { i, l in
        "{\"id\":\(i),\"c\":\(l.c),\"b\":\(fmt(l.b)),\"e\":\(l.e),\"s\":\(fmt(l.s))}"
    }
    return "{\"method\":\"v.oai.thstatus\",\"params\":[\(items.joined(separator: ","))]}"
}

// MARK: - Pad (IOKit HID)

let kVendor = 0x303A, kProduct = 0x8360, kUsagePage = 0xFF00

final class Pad {
    private let manager: IOHIDManager
    private(set) var device: IOHIDDevice?
    private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var pending = Data()
    private var lastFailure = ""
    var enabled = true
    var onMessage: (([String: Any]) -> Void)?
    var onConnect: (() -> Void)?
    var onDisconnect: (() -> Void)?

    init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey: kVendor, kIOHIDProductIDKey: kProduct, kIOHIDPrimaryUsagePageKey: kUsagePage,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    var connected: Bool { device != nil }

    func tryConnect() {
        guard enabled, device == nil else { return }
        guard let set = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let dev = set.first else {
            noteFailure("pad not found (unplugged, or on Bluetooth only)")
            return
        }
        // Seize: while ClaudePad holds the pad, no other app (the ChatGPT /
        // Codex app included) receives its input. Claude only.
        let r = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard r == kIOReturnSuccess else {
            switch UInt32(bitPattern: r) {
            case 0xE00002C5: noteFailure("pad busy: another app has seized it \(hex(r)); retrying")
            case 0xE00002C1, 0xE00002E2: noteFailure("pad open refused: grant Input Monitoring \(hex(r))")
            default: noteFailure("pad open failed \(hex(r))")
            }
            return
        }
        device = dev
        lastFailure = ""
        pending.removeAll()
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(dev, inputBuffer, 64, { ctx, _, _, _, _, report, length in
            guard let ctx else { return }
            Unmanaged<Pad>.fromOpaque(ctx).takeUnretainedValue().onReport(report, Int(length))
        }, ctx)
        IOHIDDeviceRegisterRemovalCallback(dev, { ctx, _, _ in
            guard let ctx else { return }
            let pad = Unmanaged<Pad>.fromOpaque(ctx).takeUnretainedValue()
            log("pad removed")
            pad.drop(close: false)
        }, ctx)
        log("pad connected")
        onConnect?()
    }

    func drop(close: Bool = true) {
        guard let dev = device else { return }
        device = nil
        IOHIDDeviceRegisterInputReportCallback(dev, inputBuffer, 64, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(dev, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        if close { IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) }
        onDisconnect?()
    }

    private func noteFailure(_ message: String) {
        if message != lastFailure { log(message); lastFailure = message }
    }

    private func onReport(_ report: UnsafeMutablePointer<UInt8>, _ length: Int) {
        // macOS delivers numbered reports with the id in byte 0.
        guard length >= 3, report[0] == 6 else { return }
        let channel = report[1], n = Int(report[2])
        guard channel == 2, n <= 61, 3 + n <= length else { return }
        pending.append(report + 3, count: n)
        while let nl = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<nl]
            pending = Data(pending[(nl + 1)...])
            if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                onMessage?(obj)
            } else if let s = String(data: line, encoding: .utf8) {
                log("pad sent non-JSON: \(s.prefix(120))")
            }
        }
        if pending.count > 65536 { pending.removeAll() }
    }

    func send(_ json: String) {
        guard let dev = device else { return }
        let bytes = Array(json.utf8)
        var offset = 0
        while offset < bytes.count {
            let n = min(61, bytes.count - offset)
            var report = [UInt8](repeating: 0, count: 64)
            report[0] = 6; report[1] = 2; report[2] = UInt8(n)
            report.replaceSubrange(3..<(3 + n), with: bytes[offset..<(offset + n)])
            let r = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 6, report, 64)
            if r != kIOReturnSuccess { log("pad write failed \(hex(r))"); return }
            offset += n
        }
    }
}

// MARK: - Daemon

final class Daemon {
    let pad = Pad()
    let config = Config()
    let sessions = Sessions()
    var holds: [String: (KeyCombo, Timer?)] = [:]
    var releaseTaps: [String: KeyCombo] = [:]
    var lastLighting = ""
    var socketSource: DispatchSourceRead?
    var lastJoySector: Int?

    func start() {
        try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        config.reloadIfChanged()
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        log("daemon start; accessibility \(trusted ? "granted" : "MISSING (keys will not be sent)")")
        pad.onMessage = { [weak self] in self?.onPadMessage($0) }
        pad.onConnect = { [weak self] in self?.lastLighting = ""; self?.render() }
        pad.onDisconnect = { [weak self] in self?.releaseHolds() }
        sessions.onChange = { [weak self] in self?.render() }
        openSocket()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
        sessions.scanDesktopStores()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.sessions.scanDesktopStores() }
        tick()
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in self?.shutdown() }
            src.resume()
            signalSources.append(src)
        }
    }
    var signalSources: [DispatchSourceSignal] = []

    func shutdown() {
        log("daemon stopping")
        releaseHolds()
        blank()
        pad.drop()
        unlink(socketPath)
        exit(0)
    }

    func blank() {
        pad.send(keysMessage(Array(repeating: light(for: nil), count: 6)))
        pad.send(ringMessage(light(for: nil)))
        lastLighting = ""
    }

    func tick() {
        pad.tryConnect()
        sessions.expire()
    }

    // MARK: status socket

    func openSocket() {
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else { log("socket() failed"); return }
        let ok = withSockaddr(socketPath) { sa, len in bind(fd, sa, len) }
        guard ok == 0 else { log("bind \(socketPath) failed: \(errno)"); return }
        chmod(socketPath, 0o600)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in
            var buf = [UInt8](repeating: 0, count: 8192)
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { return }
            let data = Data(buf[0..<n])
            if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                var m: [String: String] = [:]
                for (k, v) in obj { m[k] = v as? String ?? "\(v)" }
                if m["cmd"] == "focus", let n = Int(m["slot"] ?? "") { self?.focusSlot(n - 1); return }
                self?.sessions.handle(m)
            }
        }
        src.resume()
        socketSource = src
    }

    // MARK: lights

    func render() {
        var keyLights: [Light] = []
        for i in 0..<6 {
            if let s = sessions.session(inSlot: i) { keyLights.append(light(for: s.status, seen: s.seen)) }
            else { keyLights.append(light(for: nil)) }
        }
        let ring = light(for: sessions.aggregate)
        let k = keysMessage(keyLights), r = ringMessage(ring)
        writeState()
        guard pad.connected, k + r != lastLighting else { return }
        lastLighting = k + r
        pad.send(k)
        pad.send(r)
    }

    func writeState() {
        let slotInfo: [[String: Any]] = (0..<6).map { i in
            guard let s = sessions.session(inSlot: i) else { return ["key": i + 1] }
            return ["key": i + 1, "status": s.status.rawValue, "seen": s.seen,
                    "cwd": s.cwd, "host": s.host, "app": s.bundle,
                    "profile": (s.profileDir as NSString).lastPathComponent, "title": s.title]
        }
        let state: [String: Any] = [
            "pad": pad.connected ? "connected" : "not connected",
            "ring": sessions.aggregate?.rawValue ?? "off",
            "sessions": sessions.all.count,
            "slots": slotInfo,
            "updated": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            FileManager.default.createFile(atPath: statePath, contents: data)
        }
    }

    // MARK: input

    func onPadMessage(_ obj: [String: Any]) {
        if obj["result"] != nil { return }   // write acknowledgement {"result":{"ok":1}}
        let method = (obj["method"] ?? obj["m"]) as? String
        let params = (obj["params"] ?? obj["p"]) as? [String: Any] ?? [:]
        switch method {
        case "v.oai.hid":
            let key = params["k"] as? String ?? ""
            let act = (params["act"] as? NSNumber)?.intValue ?? 0
            onInput(key, act: act)
        case "v.oai.rad":
            let a = (params["a"] as? NSNumber)?.doubleValue ?? 0
            let d = (params["d"] as? NSNumber)?.doubleValue ?? 0
            onJoystick(angle: a, distance: d)
        case "kb.pl":
            break   // sent once on connect (layer/profile announcement)
        default:
            log("pad message \(method ?? "?"): \(obj)")
        }
    }

    func onJoystick(angle: Double, distance: Double) {
        if distance <= 0.3 { lastJoySector = nil; return }
        if lastJoySector == nil && distance < 0.75 { return }
        let sector = Int((angle * 4).rounded()) % 4   // 0 = east, clockwise
        if sector == lastJoySector { return }
        lastJoySector = sector
        let names = ["JOY_RIGHT", "JOY_DOWN", "JOY_LEFT", "JOY_UP"]
        onInput(names[sector], act: 2)
    }

    func onInput(_ input: String, act: Int) {
        if act == 0 {
            endHold(input)
            // Toggle-style shortcuts (desktop dictation, Cmd+D) become
            // hold-to-talk: tap on press, tap again on release.
            if let combo = releaseTaps.removeValue(forKey: input) { tapKey(combo) }
            return
        }
        let isTick = input.hasPrefix("ENC_C") && input != "ENC_CLK" || input.hasPrefix("JOY_")
        if isTick ? act != 2 : act != 1 { return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard let (binding, profile) = config.binding(for: input, frontmost: front) else {
            log("\(input) act=\(act) unbound (front: \(front ?? "?"))")
            return
        }
        log("\(input) act=\(act) -> \(profile) (front: \(front ?? "?"))")
        switch binding {
        case .none:
            break
        case .open(let url):
            if let u = URL(string: url) { NSWorkspace.shared.open(u) }
        case .text(let text, let submit):
            typeText(text)
            if submit, let enter = parseCombo("return") {
                usleep(60_000)
                tapKey(enter)
            }
        case .slot:
            if act == 1, let digit = input.last?.wholeNumberValue { focusSlot(digit) }
        case .key(let combo, let hold, let repeats, let tapOnRelease):
            if tapOnRelease && act == 1 {
                tapKey(combo)
                releaseTaps[input] = combo
            } else if hold && act == 1 {
                beginHold(input, combo, repeats: repeats)
            } else {
                tapKey(combo)
            }
        }
    }

    func focusSlot(_ i: Int) {
        guard i >= 0, i < 6, let s = sessions.session(inSlot: i) else {
            log("top key \(i + 1): no session on this key")
            return
        }
        sessions.markSeen(s.sid)
        if s.host.hasPrefix("local_") {
            let link = "claude://code/continue?session=\(s.host)"
            if !s.profileDir.isEmpty, let pid = claudeAppPid(forProfile: s.profileDir) {
                NSRunningApplication(processIdentifier: pid)?.activate()
                if sendURL(link, toPid: pid) {
                    log("top key \(i + 1): opened \(s.host.prefix(14)) in Claude pid \(pid)")
                    return
                }
            }
            log("top key \(i + 1): no profile match for \(s.host.prefix(14)); using the default Claude copy")
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        } else if !s.bundle.isEmpty,
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: s.bundle).first {
            app.activate()
        }
    }

    func beginHold(_ input: String, _ combo: KeyCombo, repeats: Bool) {
        endHold(input)
        postKey(combo, down: true)
        var timer: Timer?
        if repeats {
            // Terminal apps never see key-up, so Claude Code's push-to-talk
            // tracks a held key by its auto-repeat. Imitate the OS repeat.
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                postKey(combo, down: true, autorepeat: true)
            }
            timer?.fireDate = Date().addingTimeInterval(0.25)
        }
        holds[input] = (combo, timer)
    }

    func endHold(_ input: String) {
        guard let (combo, timer) = holds.removeValue(forKey: input) else { return }
        timer?.invalidate()
        postKey(combo, down: false)
    }

    func releaseHolds() {
        for input in Array(holds.keys) { endHold(input) }
    }
}

// MARK: - Probe and status

func runProbe(seconds: Double) {
    let pad = Pad()
    var count = 0
    pad.onConnect = {
        log("probe: connected; ring purple for 2 s, then off. Press keys and turn the dial.")
        pad.send(ringMessage(Light(e: 1, b: 0.6, s: 0, c: 0xAA55FF)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { pad.send(ringMessage(light(for: nil))) }
    }
    pad.onMessage = { obj in count += 1; log("probe: \(obj)") }
    pad.tryConnect()
    if !pad.connected { log("probe: could not open the pad"); exit(1) }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        log("probe: done, \(count) message(s)")
        pad.send(ringMessage(light(for: nil)))
        pad.drop()
        exit(0)
    }
    RunLoop.main.run()
}

// MARK: - Entry

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "hook":
    runHook()
case "probe":
    runProbe(seconds: args.count > 2 ? Double(args[2]) ?? 15 : 15)
case "focus":
    // claudepad focus <1-6>: act as if that top key were pressed (testing)
    let n = args.count > 2 ? args[2] : "1"
    if let d = try? JSONSerialization.data(withJSONObject: ["cmd": "focus", "slot": n]) { sendDatagram(d) }
case "status":
    if let d = FileManager.default.contents(atPath: statePath), let s = String(data: d, encoding: .utf8) {
        print(s)
    } else {
        print("no state yet: is the daemon running? (launchctl print gui/\(getuid())/app.claudepad)")
    }
case "request-access":
    // A background agent cannot show the system Accessibility prompt, so this
    // runs briefly as a foreground app (open ClaudePad.app --args request-access)
    // to put ClaudePad in the Accessibility list, then restarts the daemon once granted.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate(ignoringOtherApps: true)
    let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    log("request-access: accessibility \(trusted ? "already granted" : "prompt shown")")
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) { exit(0) }
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
        guard AXIsProcessTrusted() else { return }
        log("request-access: granted; restarting the daemon")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", "-k", "gui/\(getuid())/app.claudepad"]
        try? p.run(); p.waitUntilExit()
        exit(0)
    }
    app.run()
case "daemon":
    logToStderr = false
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let daemon = Daemon()
    daemon.start()
    app.run()
default:
    print("usage: claudepad daemon | hook | probe [seconds] | status | focus <1-6> | request-access")
    exit(2)
}
