// Rift's Option bindings as Carbon hotkeys, for the presses Rift cannot see:
//   - hrm swallows A S D F J K L ; and, when a press turns out to be a tap,
//     types the key again at the session level, above the HID level where Rift
//     listens;
//   - Secure Event Input (password fields) hides every key from Rift.
//
// Carbon hotkeys get both. When Rift does see a press, it consumes the event, so
// nothing fires twice. Keep the list in sync with [keys] in config.toml.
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

let keyCodes: [String: Int] = [
    "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E,
    "F": kVK_ANSI_F, "G": kVK_ANSI_G, "I": kVK_ANSI_I, "M": kVK_ANSI_M, "N": kVK_ANSI_N,
    "O": kVK_ANSI_O, "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S,
    "T": kVK_ANSI_T, "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
    "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
    "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8,
    "9": kVK_ANSI_9,
]

typealias Binding = (key: Int, mods: Int, args: [String])

let serviceMode = ["binding-mode", "service"]

let bindings: [Binding] =
    names.map { (keyCodes[$0]!, alt, ["workspace", "switch", index($0)]) }
    + names.filter { $0 != "A" }.map { (keyCodes[$0]!, altShift, ["workspace", "move-window", index($0)]) }
    + [
        (kVK_ANSI_H, alt, ["window", "focus", "left"]),
        (kVK_ANSI_J, alt, ["window", "focus", "down"]),
        (kVK_ANSI_K, alt, ["window", "focus", "up"]),
        (kVK_ANSI_L, alt, ["window", "focus", "right"]),
        (kVK_ANSI_H, altShift, ["layout", "move-node", "left"]),
        (kVK_ANSI_J, altShift, ["layout", "move-node", "down"]),
        (kVK_ANSI_K, altShift, ["layout", "move-node", "up"]),
        (kVK_ANSI_L, altShift, ["layout", "move-node", "right"]),
        (kVK_LeftArrow, altShift, ["layout", "join-window", "left"]),
        (kVK_DownArrow, altShift, ["layout", "join-window", "down"]),
        (kVK_UpArrow, altShift, ["layout", "join-window", "up"]),
        (kVK_RightArrow, altShift, ["layout", "join-window", "right"]),
        (kVK_ANSI_Slash, alt, ["layout", "toggle-orientation"]),
        (kVK_ANSI_Comma, alt, ["layout", "toggle-stack"]),
        (kVK_ANSI_Minus, alt, ["window", "resize-shrink", "--orientation", "smart"]),
        (kVK_ANSI_Equal, alt, ["window", "resize-grow", "--orientation", "smart"]),
        (kVK_Space, altShift, ["window", "toggle-float"]),
        (kVK_Tab, alt, ["workspace", "last"]),
        (kVK_Tab, altShift, ["display", "move-workspace", "--direction", "right", "--wrap-around"]),
        (kVK_ANSI_Semicolon, altShift, serviceMode),
    ]

func run(_ args: [String]) {
    // Rift could not see the key that leaves the mode.
    if args == serviceMode && IsSecureEventInputEnabled() { return }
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
