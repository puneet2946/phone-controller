  <h1>PHONE CONTROLLER</h1>

  <p><strong>Your iPhone. Your racing cockpit.</strong></p>

  <p>
    Your iPhone. Your Mac. Your Racing Wheel.

PhoneController transforms your iPhone into a precision racing controller for macOS. Featuring motion-based steering, responsive touch controls, and direct USB-C connectivity, it brings a more immersive and accessible racing experience to your Mac.

Built for precision. Designed for speed. Connected by USB-C.
  </p>

  <p>
    <a href="#overview">Overview</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="#controls">Controls</a> ·
    <a href="#getting-started">Get started</a> ·
    <a href="#safety">Safety</a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/platform-iOS%20%2B%20macOS-111827?style=flat-square" alt="iOS and macOS" />
    <img src="https://img.shields.io/badge/client-SwiftUI-111827?style=flat-square&logo=swift&logoColor=white" alt="SwiftUI" />
    <img src="https://img.shields.io/badge/server-Node.js%20%2B%20TypeScript-111827?style=flat-square&logo=nodedotjs&logoColor=white" alt="Node.js and TypeScript" />
    <img src="https://img.shields.io/badge/output-CoreMIDI-111827?style=flat-square" alt="CoreMIDI" />
  </p>

</div>

---

## Overview

**PhoneController turns an iPhone into a tactile racing controller for your Mac.**

Tilt the phone to steer. Press and hold to accelerate or brake. Trigger gears and driving actions from a purpose-built landscape interface. The iPhone streams controller state over your local network to a Mac application stack, where the inputs are translated into virtual MIDI messages and native keyboard events.

The project brings together a native iOS experience, a TypeScript control server and lightweight Swift system bridges - with a focus on responsive input, predictable behaviour and safe release of controls when a connection is interrupted.

> **Built around a simple idea:** use the motion sensors and touch surface already in your hand to create a more physical way to control racing games on a Mac.

## At a glance

| | |
|---|---|
| **Controller** | Native SwiftUI app, designed for landscape use |
| **Connection** | WebSocket over a shared local network |
| **Mac runtime** | Node.js + TypeScript |
| **MIDI output** | Virtual CoreMIDI source named `PhoneController` |
| **Keyboard output** | Native macOS events through a Swift bridge |
| **Input model** | Continuous steering and pedal values, plus discrete actions |
| **Failsafe** | 250 ms control watchdog |

## Architecture

The system is split into four focused layers. Each layer has a clear responsibility, keeping the iPhone interface separate from macOS input handling.

```mermaid
flowchart TD
    A["iPhone · SwiftUI Controller"] -->|"WebSocket · JSON snapshots"| B["Mac · Node.js / TypeScript Server"]
    B -->|"Validated control state"| C["Control Processor"]
    C -->|"JSON over stdin"| D["Swift CoreMIDI Bridge"]
    C -->|"JSON over stdin"| E["Swift Keyboard Bridge"]
    D --> F["Virtual MIDI Source · PhoneController"]
    E --> G["macOS Keyboard Events"]
    F --> H["MIDI-compatible applications"]
    G --> I["Keyboard-controlled games"]
```

### 01 - iPhone controller

The native iOS app captures motion and touch input, presents the racing interface and maintains the controller session.

- CoreMotion-based tilt steering with neutral calibration, deadzone and smoothing.
- Touch-driven throttle and brake controls.
- Gear up/down, DRS and pause actions.
- WebSocket connection, pairing and session resume.
- Landscape-first controller interface.

### 02 - Mac server

The Node.js + TypeScript server is the local coordination layer.

- Handles pairing and authenticated session resumption.
- Validates incoming messages against shared protocol rules.
- Processes continuous controller state and discrete actions.
- Sends validated input to the native output bridges.
- Releases active controls when the client disconnects or control updates stop.

### 03 - CoreMIDI output

The Swift MIDI bridge creates a virtual MIDI source named **`PhoneController`**. MIDI-compatible applications can select it as an input.

| Input | MIDI message | Channel |
|---|---|---:|
| Steering | 14-bit Pitch Bend | 1 |
| Throttle | CC 20 | 1 |
| Brake | CC 21 | 1 |
| Gear up | Note 60 pulse | 1 |
| Gear down | Note 61 pulse | 1 |
| DRS | Note 62 pulse | 1 |
| Pause | Note 63 pulse | 1 |

### 04 - Keyboard output

A separate Swift bridge translates controller state into macOS keyboard events. This path is useful for games and applications that accept keyboard input rather than MIDI.

The MIDI and keyboard paths are independent outputs from the Mac server; using one does not require replacing the other.

## Controls

| iPhone input | Behaviour | Output |
|---|---|---|
| Tilt left / right | Steering | Pitch Bend; left/right keyboard input |
| Touch throttle | Accelerate while pressed | CC 20; Up Arrow |
| Touch brake | Brake while pressed | CC 21; Down Arrow |
| Gear up | One-shot action | Note 60; `X` |
| Gear down | One-shot action | Note 61; `Z` |
| DRS | One-shot action | Note 62; Space |
| Pause | One-shot action | Note 63; Escape |

Continuous controls use normalized values:

- **Steering:** `-1.0` (full left) to `+1.0` (full right).
- **Throttle:** `0.0` (released) to `1.0` (fully pressed).
- **Brake:** `0.0` (released) to `1.0` (fully pressed).

Discrete actions are sent as individual events rather than being held as continuous values.

## Repository structure

```text
phone-controller/
├── poc/
│   ├── ios-midi-sender/
│   │   └── MidiSenderPoC/          # Native iOS controller
│   └── mac-midi-receiver/
│       ├── Sources/
│       │   ├── MacMidiOutput/      # Virtual CoreMIDI output bridge
│       │   └── MacMidiReceiver/    # MIDI receiver / diagnostics
│       └── Package.swift
├── server/
│   ├── src/                        # WebSocket server and control pipeline
│   └── native/
│       └── KeyboardBridge.swift    # macOS keyboard event bridge
├── shared/
│   └── src/                        # Shared protocol and validation
├── phone/                          # Earlier web-client prototype
├── docs/
│   └── PROTOCOL.md                 # Protocol notes
├── package.json
└── README.md
```

## Getting started

PhoneController currently targets a Mac and a physical iPhone on the same trusted local network.

### Requirements

- macOS 14 or later.
- Xcode, with an Apple ID team configured for signing the iOS app.
- A physical iPhone.
- Node.js 20 or later and npm.
- Swift 6 toolchain.
- macOS Accessibility permission for the terminal or process that runs the keyboard bridge, if you use keyboard output.

### 1. Clone and install

```bash
git clone https://github.com/puneet2946/phone-controller.git
cd phone-controller
npm install
```

### 2. Build the native Mac components

```bash
# Build the CoreMIDI package
swift build --package-path poc/mac-midi-receiver

# Build the keyboard event bridge
swiftc server/native/KeyboardBridge.swift \
  -o server/native/keyboard-bridge
```

### 3. Start the Mac server

```bash
npm run dev:server
```

The server prints a six-digit pairing code when it starts. Keep this terminal running while using the controller.

Find your Mac's local IP address (for example, on Wi-Fi):

```bash
ipconfig getifaddr en0
```

### 4. Build and run the iPhone app

Open the Xcode project:

```bash
open poc/ios-midi-sender/MidiSenderPoC.xcodeproj
```

Then:

1. Select the `MidiSenderPoC` scheme.
2. Open **Signing & Capabilities** and select your Apple Developer team.
3. Connect your iPhone and select it as the run destination.
4. Build and run with **⌘R**.
5. In the app, enter your Mac's local IP address and the pairing code printed by the server.

Keep both devices on the same trusted local network. After pairing, the app can use its saved session to reconnect.

### 5. Select the MIDI source

In your MIDI-compatible Mac application, open its MIDI input settings and select **`PhoneController`**.

For keyboard-controlled games, grant Accessibility permission to the terminal or app running the keyboard bridge in:

**System Settings → Privacy & Security → Accessibility**

The exact MIDI or keyboard setup varies by application.

## Development & testing

Run the shared protocol checks:

```bash
npm run typecheck
npm test -w @pc/shared
```

Run the Swift package tests:

```bash
swift test --package-path poc/mac-midi-receiver
```

Run the CoreMIDI receiver in diagnostic mode:

```bash
swift run --package-path poc/mac-midi-receiver mac-midi-receiver --summary-only
```

These checks cover protocol validation and the Swift MIDI package. For a complete hardware check, launch the Mac server, pair the iPhone and verify that steering, pedals and discrete actions reach the selected Mac output.

## Safety & failure handling

A controller should not leave inputs stuck when a phone sleeps, disconnects or loses network connectivity.

PhoneController includes several safeguards:

- **Control watchdog:** the server and MIDI output bridge independently monitor incoming control updates. A 250 ms timeout resets continuous MIDI controls.
- **Disconnect cleanup:** when the active controller disconnects, the server releases active outputs.
- **Shutdown cleanup:** server shutdown handling releases active controls.
- **Input validation:** the server accepts defined logical controls and actions rather than arbitrary macOS keycodes.
- **Session protection:** pairing uses a short-lived code and reconnects use a session token.

**Network note:** the current local connection uses `ws://` on the LAN, not TLS-encrypted `wss://`. Use a trusted private network and do not expose the server port directly to the public internet.

## Roadmap

The next areas of exploration are:

- Configurable steering sensitivity, deadzone and response curves.
- Per-game control profiles for MIDI and keyboard mappings.
- A native macOS companion app to simplify server lifecycle and device discovery.
- Evaluation of a virtual HID gamepad output for broader game compatibility.
- Further transport experiments, including a wired connection path.

Roadmap items are explorations, not claims about current functionality.

## Project status

PhoneController has a working iPhone-to-Mac control path with live steering, throttle, brake, discrete actions and virtual CoreMIDI output. The codebase is an active personal engineering project; compatibility and setup may vary across games and MIDI applications.

## Author

**Puneet Kumar** · [@puneet2946](https://github.com/puneet2946)

---

<div align="center">

  <sub>Designed to make the phone in your hand feel like a controller built for the track.</sub>

</div>
