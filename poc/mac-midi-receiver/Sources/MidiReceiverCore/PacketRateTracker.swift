import Foundation

public struct RateSnapshot: Equatable, Sendable {
    public let totalPackets: UInt64
    public let windowPackets: UInt64
    public let rateHz: Double
    public let minGapMs: Double?
    public let avgGapMs: Double?
    public let maxGapMs: Double?
}

/// Tracks monotonic packet arrival timestamps, packet rates (Hz), and inter-packet jitter.
public struct PacketRateTracker: Sendable {
    public private(set) var totalPackets: UInt64 = 0
    private var windowStartNs: UInt64
    private var windowPackets: UInt64 = 0
    private var lastPacketNs: UInt64?
    private var minGapMs: Double?
    private var maxGapMs: Double?
    private var sumGapMs: Double = 0
    private var gapCount: UInt64 = 0

    public init(startNs: UInt64) {
        self.windowStartNs = startNs
    }

    /// Records a packet arrival at `timestampNs` and returns the delta from the previous packet in ms.
    @discardableResult
    public mutating func recordPacket(atNs timestampNs: UInt64) -> Double? {
        totalPackets += 1
        windowPackets += 1

        var gapMs: Double?
        if let prev = lastPacketNs, timestampNs >= prev {
            let deltaMs = Double(timestampNs - prev) / 1_000_000.0
            gapMs = deltaMs
            minGapMs = minGapMs.map { min($0, deltaMs) } ?? deltaMs
            maxGapMs = maxGapMs.map { max($0, deltaMs) } ?? deltaMs
            sumGapMs += deltaMs
            gapCount += 1
        }
        lastPacketNs = timestampNs
        return gapMs
    }

    /// Returns milliseconds since the last recorded packet, or nil if no packet has arrived yet.
    public func silenceMs(atNs nowNs: UInt64) -> Double? {
        guard let lastPacketNs, nowNs >= lastPacketNs else { return nil }
        return Double(nowNs - lastPacketNs) / 1_000_000.0
    }

    /// Computes summary metrics for the current window and resets window counters.
    public mutating func snapshotAndResetWindow(atNs nowNs: UInt64) -> RateSnapshot {
        let elapsedSec = max(0.001, Double(nowNs &- windowStartNs) / 1_000_000_000.0)
        let rateHz = Double(windowPackets) / elapsedSec

        let snapshot = RateSnapshot(
            totalPackets: totalPackets,
            windowPackets: windowPackets,
            rateHz: rateHz,
            minGapMs: minGapMs,
            avgGapMs: gapCount > 0 ? (sumGapMs / Double(gapCount)) : nil,
            maxGapMs: maxGapMs
        )

        windowStartNs = nowNs
        windowPackets = 0
        minGapMs = nil
        maxGapMs = nil
        sumGapMs = 0
        gapCount = 0

        return snapshot
    }
}
