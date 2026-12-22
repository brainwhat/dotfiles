// hrm-secure-input: hands home row mods to Karabiner while Secure Event Input
// is on (password fields, lock screen).
//
// macOS hides those keystrokes from event taps, so hrm cannot see them.
// Karabiner reads the keyboard below that level. This agent mirrors the state of
// Secure Event Input into the Karabiner variable `secure_input`, and the home row
// rule in karabiner.json only applies while that variable is 1.
//
// It only asks whether secure input is on; it never sees a key, so it needs no
// Accessibility or Input Monitoring grant. It is a separate program from hrm so
// that rebuilding it does not cost hrm its grants.
//
// Build: ~/.config/hrm/build.sh secure-input

import Carbon
import Foundation

let cli = "/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_cli"
let pollInterval: TimeInterval = 0.05
// Karabiner forgets variables when its core service restarts, so repeat the value.
let resendInterval: TimeInterval = 3

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

let formatter = DateFormatter()
formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
func log(_ message: String) {
    print("[\(formatter.string(from: Date()))] \(message)")
}

// One long-lived karabiner_cli reads a JSON object per line, which avoids
// starting a process for every change.
var process: Process?
var input: FileHandle?

func send(_ on: Bool) -> Bool {
    if process?.isRunning != true {
        try? input?.close()
        let pipe = Pipe()
        let new = Process()
        new.executableURL = URL(fileURLWithPath: cli)
        new.arguments = ["--set-variables-from-stdin"]
        new.standardInput = pipe
        do { try new.run() } catch {
            log("cannot start karabiner_cli: \(error.localizedDescription)")
            process = nil
            input = nil
            return false
        }
        process = new
        input = pipe.fileHandleForWriting
        log("karabiner_cli started (pid \(new.processIdentifier))")
    }
    do {
        try input?.write(contentsOf: Data("{\"secure_input\":\(on ? 1 : 0)}\n".utf8))
        return true
    } catch {
        log("write to karabiner_cli failed: \(error.localizedDescription)")
        process?.terminate()
        return false
    }
}

var current: Bool?
var nextSend: TimeInterval = 0

func check() {
    let on = IsSecureEventInputEnabled()
    let now = ProcessInfo.processInfo.systemUptime
    guard on != current || now >= nextSend else { return }
    if on != current { log("secure input \(on ? "on" : "off")") }
    current = on
    nextSend = now + (send(on) ? resendInterval : 1)
}

log("hrm-secure-input starting (pid \(getpid()))")
let timer = Timer(timeInterval: pollInterval, repeats: true) { _ in check() }
timer.tolerance = 0.01
RunLoop.main.add(timer, forMode: .common)
check()

var sources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        // Leave the mods to hrm; closing the pipe lets karabiner_cli finish.
        _ = send(false)
        try? input?.close()
        process?.waitUntilExit()
        log("stopping on signal \(sig)")
        exit(0)
    }
    source.resume()
    sources.append(source)
}

RunLoop.main.run()
