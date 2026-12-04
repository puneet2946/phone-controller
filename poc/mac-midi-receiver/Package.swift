// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "mac-midi-receiver",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "MidiReceiverCore", targets: ["MidiReceiverCore"]),
        .executable(name: "mac-midi-receiver", targets: ["MacMidiReceiver"]),
    ],
    targets: [
        .target(
            name: "MidiReceiverCore"
        ),
        .executableTarget(
            name: "MacMidiReceiver",
            dependencies: ["MidiReceiverCore"],
            linkerSettings: [
                .linkedFramework("CoreMIDI"),
            ]
        ),
        .testTarget(
            name: "MidiReceiverCoreTests",
            dependencies: ["MidiReceiverCore"]
        ),
    ]
)
