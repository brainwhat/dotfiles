// hrm: home row mods for macOS through a CGEventTap.
//
// Karabiner-Elements and kanata both type through the Karabiner DriverKit
// virtual keyboard, which needs at least a second after every wake before it
// accepts input. An event tap needs no driver and keeps running through sleep,
// so these mods work the moment the lid opens.
//
// Behaviour matches the old Karabiner rule:
//   - release a home row key before the threshold with nothing pressed in
//     between: it types its letter;
//   - press any other key before the threshold: the home row key types its
//     letter first, then the other key goes through (fast rolls stay letters);
//   - hold it past the threshold: it becomes its modifier until released;
//   - press several home row keys within the chord window (k+l): they decide
//     together, so holding them gives several modifiers at once (shift+cmd).
//
// Keys from keyboards in `ignoredDevices` pass through untouched.
// Typing in Secure Event Input (password fields, lock screen) never reaches the
// tap. There secure-input.swift switches on the home row rule in Karabiner.
//
// Build and test: ~/.config/hrm/build.sh [test]

import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import IOKit.hid

// MARK: - Configuration

let holdThreshold: TimeInterval = 0.135  // Karabiner basic.to_if_held_down_threshold_milliseconds
let chordWindow: TimeInterval = 0.050  // Karabiner basic.simultaneous_threshold_milliseconds

struct Mod: Equatable {
    let keycode: CGKeyCode  // virtual keycode of the modifier key
    let generic: UInt64  // CGEventFlags bit
    let device: UInt64  // NX_DEVICE*KEYMASK bit (left or right side)
}

let lCtrl = Mod(keycode: 59, generic: CGEventFlags.maskControl.rawValue, device: 0x0000_0001)
let lShift = Mod(keycode: 56, generic: CGEventFlags.maskShift.rawValue, device: 0x0000_0002)
let rShift = Mod(keycode: 60, generic: CGEventFlags.maskShift.rawValue, device: 0x0000_0004)
let lCmd = Mod(keycode: 55, generic: CGEventFlags.maskCommand.rawValue, device: 0x0000_0008)
let rCmd = Mod(keycode: 54, generic: CGEventFlags.maskCommand.rawValue, device: 0x0000_0010)
let lOpt = Mod(keycode: 58, generic: CGEventFlags.maskAlternate.rawValue, device: 0x0000_0020)
let rOpt = Mod(keycode: 61, generic: CGEventFlags.maskAlternate.rawValue, device: 0x0000_0040)
let rCtrl = Mod(keycode: 62, generic: CGEventFlags.maskControl.rawValue, device: 0x0000_2000)

// Virtual keycodes name physical positions, so the mods also work in other layouts.
let homeRow: [CGKeyCode: Mod] = [
    0: lCtrl,  // a
    1: lCmd,  // s
    2: lShift,  // d
    3: lOpt,  // f
    38: rOpt,  // j
    40: rShift,  // k
    37: rCmd,  // l
    41: rCtrl,  // ;
]

// HID keyboard usages of the same keys, used to tell which device a press came from.
let hidUsage: [CGKeyCode: UInt32] = [
    0: 0x04, 1: 0x16, 2: 0x07, 3: 0x09, 38: 0x0D, 40: 0x0E, 37: 0x0F, 41: 0x33,
]

// Keyboards that do home row mods in their own firmware (ZMK's default VID/PID).
let ignoredDevices: [(vendor: Int, product: Int)] = [(0x1d50, 0x615e)]

// Modifier bits of a physical event that synthetic events must carry over.
let physicalMask: UInt64 =
    CGEventFlags.maskAlphaShift.rawValue | CGEventFlags.maskShift.rawValue
    | CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
    | CGEventFlags.maskCommand.rawValue
    | 0x0000_0001 | 0x0000_0002 | 0x0000_0004 | 0x0000_0008 | 0x0000_0010 | 0x0000_0020
    | 0x0000_0040 | 0x0000_2000

// MARK: - Decision logic (no system calls, unit tested by `build.sh test`)

enum Synth: Equatable {
    case key(CGKeyCode, down: Bool, flags: UInt64)
    case modifier(CGKeyCode, flags: UInt64)  // flagsChanged with the resulting flags
}

enum Original: Equatable {
    case pass  // let the physical event through, with active mods added
    case drop  // swallow it
    case postAfter  // swallow it and repost it after the synthetic events
}

struct Decision: Equatable {
    var synth: [Synth] = []
    var original: Original = .pass
}

struct Engine {
    enum State: Equatable {
        case pending  // down, not yet decided
        case held  // acting as its modifier
        case tapped  // letter already typed, waiting for the physical key-up
        case passthrough  // from an ignored device
    }

    private(set) var states: [CGKeyCode: State] = [:]
    // Undecided keys in press order. Keys pressed within `chordWindow` of the
    // first one form a chord and turn into modifiers together.
    private var pendingKeys: [(code: CGKeyCode, time: TimeInterval)] = []

    var pending: [CGKeyCode] { pendingKeys.map(\.code) }

    // When the oldest undecided key, and its chord, become modifiers.
    var holdDeadline: TimeInterval? { pendingKeys.first.map { $0.time + holdThreshold } }

    var activeFlags: UInt64 {
        var flags: UInt64 = 0
        for (code, state) in states where state == .held {
            let mod = homeRow[code]!
            flags |= mod.generic | mod.device
        }
        return flags
    }

    // Type the first `count` undecided keys as letters, in press order.
    private mutating func tapPending(first count: Int, phys: UInt64) -> [Synth] {
        let keys = pendingKeys.prefix(count).map(\.code)
        pendingKeys.removeFirst(count)
        let flags = phys | activeFlags
        var synth: [Synth] = []
        for code in keys {
            states[code] = .tapped
            synth += [.key(code, down: true, flags: flags), .key(code, down: false, flags: flags)]
        }
        return synth
    }

    mutating func keyDown(
        _ code: CGKeyCode, at time: TimeInterval, isRepeat: Bool, phys: UInt64,
        fromIgnoredDevice: () -> Bool
    ) -> Decision {
        if homeRow[code] != nil {
            if let state = states[code] {
                // Auto-repeat of a key we already track.
                return Decision(original: state == .passthrough ? .pass : .drop)
            }
            if isRepeat {
                return Decision()
            }
            if fromIgnoredDevice() {
                states[code] = .passthrough
                return Decision()
            }
            var synth: [Synth] = []
            if let first = pendingKeys.first, time - first.time > chordWindow {
                // Too late to join a chord: a roll, so the earlier keys are letters.
                synth = tapPending(first: pendingKeys.count, phys: phys)
            }
            states[code] = .pending
            pendingKeys.append((code, time))
            return Decision(synth: synth, original: .drop)
        }
        if !pendingKeys.isEmpty {
            return Decision(synth: tapPending(first: pendingKeys.count, phys: phys), original: .postAfter)
        }
        return Decision()
    }

    mutating func keyUp(_ code: CGKeyCode, phys: UInt64) -> Decision {
        guard homeRow[code] != nil, let state = states[code] else {
            return Decision()
        }
        switch state {
        case .passthrough:
            states[code] = nil
            return Decision()
        case .tapped:
            states[code] = nil
            return Decision(original: .drop)
        case .pending:
            // Released early: it and every key pressed before it are letters.
            // Keys pressed after it stay undecided.
            let index = pendingKeys.firstIndex { $0.code == code }!
            let synth = tapPending(first: index + 1, phys: phys)
            states[code] = nil
            return Decision(synth: synth, original: .drop)
        case .held:
            states[code] = nil
            return Decision(
                synth: [.modifier(homeRow[code]!.keycode, flags: phys | activeFlags)],
                original: .drop)
        }
    }

    mutating func holdTimerFired(now: TimeInterval, phys: UInt64) -> [Synth] {
        guard let deadline = holdDeadline, now >= deadline - 0.001 else { return [] }
        let keys = pendingKeys.map(\.code)
        pendingKeys = []
        var synth: [Synth] = []
        for code in keys {
            states[code] = .held
            synth.append(.modifier(homeRow[code]!.keycode, flags: phys | activeFlags))
        }
        return synth
    }

    // Drop a key whose key-up never arrived (Secure Event Input, tap disabled).
    // A pending key types nothing: it may have been pressed in a password field.
    mutating func forget(_ code: CGKeyCode, phys: UInt64) -> [Synth] {
        guard let state = states.removeValue(forKey: code) else { return [] }
        pendingKeys.removeAll { $0.code == code }
        if state == .held {
            return [.modifier(homeRow[code]!.keycode, flags: phys | activeFlags)]
        }
        return []
    }

    mutating func releaseAll(phys: UInt64) -> [Synth] {
        states.keys.sorted().flatMap { forget($0, phys: phys) }
    }

    var trackedKeys: [CGKeyCode] { Array(states.keys) }
}

// MARK: - Device source (which keyboard a press came from)

final class DeviceWatcher {
    private let lock = NSLock()
    private var downOnIgnored = Set<UInt32>()
    private var downOnOther = Set<UInt32>()
    private var ignoredConnected = 0
    private var manager: IOHIDManager?
    private let watched = Set(hidUsage.values)

    static func isIgnored(_ device: IOHIDDevice) -> Bool {
        let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? -1
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? -1
        return ignoredDevices.contains { $0.vendor == vendor && $0.product == product }
    }

    func start() {
        let thread = Thread { [self] in
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = manager
            IOHIDManagerSetDeviceMatching(
                manager,
                [
                    kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                    kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
                ] as CFDictionary)
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(
                manager,
                { context, _, _, device in
                    Unmanaged<DeviceWatcher>.fromOpaque(context!).takeUnretainedValue()
                        .deviceChanged(device, delta: 1)
                }, context)
            IOHIDManagerRegisterDeviceRemovalCallback(
                manager,
                { context, _, _, device in
                    Unmanaged<DeviceWatcher>.fromOpaque(context!).takeUnretainedValue()
                        .deviceChanged(device, delta: -1)
                }, context)
            IOHIDManagerRegisterInputValueCallback(
                manager,
                { context, _, _, value in
                    Unmanaged<DeviceWatcher>.fromOpaque(context!).takeUnretainedValue()
                        .received(value)
                }, context)
            IOHIDManagerScheduleWithRunLoop(
                manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            log("keyboard monitor open: \(result == kIOReturnSuccess ? "ok" : String(result))")
            CFRunLoopRun()
        }
        thread.name = "hrm-devices"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func deviceChanged(_ device: IOHIDDevice, delta: Int) {
        guard Self.isIgnored(device) else { return }
        lock.lock()
        ignoredConnected = max(0, ignoredConnected + delta)
        let count = ignoredConnected
        lock.unlock()
        log("ignored keyboard \(delta > 0 ? "connected" : "disconnected") (\(count) present)")
    }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad else { return }
        let usage = IOHIDElementGetUsage(element)
        guard watched.contains(usage) else { return }
        let down = IOHIDValueGetIntegerValue(value) != 0
        let ignored = Self.isIgnored(IOHIDElementGetDevice(element))
        lock.lock()
        if ignored {
            if down { downOnIgnored.insert(usage) } else { downOnIgnored.remove(usage) }
        } else {
            if down { downOnOther.insert(usage) } else { downOnOther.remove(usage) }
        }
        lock.unlock()
    }

    // The HID value and the CGEvent travel separate paths, so give the HID
    // side up to 5 ms to catch up. Only ever waits while an ignored keyboard is
    // connected.
    func pressCameFromIgnoredDevice(_ code: CGKeyCode) -> Bool {
        guard let usage = hidUsage[code] else { return false }
        let deadline = Date().addingTimeInterval(0.005)
        repeat {
            lock.lock()
            let connected = ignoredConnected
            let onOther = downOnOther.contains(usage)
            let onIgnored = downOnIgnored.contains(usage)
            lock.unlock()
            if connected == 0 || onOther { return false }
            if onIgnored { return true }
            usleep(200)
        } while Date() < deadline
        return false
    }
}

// MARK: - Logging

let logFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return formatter
}()

func log(_ message: String) {
    print("[\(logFormatter.string(from: Date()))] \(message)")
}

#if TEST

    // MARK: - Tests

    var failures = 0

    func expect<T: Equatable>(_ actual: T, _ expected: T, _ name: String, line: Int = #line) {
        if actual != expected {
            failures += 1
            print("FAIL \(name) (line \(line))\n  got:      \(actual)\n  expected: \(expected)")
        }
    }

    let none: UInt64 = 0
    let ctrl = lCtrl.generic | lCtrl.device
    let cmd = lCmd.generic | lCmd.device
    let opt = lOpt.generic | lOpt.device
    let shift = lShift.generic | lShift.device
    let a: CGKeyCode = 0, s: CGKeyCode = 1, d: CGKeyCode = 2, f: CGKeyCode = 3
    let k: CGKeyCode = 40, l: CGKeyCode = 37
    let t: CGKeyCode = 17, c: CGKeyCode = 8

    func down(
        _ e: inout Engine, _ code: CGKeyCode, at time: TimeInterval, phys: UInt64 = 0,
        isRepeat: Bool = false, ignored: Bool = false
    ) -> Decision {
        e.keyDown(code, at: time, isRepeat: isRepeat, phys: phys, fromIgnoredDevice: { ignored })
    }

    // Fires the hold timer as the runtime would: at the engine's deadline.
    func hold(_ e: inout Engine, phys: UInt64 = 0) -> [Synth] {
        guard let deadline = e.holdDeadline else { return [] }
        return e.holdTimerFired(now: deadline, phys: phys)
    }

    func tap(_ code: CGKeyCode, _ flags: UInt64 = 0) -> [Synth] {
        [.key(code, down: true, flags: flags), .key(code, down: false, flags: flags)]
    }

    do {  // tap alone types the letter on release
        var e = Engine()
        expect(down(&e, a, at: 0), Decision(original: .drop), "tap: down")
        expect(e.pending, [a], "tap: pending")
        expect(e.keyUp(a, phys: none), Decision(synth: tap(a), original: .drop), "tap: up")
        expect(e.trackedKeys.isEmpty, true, "tap: clean")
    }

    do {  // roll a -> s (outside the chord window) stays letters, in order, once each
        var e = Engine()
        _ = down(&e, a, at: 0)
        expect(down(&e, s, at: 0.070), Decision(synth: tap(a), original: .drop), "roll: s down types a")
        expect(e.keyUp(a, phys: none), Decision(original: .drop), "roll: a up silent")
        expect(e.keyUp(s, phys: none), Decision(synth: tap(s), original: .drop), "roll: s up types s")
        expect(e.trackedKeys.isEmpty, true, "roll: clean")
    }

    do {  // fast roll inside the chord window, released before the threshold: letters
        var e = Engine()
        _ = down(&e, a, at: 0)
        expect(down(&e, s, at: 0.030), Decision(original: .drop), "fast roll: s joins chord")
        expect(e.keyUp(a, phys: none), Decision(synth: tap(a), original: .drop), "fast roll: a up types a")
        expect(e.pending, [s], "fast roll: s still undecided")
        expect(e.keyUp(s, phys: none), Decision(synth: tap(s), original: .drop), "fast roll: s up types s")
        expect(e.trackedKeys.isEmpty, true, "fast roll: clean")
    }

    do {  // chord released in reverse order: both letters, in press order
        var e = Engine()
        _ = down(&e, a, at: 0)
        _ = down(&e, s, at: 0.020)
        expect(e.keyUp(s, phys: none), Decision(synth: tap(a) + tap(s), original: .drop),
               "reverse: s up types a then s")
        expect(e.keyUp(a, phys: none), Decision(original: .drop), "reverse: a up silent")
        expect(e.trackedKeys.isEmpty, true, "reverse: clean")
    }

    do {  // k+l chord held: shift and cmd together
        var e = Engine()
        _ = down(&e, k, at: 0)
        _ = down(&e, l, at: 0.030)
        expect(e.holdDeadline, holdThreshold, "chord: deadline from first key")
        let rs = rShift.generic | rShift.device, rc = rCmd.generic | rCmd.device
        expect(hold(&e), [.modifier(60, flags: rs), .modifier(54, flags: rs | rc)], "chord: shift+cmd down")
        expect(down(&e, c, at: 0.200), Decision(), "chord: c passes")
        expect(e.activeFlags, rs | rc, "chord: shift+cmd on c")
        expect(e.keyUp(k, phys: none), Decision(synth: [.modifier(60, flags: rc)], original: .drop),
               "chord: shift up keeps cmd")
        expect(e.keyUp(l, phys: none), Decision(synth: [.modifier(54, flags: none)], original: .drop),
               "chord: cmd up")
    }

    do {  // a+s+d three-key chord
        var e = Engine()
        _ = down(&e, a, at: 0)
        _ = down(&e, s, at: 0.010)
        _ = down(&e, d, at: 0.040)
        _ = hold(&e)
        expect(e.activeFlags, ctrl | cmd | shift, "triple chord: ctrl+cmd+shift")
    }

    do {  // chord interrupted by a normal key: letters, in order, then the key
        var e = Engine()
        _ = down(&e, k, at: 0)
        _ = down(&e, l, at: 0.020)
        expect(down(&e, t, at: 0.060), Decision(synth: tap(k) + tap(l), original: .postAfter),
               "chord+t: k l then t")
        expect(e.activeFlags, none, "chord+t: no mods")
    }

    do {  // a key later than the chord window ends the chord: earlier keys are letters
        var e = Engine()
        _ = down(&e, a, at: 0)
        _ = down(&e, s, at: 0.020)
        expect(down(&e, d, at: 0.080), Decision(synth: tap(a) + tap(s), original: .drop),
               "late third: a s typed")
        expect(e.pending, [d], "late third: d undecided")
        expect(e.holdDeadline, 0.080 + holdThreshold, "late third: d's own deadline")
    }

    do {  // a later key that is released early keeps the hold timer of the first
        var e = Engine()
        _ = down(&e, a, at: 0)
        _ = down(&e, s, at: 0.030)
        _ = e.keyUp(a, phys: none)
        expect(e.holdDeadline, 0.030 + holdThreshold, "after release: deadline from s")
        expect(hold(&e), [.modifier(55, flags: cmd)], "after release: s becomes cmd")
    }

    do {  // hold a then c: ctrl-c
        var e = Engine()
        _ = down(&e, a, at: 0)
        expect(hold(&e), [.modifier(59, flags: ctrl)], "hold: ctrl down")
        expect(down(&e, a, at: 0.300, isRepeat: true), Decision(original: .drop), "hold: repeat swallowed")
        expect(down(&e, c, at: 0.400), Decision(), "hold: c passes")
        expect(e.activeFlags, ctrl, "hold: ctrl active for c")
        expect(e.keyUp(c, phys: none), Decision(), "hold: c up")
        expect(e.keyUp(a, phys: none), Decision(synth: [.modifier(59, flags: none)], original: .drop),
               "hold: ctrl up")
        expect(e.activeFlags, none, "hold: released")
    }

    do {  // early timer does nothing; stale timer does nothing
        var e = Engine()
        _ = down(&e, a, at: 0)
        expect(e.holdTimerFired(now: 0.050, phys: none), [], "early timer")
        _ = e.keyUp(a, phys: none)
        expect(e.holdTimerFired(now: 1, phys: none), [], "stale timer")
    }

    do {  // stacked mods one after the other: hold f (opt), hold d (shift), tap s
        var e = Engine()
        _ = down(&e, f, at: 0)
        _ = hold(&e)
        _ = down(&e, d, at: 0.300)
        expect(hold(&e), [.modifier(56, flags: opt | shift)], "stack: shift down")
        _ = down(&e, s, at: 0.600)
        expect(e.keyUp(s, phys: none), Decision(synth: tap(s, opt | shift), original: .drop),
               "stack: opt-shift-s")
        expect(e.keyUp(d, phys: none), Decision(synth: [.modifier(56, flags: opt)], original: .drop),
               "stack: shift up keeps opt")
    }

    do {  // physical shift and caps lock carry into the typed letter
        var e = Engine()
        let phys = CGEventFlags.maskShift.rawValue | 0x2
        _ = down(&e, a, at: 0, phys: phys)
        expect(e.keyUp(a, phys: phys), Decision(synth: tap(a, phys), original: .drop), "shift-a")
    }

    do {  // ignored keyboard passes through, including repeats and key-up
        var e = Engine()
        expect(down(&e, a, at: 0, ignored: true), Decision(), "zmk: down passes")
        expect(down(&e, a, at: 0.5, isRepeat: true, ignored: true), Decision(), "zmk: repeat passes")
        expect(e.keyUp(a, phys: none), Decision(), "zmk: up passes")
        expect(e.trackedKeys.isEmpty, true, "zmk: clean")
    }

    do {  // a lost key-up releases a held mod and types nothing for a pending key
        var e = Engine()
        _ = down(&e, a, at: 0)
        _ = hold(&e)
        _ = down(&e, s, at: 0.300)
        expect(e.releaseAll(phys: none), [.modifier(59, flags: none)], "lost: release")
        expect(e.trackedKeys.isEmpty, true, "lost: clean")
        expect(e.pending, [], "lost: no pending")
    }

    print(failures == 0 ? "all tests passed" : "\(failures) test(s) failed")
    exit(failures == 0 ? 0 : 1)

#else

    // MARK: - Runtime

    setvbuf(stdout, nil, _IOLBF, 0)

    let marker: Int64 = 0x4852_4D21  // tags our own events: "HRM!"
    let eventSource = CGEventSource(stateID: .privateState)
    let devices = DeviceWatcher()

    var engine = Engine()
    var eventTap: CFMachPort?
    var holdTimer: Timer?
    var holdTimerDeadline: TimeInterval?
    var physicalFlags: UInt64 = 0
    var keyboardType: Int64 = 0

    func makeEvent(_ synth: Synth) -> CGEvent? {
        let event: CGEvent?
        switch synth {
        case let .key(code, down, flags):
            event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
            event?.flags = CGEventFlags(rawValue: flags)
        case let .modifier(code, flags):
            event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: true)
            event?.type = .flagsChanged
            event?.flags = CGEventFlags(rawValue: flags)
        }
        event?.setIntegerValueField(.eventSourceUserData, value: marker)
        event?.setIntegerValueField(.keyboardEventKeyboardType, value: keyboardType)
        return event
    }

    // Synthetic events enter after the HID tap, at the session level, so they
    // never change the hardware modifier state of later physical events.
    func post(_ synths: [Synth]) {
        for synth in synths {
            makeEvent(synth)?.post(tap: .cgSessionEventTap)
        }
    }

    func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func syncHoldTimer() {
        let deadline = engine.holdDeadline
        if deadline == holdTimerDeadline { return }
        holdTimer?.invalidate()
        holdTimer = nil
        holdTimerDeadline = deadline
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(0, deadline - uptime()), repeats: false) { _ in
            holdTimerDeadline = nil
            post(engine.holdTimerFired(now: uptime(), phys: physicalFlags))
            syncHoldTimer()
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    func addActiveFlags(_ event: CGEvent) {
        let active = engine.activeFlags
        if active != 0 {
            event.flags = CGEventFlags(rawValue: event.flags.rawValue | active)
        }
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            log("event tap disabled (\(type.rawValue)), re-enabling")
            post(engine.releaseAll(phys: physicalFlags))
            syncHoldTimer()
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == marker {
            return Unmanaged.passUnretained(event)
        }
        physicalFlags = event.flags.rawValue & physicalMask

        guard type == .keyDown || type == .keyUp else {
            addActiveFlags(event)
            return Unmanaged.passUnretained(event)
        }

        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let decision: Decision
        if type == .keyDown {
            if homeRow[code] != nil {
                keyboardType = event.getIntegerValueField(.keyboardEventKeyboardType)
            }
            decision = engine.keyDown(
                code,
                at: uptime(),
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                phys: physicalFlags,
                fromIgnoredDevice: { devices.pressCameFromIgnoredDevice(code) })
        } else {
            decision = engine.keyUp(code, phys: physicalFlags)
        }
        post(decision.synth)
        syncHoldTimer()

        switch decision.original {
        case .drop:
            return nil
        case .pass:
            addActiveFlags(event)
            return Unmanaged.passUnretained(event)
        case .postAfter:
            addActiveFlags(event)
            if let copy = event.copy() {
                copy.setIntegerValueField(.eventSourceUserData, value: marker)
                copy.post(tap: .cgSessionEventTap)
            }
            return nil
        }
    }

    let callback: CGEventTapCallBack = { _, type, event, _ in
        handle(type, event)
    }

    func installTap() -> Bool {
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: callback, userInfo: nil)
        else { return false }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        log("event tap installed")
        return true
    }

    // Secure Event Input (password fields, lock screen) hides key-ups from the
    // tap, so release everything when it turns on. Polling key state instead
    // does not work: while Karabiner seizes a keyboard, CGEventSource.keyState
    // reports its keys as up.
    var secureInputWasOn = false
    func checkSecureInput() {
        let on = IsSecureEventInputEnabled()
        if on && !secureInputWasOn && !engine.trackedKeys.isEmpty {
            log("secure input turned on, releasing \(engine.trackedKeys.count) key(s)")
            post(engine.releaseAll(phys: physicalFlags))
            syncHoldTimer()
        }
        secureInputWasOn = on
    }

    log("hrm starting (pid \(getpid()))")
    devices.start()
    if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
        log("Input Monitoring not granted yet; the ignored-keyboard check needs it")
    }
    let promptOption = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    if !AXIsProcessTrustedWithOptions([promptOption: true] as CFDictionary) {
        log("Accessibility not granted yet; waiting for it")
    }

    if !installTap() {
        log("could not create the event tap; retrying every 3 s")
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { timer in
            if installTap() { timer.invalidate() }
        }
    }

    Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in checkSecureInput() }

    var signalSources: [DispatchSourceSignal] = []
    for sig in [SIGTERM, SIGINT, SIGHUP] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            post(engine.releaseAll(phys: physicalFlags))
            log("stopping on signal \(sig)")
            exit(0)
        }
        source.resume()
        signalSources.append(source)
    }

    RunLoop.main.run()

#endif
