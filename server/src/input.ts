import { spawn, type ChildProcess } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { ControlsState, DiscreteAction } from "@pc/shared";
import type { ControlOutput } from "./output";

type Key =
  | "left"
  | "right"
  | "throttle"
  | "brake"
  | "gearUp"
  | "gearDown"
  | "drs"
  | "pause";

const ACTION_KEY_MAP: Record<DiscreteAction, Key> = {
  gearUp: "gearUp",
  gearDown: "gearDown",
  drs: "drs",
  pause: "pause",
};

export class KeyboardBridge implements ControlOutput {
  private process: ChildProcess;
  private ready = false;
  private heldKeys = new Set<Key>();
  private tapTimers = new Map<Key, ReturnType<typeof setTimeout>>();

  constructor() {
    const executable = fileURLToPath(
      new URL("../native/keyboard-bridge", import.meta.url),
    );

    this.process = spawn(executable, [], {
      stdio: ["pipe", "pipe", "inherit"],
    });

    if (!this.process.stdout || !this.process.stdin) {
      throw new Error("Keyboard bridge streams are unavailable.");
    }

    const lines = createInterface({ input: this.process.stdout });

    lines.on("line", (line) => {
      try {
        const message = JSON.parse(line);

        if (message.type === "ready") {
          this.ready = true;
          console.log("Keyboard bridge ready.");
        }
      } catch {
        console.error("Invalid response from keyboard bridge:", line);
      }
    });

    this.process.on("error", (error) => {
      console.error("Keyboard bridge error:", error);
      this.ready = false;
    });

    this.process.on("exit", (code) => {
      this.ready = false;
      this.heldKeys.clear();
      this.clearTapTimers();
      console.error(`Keyboard bridge exited with code ${code}`);
    });
  }

  private send(command: object): void {
    const stdin = this.process.stdin;
    if (!this.ready || !stdin || !stdin.writable) return;
    stdin.write(`${JSON.stringify(command)}\n`);
  }

  private clearTapTimers(): void {
    for (const timer of this.tapTimers.values()) {
      clearTimeout(timer);
    }
    this.tapTimers.clear();
  }

  private setKey(key: Key, down: boolean): void {
    if (!this.ready) return;

    if (down && !this.heldKeys.has(key)) {
      this.heldKeys.add(key);
      this.send({ type: "keyDown", key });
    } else if (!down && this.heldKeys.has(key)) {
      this.heldKeys.delete(key);
      this.send({ type: "keyUp", key });
    }
  }

  update(state: ControlsState): void {
    this.setKey("left", state.steering < -0.15);
    this.setKey("right", state.steering > 0.15);
    this.setKey("throttle", state.throttle > 0.1);
    this.setKey("brake", state.brake > 0.1);
  }

  releaseAll(): void {
    this.clearTapTimers();
    if (this.ready) {
      this.send({ type: "releaseAll" });
    }
    this.heldKeys.clear();
  }

  private tap(key: Key): void {
    if (!this.ready || this.heldKeys.has(key)) return;

    const existingTimer = this.tapTimers.get(key);
    if (existingTimer) {
      clearTimeout(existingTimer);
    }

    this.send({ type: "keyDown", key });

    const timer = setTimeout(() => {
      this.tapTimers.delete(key);
      if (this.ready) {
        this.send({ type: "keyUp", key });
      }
    }, 80);

    this.tapTimers.set(key, timer);
  }

  performAction(action: DiscreteAction): void {
    this.tap(ACTION_KEY_MAP[action]);
  }

  close(): void {
    this.releaseAll();
    this.process.stdin?.end();
  }
}

export class ControlProcessor {
  private latestState: ControlsState = {
    steering: 0,
    throttle: 0,
    brake: 0,
  };

  private lastSnapshotAt = 0;
  private released = true;
  private readonly tick: ReturnType<typeof setInterval>;

  constructor(
    private readonly outputs: ControlOutput[],
    private readonly failsafeMs = 250,
    private readonly now: () => number = () => Date.now(),
  ) {
    this.tick = setInterval(() => this.process(), 1000 / 60);
  }

  update(state: ControlsState): void {
    this.latestState = state;
    this.lastSnapshotAt = this.now();
    this.released = false;
  }

  performAction(action: DiscreteAction): void {
    for (const output of this.outputs) {
      output.performAction(action);
    }
  }

  process(): void {
    if (
      this.lastSnapshotAt === 0 ||
      this.now() - this.lastSnapshotAt > this.failsafeMs
    ) {
      if (!this.released) {
        this.releaseAll();
      }
      return;
    }

    for (const output of this.outputs) {
      output.update(this.latestState);
    }
  }

  releaseAll(): void {
    this.lastSnapshotAt = 0;
    this.latestState = {
      steering: 0,
      throttle: 0,
      brake: 0,
    };

    for (const output of this.outputs) {
      output.releaseAll();
    }
    this.released = true;
  }

  close(): void {
    clearInterval(this.tick);
    this.releaseAll();
    for (const output of this.outputs) {
      output.close();
    }
  }
}
