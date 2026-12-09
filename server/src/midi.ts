import { spawn, type ChildProcess } from "node:child_process";
import { existsSync } from "node:fs";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { ControlsState, DiscreteAction } from "@pc/shared";
import type { ControlOutput } from "./output";

const CANDIDATE_BINARIES = [
  "../../poc/mac-midi-receiver/.build/out/Products/Debug/mac-midi-output",
  "../../poc/mac-midi-receiver/.build/out/Products/Release/mac-midi-output",
  "../../poc/mac-midi-receiver/.build/debug/mac-midi-output",
  "../../poc/mac-midi-receiver/.build/release/mac-midi-output",
];

function resolveMidiBinary(): string | null {
  for (const relativePath of CANDIDATE_BINARIES) {
    const fullPath = fileURLToPath(new URL(relativePath, import.meta.url));
    if (existsSync(fullPath)) {
      return fullPath;
    }
  }
  return null;
}

export class MidiBridge implements ControlOutput {
  private readonly process: ChildProcess | null = null;
  private ready = false;
  private closing = false;

  constructor() {
    const executable = resolveMidiBinary();

    if (!executable) {
      console.warn(
        "MIDI bridge binary not found; MIDI output disabled. Build with `swift build --package-path poc/mac-midi-receiver`.",
      );
      return;
    }

    const proc = spawn(executable, [], {
      stdio: ["pipe", "pipe", "inherit"],
    });
    this.process = proc;

    if (!proc.stdout || !proc.stdin) {
      console.error("MIDI bridge streams are unavailable.");
      return;
    }

    const lines = createInterface({ input: proc.stdout });

    lines.on("line", (line) => {
      try {
        const message = JSON.parse(line);

        if (message.type === "ready") {
          this.ready = true;
          console.log(`MIDI bridge ready: ${message.source}`);
        } else if (message.type === "failsafe") {
          console.warn("MIDI output failsafe activated.");
        } else {
          console.log("MIDI bridge:", message);
        }
      } catch {
        console.error("Invalid response from MIDI bridge:", line);
      }
    });

    proc.on("error", (error) => {
      this.ready = false;
      console.error("MIDI bridge error:", error);
    });

    proc.on("exit", (code) => {
      this.ready = false;
      console.log(`MIDI bridge exited with code ${code}`);
    });
  }

  private send(command: object): void {
    const stdin = this.process?.stdin;

    if (!this.ready || !stdin || !stdin.writable || this.closing) {
      return;
    }

    stdin.write(`${JSON.stringify(command)}\n`);
  }

  update(state: ControlsState): void {
    this.send({
      type: "controls",
      steering: state.steering,
      throttle: state.throttle,
      brake: state.brake,
    });
  }

  performAction(action: DiscreteAction): void {
    this.send({ type: "action", action });
  }

  releaseAll(): void {
    this.send({ type: "releaseAll" });
  }

  close(): void {
    if (this.closing) return;

    this.releaseAll();
    this.closing = true;
    this.process?.stdin?.end();
  }
}
