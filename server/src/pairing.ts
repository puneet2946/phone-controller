import { randomBytes, randomInt, timingSafeEqual } from "node:crypto";

function safeCompare(a: string, b: string): boolean {
  const bufferA = Buffer.from(a);
  const bufferB = Buffer.from(b);

  return (
    bufferA.length === bufferB.length &&
    timingSafeEqual(bufferA, bufferB)
  );
}

export class PairingManager {
  private pairingCode = this.generatePairingCode();
  private sessionToken: string | null = null;

  private generatePairingCode(): string {
    return randomInt(100000, 1000000).toString();
  }

  getPairingCode(): string {
    return this.pairingCode;
  }

  pair(code: string): string | null {
    if (!this.pairingCode || !safeCompare(code, this.pairingCode)) {
      return null;
    }

    this.pairingCode = "";
    this.sessionToken = randomBytes(32).toString("hex");

    return this.sessionToken;
  }

  resume(token: string): boolean {
    if (!this.sessionToken) return false;

    return safeCompare(token, this.sessionToken);
  }
}
