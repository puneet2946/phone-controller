import { WebSocket } from "ws";
import {
  PROTOCOL_VERSION,
  isClientMessage,
  type ClientMessage,
} from "@pc/shared";
import { PairingManager } from "./pairing";

type ClientState = "awaitingHello" | "awaitingAuth" | "authenticated";

type ClientCallbacks = {
  onAuthenticated: (socket: WebSocket) => boolean;
  onControls: (message: Extract<ClientMessage, { type: "controls" }>) => void;
  onAction: (message: Extract<ClientMessage, { type: "action" }>) => void;
  onDisconnected: (socket: WebSocket) => void;
  onPairingCodeRotated?: (newCode: string) => void;
};

const HELLO_TIMEOUT_MS = 10_000;
const AUTH_TIMEOUT_MS = 60_000;

export class PhoneClient {
  private state: ClientState = "awaitingHello";
  private authTimer: ReturnType<typeof setTimeout>;
  private lastSequence = -1;

  constructor(
    private readonly socket: WebSocket,
    private readonly pairing: PairingManager,
    private readonly callbacks: ClientCallbacks,
  ) {
    this.authTimer = this.scheduleTimeout(HELLO_TIMEOUT_MS);

    this.socket.on("message", (raw) => this.handleMessage(raw.toString()));

    this.socket.on("close", () => {
      clearTimeout(this.authTimer);
      this.callbacks.onDisconnected(this.socket);
    });
  }

  private scheduleTimeout(delayMs: number): ReturnType<typeof setTimeout> {
    return setTimeout(() => {
      this.sendError("unauthorized", "Authentication timed out.");
      this.socket.close(4001, "Authentication timeout");
    }, delayMs);
  }

  private send(message: object): void {
    if (this.socket.readyState === WebSocket.OPEN) {
      this.socket.send(JSON.stringify(message));
    }
  }

  private sendError(
    code: "invalid_message" | "unauthorized" | "unsupported_version" | "session_expired",
    message: string,
  ): void {
    this.send({ type: "error", code, message });
  }

  private reject(message: string): void {
    this.sendError("invalid_message", message);
    this.socket.close(4002, "Invalid protocol message");
  }

  private handleMessage(raw: string): void {
    let parsed: unknown;

    try {
      parsed = JSON.parse(raw);
    } catch {
      this.reject("Message must contain valid JSON.");
      return;
    }

    if (!isClientMessage(parsed)) {
      this.reject("Message does not match the protocol.");
      return;
    }

    if (this.state === "awaitingHello") {
      this.handleHello(parsed);
      return;
    }

    if (this.state === "awaitingAuth") {
      this.handleAuthentication(parsed);
      return;
    }

    this.handleAuthenticatedMessage(parsed);
  }

  private handleHello(message: ClientMessage): void {
    if (message.type !== "hello") {
      this.reject("Hello must be the first message.");
      return;
    }

    if (message.protocolVersion !== PROTOCOL_VERSION) {
      this.send({
        type: "helloResult",
        accepted: false,
        reason: "Unsupported protocol version.",
      });
      this.sendError("unsupported_version", "Please update the phone app.");
      this.socket.close(4003, "Unsupported protocol version");
      return;
    }

    this.send({
      type: "helloResult",
      accepted: true,
      protocolVersion: PROTOCOL_VERSION,
    });

    this.state = "awaitingAuth";
    clearTimeout(this.authTimer);
    this.authTimer = this.scheduleTimeout(AUTH_TIMEOUT_MS);
  }

  private handleAuthentication(message: ClientMessage): void {
    if (message.type === "pair") {
      const outcome = this.pairing.pair(message.pairingCode, () =>
        this.completeAuthentication(),
      );

      if (!outcome.ok) {
        if (outcome.rotatedCode) {
          this.callbacks.onPairingCodeRotated?.(outcome.rotatedCode);
        }

        this.send({
          type: "pairResult",
          accepted: false,
          reason: outcome.reason,
        });
        const closeCode = outcome.reason.includes("already connected") ? 4006 : 4004;
        this.socket.close(closeCode, "Pairing failed");
        return;
      }

      this.send({
        type: "pairResult",
        accepted: true,
        sessionToken: outcome.sessionToken,
      });
      this.send({
        type: "status",
        connected: true,
        message: "Controller connected.",
      });
      return;
    }

    if (message.type === "resume") {
      if (!this.pairing.resume(message.sessionToken)) {
        this.send({
          type: "resumeResult",
          accepted: false,
          reason: "Invalid or expired session.",
        });
        this.sendError("session_expired", "Please pair your phone again.");
        this.socket.close(4005, "Session expired");
        return;
      }

      if (!this.completeAuthentication()) {
        this.send({
          type: "resumeResult",
          accepted: false,
          reason: "Another phone is already connected.",
        });
        this.socket.close(4006, "Controller already active");
        return;
      }

      this.send({
        type: "resumeResult",
        accepted: true,
      });
      this.send({
        type: "status",
        connected: true,
        message: "Controller connected.",
      });
      return;
    }

    this.reject("Expected a pairing or resume message.");
  }

  private completeAuthentication(): boolean {
    if (!this.callbacks.onAuthenticated(this.socket)) {
      return false;
    }

    clearTimeout(this.authTimer);
    this.state = "authenticated";
    return true;
  }

  private handleAuthenticatedMessage(message: ClientMessage): void {
    if (message.type === "controls") {
      if (message.sequence <= this.lastSequence) return;

      this.lastSequence = message.sequence;
      this.callbacks.onControls(message);
      return;
    }

    if (message.type === "action") {
      this.callbacks.onAction(message);
      return;
    }

    this.reject("Unexpected message after authentication.");
  }
}
