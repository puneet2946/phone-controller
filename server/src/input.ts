import { spawn, type ChildProcess } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { ControlsState, DiscreteAction } from "@pc/shared";
import type { MidiBridge } from "./midi";

type Key =
  | "left"
  | "right"
  | "throttle"
  | "brake"
  | "gearUp"
  | "gearDown"
  | "drs"
  | "pause";

export class KeyboardBridge {
  private process: ChildProcess;
  private ready = false;
  private heldKeys = new Set<Key>();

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
      console.error(`Keyboard bridge exited with code ${code}`);
    });
  }

  private send(command: object): void {
    const stdin = this.process.stdin;
    if (!this.ready || !stdin || !stdin.writable) return;
    stdin.write(`${JSON.stringify(command)}\n`);
  }

  setKey(key: Key, down: boolean): void {
    if (!this.ready) return;

    if (down && !this.heldKeys.has(key)) {
      this.heldKeys.add(key);
      this.send({ type: "keyDown", key });
    } else if (!down && this.heldKeys.has(key)) {
      this.heldKeys.delete(key);
      this.send({ type: "keyUp", key });
    }
  }

  releaseAll(): void {
    if (this.ready) {
      this.send({ type: "releaseAll" });
    }
    this.heldKeys.clear();
  }

  tap(key: Key): void {
    if (!this.ready || this.heldKeys.has(key)) return;

    this.send({ type: "keyDown", key });

    setTimeout(() => {
      if (this.ready) {
        this.send({ type: "keyUp", key });
      }
    }, 80);
  }

  performAction(action: DiscreteAction): void {
    const keyMap: Record<DiscreteAction, Key> = {
      gearUp: "gearUp",
      gearDown: "gearDown",
      drs: "drs",
      pause: "pause",
    };

    this.tap(keyMap[action]);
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
  private midiReleased = false;
  private readonly failsafeMs = 250;
  private readonly tick: ReturnType<typeof setInterval>;

  constructor(
    private readonly keyboard: KeyboardBridge,
    private readonly midi: MidiBridge,
  ) {
    this.tick = setInterval(() => this.process(), 1000 / 60);
  }

  update(state: ControlsState): void {
    this.latestState = state;
    this.lastSnapshotAt = Date.now();
    this.midiReleased = false;
  }

  private process(): void {
    if (
      this.lastSnapshotAt === 0 ||
      Date.now() - this.lastSnapshotAt > this.failsafeMs
    ) {
      this.keyboard.releaseAll();

      if (!this.midiReleased) {
        this.midi.releaseAll();
        this.midiReleased = true;
      }

      return;
    }

    const { steering, throttle, brake } = this.latestState;

    this.keyboard.setKey("left", steering < -0.15);
    this.keyboard.setKey("right", steering > 0.15);
    this.keyboard.setKey("throttle", throttle > 0.1);
    this.keyboard.setKey("brake", brake > 0.1);

    this.midi.update(this.latestState);
  }

  releaseAll(): void {
    this.lastSnapshotAt = 0;
    this.latestState = {
      steering: 0,
      throttle: 0,
      brake: 0,
    };

    this.keyboard.releaseAll();
    this.midi.releaseAll();
    this.midiReleased = true;
  }

  close(): void {
    clearInterval(this.tick);
    this.releaseAll();
  }
}
