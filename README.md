# Phone Controller

Turn an iPhone into a low-latency tilt-steering racing controller for macOS.

The iPhone app captures **CoreMotion** tilt steering and multi-control touch inputs (throttle, brake, gears, DRS, pause) and streams them to a Mac server, which translates them into **virtual CoreMIDI controller signals** and **native macOS keyboard events** with built-in disconnect failsafes.

---

## Architecture

```
┌──────────────────────────────────────────┐
│        iPhone App (SwiftUI + iOS)        │
│   poc/ios-midi-sender/MidiSenderPoC      │
│                                          │
│ • CoreMotion tilt steering (60 Hz)       │
│ • Touch drag steer, Throttle & Brake     │
│ • Gear Up/Down, DRS, Pause               │
│ • WebSocket client (20 Hz snapshots)     │
│ • CoreMIDI IDAM transport (wired PoC)    │
└────────────────────┬─────────────────────┘
                     │  ws://<Mac-IP>:8080 (JSON)
                     ▼
┌──────────────────────────────────────────┐
│        Mac Server (Node + TypeScript)    │
│                server/                   │
│                                          │
│ • Pairing & single-controller auth       │
│ • Runtime message validation (@pc/shared)│
│ • 60 Hz ControlProcessor + 250ms failsafe│
└───────────┬──────────────────┬───────────┘
            │ stdin JSON       │ stdin JSON
            ▼                  ▼
┌───────────────────┐  ┌───────────────────┐
│  mac-midi-output  │  │  keyboard-bridge  │
│  (Swift CoreMIDI) │  │  (Swift CGEvent)  │
│                   │  │                   │
│ Virtual Source:   │  │ Posts HID key     │
│ "PhoneController" │  │ presses via       │
│ 14-bit PitchBend, │  │ .cghidEventTap    │
│ CC 20/21, Notes   │  │                   │
└───────────────────┘  └───────────────────┘
```

---

## Repository Structure

| Path | Description |
| :--- | :--- |
| [poc/ios-midi-sender](file:///Users/puneetkumar/phone-controller/poc/ios-midi-sender) | Native SwiftUI iOS controller app (`MidiSenderPoC.xcodeproj`), including tilt steering, landscape racing UI, WebSocket client, and CoreMIDI IDAM transport. |
| [poc/mac-midi-receiver](file:///Users/puneetkumar/phone-controller/poc/mac-midi-receiver) | Swift 6 package containing `MidiReceiverCore` (UMP MIDI 1.0 codec + rate tracker), `mac-midi-output` (virtual CoreMIDI source used by the server), and `mac-midi-receiver` (USB/IDAM MIDI diagnostic CLI). |
| [server](file:///Users/puneetkumar/phone-controller/server) | Node.js + TypeScript WebSocket server (`@pc/server`) handling pairing, session resume, 60 Hz control ticks, failsafes, and native Swift bridges. |
| [server/native/KeyboardBridge.swift](file:///Users/puneetkumar/phone-controller/server/native/KeyboardBridge.swift) | Native Swift CLI using CoreGraphics (`CGEvent`) to inject keyboard presses on macOS. |
| [shared](file:///Users/puneetkumar/phone-controller/shared) | Shared TypeScript protocol types (`@pc/shared`), runtime type guards, and Vitest suite. |
| [phone](file:///Users/puneetkumar/phone-controller/phone) | Early React + Vite web client prototype (pairing handshake only; superseded by the native iOS app). |
| [docs/PROTOCOL.md](file:///Users/puneetkumar/phone-controller/docs/PROTOCOL.md) | Protocol design questions and notes. |

---

## Implemented Features

### Native iOS Controller (`MidiSenderPoC`)
- **Landscape racing UI:** Dark graphite & gold layout with speed HUD, live steering indicator, DRS toggle, gear selector (`1`–`8`), and pause overlay.
- **Tilt steering (`CoreMotion`):** Auto-calibrates neutral pitch on launch, applies deadzone (`0.018` rad) and smoothing (`0.72` EMA), reaches full lock at `0.30` rad (~17°), and supports touch-drag override.
- **Pedals & discrete actions:** Throttle (`0..1`), Brake (`0..1`) with radial touch feedback, plus `gearUp`, `gearDown`, `drs`, and `pause`.
- **Session persistence:** Saves Mac host IP and `sessionToken` in `UserDefaults` for automatic reconnects.
- **Background & screen-awake safety:** Keeps screen awake while driving (`isIdleTimerDisabled`) and disconnects/stops streams when backgrounded or terminated.

### Mac Server & Native Bridges
- **Authentication & pairing:** 6-digit single-use pairing code (`timingSafeEqual`), 32-byte hex session token for reconnects, 10-second unauthenticated timeout, 16 KB `maxPayload`, and single active controller enforcement.
- **Dual output pipeline (`60 Hz` tick):**
  - **CoreMIDI (`mac-midi-output`):** Exposes virtual MIDI source `"PhoneController"` on macOS with 14-bit Pitch Bend steering, CC 20/21 pedals, and Note 60–63 actions.
  - **Keyboard (`KeyboardBridge.swift`):** Maps steering (`|steering| > 0.15`), throttle/brake (`> 0.1`), and discrete actions (`80 ms` tap) to macOS virtual keycodes.

---

## Protocol & Input Mapping

### Handshake Flow
1. Phone connects to `ws://<Mac-IP>:8080` and sends `hello` (`protocolVersion: 1`).
2. Server responds with `helloResult`.
3. Phone sends either `pair` (6-digit `pairingCode`) or `resume` (`sessionToken`).
4. Server responds with `pairResult` / `resumeResult`, followed by `status` (`connected: true`).
5. Phone streams `controls` snapshots at **20 Hz** (every 50 ms) and edge-triggered `action` messages with unique `actionId`s. Out-of-order snapshots (`sequence <= lastSequence`) are dropped.

### Output Mapping

| Logical Input | Range / Type | Virtual MIDI (`PhoneController`, Ch 1) | Keyboard (`KeyboardBridge`) |
| :--- | :--- | :--- | :--- |
| `steering` | `-1.0 ... +1.0` | 14-bit Pitch Bend (`0`..`16383`, center `8192`) | Left (`123`) `< -0.15`, Right (`124`) `> 0.15` |
| `throttle` | `0.0 ... 1.0` | CC `20` (`0..127`) | Up Arrow (`126`) `> 0.1` |
| `brake` | `0.0 ... 1.0` | CC `21` (`0..127`) | Down Arrow (`125`) `> 0.1` |
| `gearUp` | Discrete | Note `60` (`80 ms` pulse) | `x` (`7`) |
| `gearDown` | Discrete | Note `61` (`80 ms` pulse) | `z` (`6`) |
| `drs` | Discrete | Note `62` (`80 ms` pulse) | Space (`49`) |
| `pause` | Discrete | Note `63` (`80 ms` pulse) | Escape (`53`) |

---

## Prerequisites

- **macOS 14+** (developed and tested on Apple Silicon macOS with Swift 6)
- **Xcode** (required to build and deploy the iOS app to a physical iPhone)
- **Node.js 20+** and **npm**
- **macOS Accessibility permission** for your terminal / Node process so `CGEvent` can inject keyboard events (**System Settings → Privacy & Security → Accessibility**)

---

## Getting Started

### 1. Install JavaScript workspace dependencies
```bash
npm install
```

### 2. Build the native Mac bridges
```bash
# Build the CoreMIDI virtual output and receiver binaries
swift build --package-path poc/mac-midi-receiver

# Compile the CGEvent keyboard bridge
swiftc server/native/KeyboardBridge.swift -o server/native/keyboard-bridge
```

### 3. Start the Mac server
```bash
npm run dev:server
```
Note the **6-digit pairing code** printed in the terminal and your Mac's local IP address (for example, `ipconfig getifaddr en0`).

### 4. Build & run the iOS app
1. Open the Xcode project:
   ```bash
   open poc/ios-midi-sender/MidiSenderPoC.xcodeproj
   ```
2. Select the **MidiSenderPoC** target → **Signing & Capabilities** → choose your Apple ID team.
3. Select your connected iPhone and run (**Cmd + R**).
4. Enter your Mac's LAN IP and the 6-digit pairing code shown by the server.

---

## Testing & Verification

Run TypeScript typechecks and all shared protocol unit tests:
```bash
npm run typecheck
npm test -w @pc/shared
```

Run Swift unit tests for the CoreMIDI UMP codec and packet-rate tracker:
```bash
swift test --package-path poc/mac-midi-receiver
```

Run the standalone CoreMIDI loopback self-test or listen for wired USB/IDAM MIDI events:
```bash
swift run --package-path poc/mac-midi-receiver mac-midi-receiver --self-test
swift run --package-path poc/mac-midi-receiver mac-midi-receiver --summary-only
```

---

## Failsafes & Safety Guarantees

- **250 ms silence watchdog (Server + MIDI bridge):** Both `ControlProcessor` (`server/src/input.ts`) and `mac-midi-output` independently reset steering/pedals and release all held keys if no control snapshot arrives within **250 ms**.
- **Disconnect & shutdown cleanup:** Active controller disconnects, iOS app backgrounding (`scenePhase == .background`), and `SIGINT`/`SIGTERM` server shutdowns immediately trigger `releaseAll()`.
- **Allow-listed actions:** Clients only send logical controls (`steering`, `throttle`, `brake`, `gearUp`, `gearDown`, `drs`, `pause`), never raw macOS keycodes.

---

## Roadmap

- End-to-end validation of **wired USB-C CoreMIDI (IDAM)** as the primary transport for minimal latency without Wi-Fi dependency.
- Configurable deadzone, steering sensitivity, linearity curves, and per-game key/MIDI profiles.
- Evaluation of a native macOS companion app / virtual HID gamepad backend to replace the Node.js server and binary keyboard steering.
