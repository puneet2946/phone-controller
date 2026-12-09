import { describe, expect, it } from "vitest";
import { PairingManager } from "./pairing";

describe("PairingManager", () => {
  it("consumes the pairing code and issues a resumable token when activation succeeds", () => {
    const pairing = new PairingManager();
    const code = pairing.getPairingCode();

    expect(code).toMatch(/^\d{6}$/);

    const result = pairing.pair(code, () => true);
    expect(result.ok).toBe(true);
    if (!result.ok) return;

    expect(pairing.getPairingCode()).toBe("");
    expect(pairing.resume(result.sessionToken)).toBe(true);
    expect(pairing.resume("wrong-token")).toBe(false);
    expect(pairing.pair(code, () => true).ok).toBe(false);
  });

  it("preserves the pairing code when activation is rejected", () => {
    const pairing = new PairingManager();
    const code = pairing.getPairingCode();

    const rejected = pairing.pair(code, () => false);
    expect(rejected).toEqual({
      ok: false,
      reason: "Another phone is already connected.",
    });
    expect(pairing.getPairingCode()).toBe(code);

    const accepted = pairing.pair(code, () => true);
    expect(accepted.ok).toBe(true);
  });

  it("rotates the pairing code after exceeding max failed attempts", () => {
    const pairing = new PairingManager(3);
    const originalCode = pairing.getPairingCode();

    expect(pairing.pair("000000").ok).toBe(false);
    expect(pairing.pair("000000").ok).toBe(false);

    const lockout = pairing.pair("000000");
    expect(lockout.ok).toBe(false);
    if (lockout.ok) return;

    expect(lockout.rotatedCode).toMatch(/^\d{6}$/);
    expect(pairing.getPairingCode()).toBe(lockout.rotatedCode);
    expect(pairing.pair(originalCode).ok).toBe(false);
    expect(pairing.pair(lockout.rotatedCode ?? "").ok).toBe(true);
  });
});
