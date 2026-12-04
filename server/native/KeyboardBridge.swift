import Foundation
import CoreGraphics

let keyCodes: [String: CGKeyCode] = [
    "left": 123,
    "right": 124,
    "throttle": 126,
    "brake": 125,
    "gearUp": 7,
    "gearDown": 6,
    "drs": 49,
    "pause": 53
]

var heldKeys = Set<String>()

func sendKey(_ key: String, down: Bool) {
    guard let keyCode = keyCodes[key] else {
        fputs("Unknown key: \(key)\n", stderr)
        return
    }

    if down {
        guard !heldKeys.contains(key) else { return }
    } else {
        guard heldKeys.contains(key) else { return }
    }

    guard let event = CGEvent(
        keyboardEventSource: nil,
        virtualKey: keyCode,
        keyDown: down
    ) else {
        fputs("Failed to create keyboard event\n", stderr)
        return
    }

    event.post(tap: .cghidEventTap)

    if down {
        heldKeys.insert(key)
    } else {
        heldKeys.remove(key)
    }
}

func releaseAll() {
    for key in heldKeys {
        sendKey(key, down: false)
    }
}

print("{\"type\":\"ready\"}")
fflush(stdout)

while let line = readLine() {
    guard let data = line.data(using: .utf8) else { continue }

    do {
        guard
            let command = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = command["type"] as? String
        else {
            continue
        }

        switch type {
        case "keyDown":
            if let key = command["key"] as? String {
                sendKey(key, down: true)
            }

        case "keyUp":
            if let key = command["key"] as? String {
                sendKey(key, down: false)
            }

        case "releaseAll":
            releaseAll()

        default:
            fputs("Unknown command: \(type)\n", stderr)
        }
    } catch {
        fputs("Invalid JSON command\n", stderr)
    }
}

releaseAll()
