// Option + home row keys for Rift.
//
// hrm swallows A S D F J K L ; and, when a press turns out to be a tap, types
// the key again at the session level. Rift listens one level lower (HID), so it
// never sees those presses. Carbon hotkeys do. When Rift does see a press (a
// keyboard that hrm ignores), it consumes the event and nothing fires twice.
//
// In password fields macOS withholds hotkeys that have only Option and would type a
// character, so there Karabiner runs the bindings (second rule in karabiner.json).
//
// Rift starts this through run_on_start; it exits when Rift does.
// Build: swiftc -O -o ~/.config/rift/homerow-keys ~/.config/rift/homerow-keys.swift

import AppKit
import Carbon
import Foundation

let cli = ProcessInfo.processInfo.environment["RIFT_CLI"] ?? "/opt/homebrew/bin/rift-cli"

// Same order as workspace_names in config.toml.
let names = Array("ABCDEFGIMNOPQRSTUVWXYZ123456789").map(String.init)
func index(_ name: String) -> String { String(names.firstIndex(of: name)!) }

let alt = optionKey
let altShift = optionKey | shiftKey

let bindings: [(key: Int, mods: Int, args: [String])] = [
    (kVK_ANSI_A, alt, ["workspace", "switch", index("A")]),
    (kVK_ANSI_S, alt, ["workspace", "switch", index("S")]),
    (kVK_ANSI_D, alt, ["workspace", "switch", index("D")]),
    (kVK_ANSI_F, alt, ["workspace", "switch", index("F")]),
    (kVK_ANSI_J, alt, ["window", "focus", "down"]),
    (kVK_ANSI_K, alt, ["window", "focus", "up"]),
    (kVK_ANSI_L, alt, ["window", "focus", "right"]),
    (kVK_ANSI_S, altShift, ["workspace", "move-window", index("S")]),
    (kVK_ANSI_D, altShift, ["workspace", "move-window", index("D")]),
    (kVK_ANSI_F, altShift, ["workspace", "move-window", index("F")]),
    (kVK_ANSI_J, altShift, ["layout", "move-node", "down"]),
    (kVK_ANSI_K, altShift, ["layout", "move-node", "up"]),
    (kVK_ANSI_L, altShift, ["layout", "move-node", "right"]),
    (kVK_ANSI_Semicolon, altShift, ["binding-mode", "service"]),
]

func run(_ args: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: cli)
    process.arguments = ["execute"] + args
    do { try process.run() } catch { FileHandle.standardError.write(Data("\(cli): \(error)\n".utf8)) }
}

let parent = getppid()
let parentExit = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
parentExit.setEventHandler { exit(0) }
parentExit.resume()

var pressed = EventTypeSpec(
    eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
InstallEventHandler(
    GetEventDispatcherTarget(),
    { _, event, _ in
        var id = EventHotKeyID()
        GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id)
        run(bindings[Int(id.id)].args)
        return noErr
    }, 1, &pressed, nil, nil)

for (i, binding) in bindings.enumerated() {
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
        UInt32(binding.key), UInt32(binding.mods), EventHotKeyID(signature: 0x5249_4654, id: UInt32(i)),
        GetEventDispatcherTarget(), 0, &ref)
    if status != noErr {
        FileHandle.standardError.write(Data("hotkey \(binding.args) not registered: \(status)\n".utf8))
    }
}

#if TEST
    // Deliver every hotkey to our own handler without touching the keyboard.
    for i in bindings.indices {
        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var id = EventHotKeyID(signature: 0x5249_4654, id: UInt32(i))
        SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(event, GetEventDispatcherTarget())
    }
#endif

NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
