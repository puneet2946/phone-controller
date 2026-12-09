import { randomBytes, randomInt, timingSafeEqual } from "node:crypto";

function safeCompare(a: string, b: string): boolean {
  const bufferA = Buffer.from(a);
  const bufferB = Buffer.from(b);

  return (
    bufferA.length === bufferB.length &&
    timingSafeEqual(bufferA, bufferB)
  );
}

export type PairOutcome =
  | { ok: true; sessionToken: string }
  | { ok: false; reason: string; rotatedCode?: string };

export class PairingManager {
  private pairingCode = this.generatePairingCode();
  private sessionToken: string | null = null;
  private failedAttempts = 0;

  constructor(private readonly maxAttempts = 5) {}

  private generatePairingCode(): string {
    return randomInt(100000, 1000000).toString();
  }

  getPairingCode(): string {
    return this.pairingCode;
  }

  pair(code: string, canActivate: () => boolean = () => true): PairOutcome {
    if (!this.pairingCode) {
      return {
        ok: false,
        reason: "Pairing is already completed for this session.",
      };
    }

    if (!safeCompare(code, this.pairingCode)) {
      this.failedAttempts += 1;

      if (this.failedAttempts >= this.maxAttempts) {
        this.failedAttempts = 0;
        this.pairingCode = this.generatePairingCode();
        return {
          ok: false,
          reason: "Too many failed pairing attempts. A new pairing code was generated.",
          rotatedCode: this.pairingCode,
        };
      }

      return {
        ok: false,
        reason: "Invalid or expired pairing code.",
      };
    }

    if (!canActivate()) {
      return {
        ok: false,
        reason: "Another phone is already connected.",
      };
    }

    this.failedAttempts = 0;
    this.pairingCode = "";
    this.sessionToken = randomBytes(32).toString("hex");

    return { ok: true, sessionToken: this.sessionToken };
  }

  resume(token: string): boolean {
    if (!this.sessionToken) return false;

    return safeCompare(token, this.sessionToken);
  }
}
