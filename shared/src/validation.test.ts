
import { describe, it, expect } from "vitest";
import { isControlsSnapshotMessage } from "./validation";

describe("isControlsSnapshotMessage", () => {
    const validMessage = {
        type: "controls",
        sequence: 1,
        state: {
            steering: 0.5,
            throttle: 1,
            brake: 0,
        },
    };

    it("accepts a valid controls snapshot", () => {
        expect(isControlsSnapshotMessage(validMessage)).toBe(true);
    });

    it("accepts boundary values", () => {
        expect(
            isControlsSnapshotMessage({
                ...validMessage,
                state: { steering: -1, throttle: 0, brake: 1 },
            }),
        ).toBe(true);
    });

    it.each([null, "hello", 42, undefined])(
        "rejects non-object values",
        (value) => {
            expect(isControlsSnapshotMessage(value)).toBe(false);
        },
    );

    it("rejects an incorrect message type", () => {
        expect(
            isControlsSnapshotMessage({
                ...validMessage,
                type: "action",
            }),
        ).toBe(false);
    });

    it("rejects a missing sequence", () => {
        const { sequence, ...message } = validMessage;
        expect(isControlsSnapshotMessage(message)).toBe(false);
    });

    it("rejects a non-integer sequence", () => {
        expect(
            isControlsSnapshotMessage({
                ...validMessage,
                sequence: 1.5,
            }),
        ).toBe(false);
    });

    it.each([NaN, Infinity, -Infinity, -1.1, 1.1])(
        "rejects invalid steering value: %s",
        (steering) => {
            expect(
                isControlsSnapshotMessage({
                    ...validMessage,
                    state: { ...validMessage.state, steering },
                }),
            ).toBe(false);
        },
    );

    it.each([NaN, Infinity, -Infinity, -0.1, 1.1])(
        "rejects invalid throttle value: %s",
        (throttle) => {
            expect(
                isControlsSnapshotMessage({
                    ...validMessage,
                    state: { ...validMessage.state, throttle },
                }),
            ).toBe(false);
        },
    );

    it.each([NaN, Infinity, -Infinity, -0.1, 1.1])(
        "rejects invalid brake value: %s",
        (brake) => {
            expect(
                isControlsSnapshotMessage({
                    ...validMessage,
                    state: { ...validMessage.state, brake },
                }),
            ).toBe(false);
        },
    );

    it("rejects a missing state", () => {
        const { state, ...message } = validMessage;
        expect(isControlsSnapshotMessage(message)).toBe(false);
    });

    it("rejects a null state", () => {
        expect(
            isControlsSnapshotMessage({
                ...validMessage,
                state: null,
            }),
        ).toBe(false);
    });
});
