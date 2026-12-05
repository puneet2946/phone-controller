import { spawn, type ChildProcess } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { ControlsState, DiscreteAction } from "@pc/shared";

export class MidiBridge {
  private readonly process: ChildProcess;
  private ready = false;
  private closing = false;

  constructor() {
    const executable = fileURLToPath(
      new URL(
        "../../poc/mac-midi-receiver/.build/out/Products/Debug/mac-midi-output",
        import.meta.url,
      ),
    );

    this.process = spawn(executable, [], {
      stdio: ["pipe", "pipe", "inherit"],
    });

    if (!this.process.stdout || !this.process.stdin) {
      throw new Error("MIDI bridge streams are unavailable.");
    }

    const lines = createInterface({ input: this.process.stdout });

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

    this.process.on("error", (error) => {
      this.ready = false;
      console.error("MIDI bridge error:", error);
    });

    this.process.on("exit", (code) => {
      this.ready = false;
      console.log(`MIDI bridge exited with code ${code}`);
    });
  }

  private send(command: object): void {
    const stdin = this.process.stdin;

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
    this.process.stdin?.end();
  }
}
