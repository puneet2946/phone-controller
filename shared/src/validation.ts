
import type { ControlsSnapshotMessage } from "./protocol";

export function isControlsSnapshotMessage(
    value: unknown
): value is ControlsSnapshotMessage {
    if (typeof value !== "object" || value === null) {
        return false;
    }

    if (!("type" in value) || value.type !== "controls") {
        return false;
    }

    if (!("sequence" in value) || !Number.isInteger(value.sequence)) {
        return false;
    }

    if (!("state" in value)) {
        return false;
    }

    const state = value.state;

    if (typeof state !== "object" || state === null) {
        return false;
    }

    if (
        !("steering" in state) ||
        !("throttle" in state) ||
        !("brake" in state)
    ) {
        return false;
    }

    const { steering, throttle, brake } = state;

    if (
        typeof steering !== "number" ||
        typeof throttle !== "number" ||
        typeof brake !== "number"
    ) {
        return false;
    }

    if (
        !Number.isFinite(steering) ||
        !Number.isFinite(throttle) ||
        !Number.isFinite(brake)
    ) {
        return false;
    }

    return (
        steering >= -1 &&
        steering <= 1 &&
        throttle >= 0 &&
        throttle <= 1 &&
        brake >= 0 &&
        brake <= 1
    );
}
