import { afterEach, describe, expect, it, vi } from "vitest";
import type { ControlsState, DiscreteAction } from "@pc/shared";
import { ControlProcessor } from "./input";
import type { ControlOutput } from "./output";

class FakeOutput implements ControlOutput {
  updates: ControlsState[] = [];
  actions: DiscreteAction[] = [];
  releaseCount = 0;
  closed = false;

  update(state: ControlsState): void {
    this.updates.push(state);
  }

  performAction(action: DiscreteAction): void {
    this.actions.push(action);
  }

  releaseAll(): void {
    this.releaseCount += 1;
  }

  close(): void {
    this.closed = true;
  }
}

describe("ControlProcessor", () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it("forwards controls and actions to all outputs and releases once on failsafe timeout", () => {
    vi.useFakeTimers();
    let clock = 1_000;

    const outA = new FakeOutput();
    const outB = new FakeOutput();
    const processor = new ControlProcessor([outA, outB], 250, () => clock);

    processor.update({ steering: 0.4, throttle: 0.9, brake: 0 });
    processor.process();

    expect(outA.updates).toEqual([{ steering: 0.4, throttle: 0.9, brake: 0 }]);
    expect(outB.updates).toEqual([{ steering: 0.4, throttle: 0.9, brake: 0 }]);

    processor.performAction("gearUp");
    expect(outA.actions).toEqual(["gearUp"]);
    expect(outB.actions).toEqual(["gearUp"]);

    // Advance beyond failsafe threshold (250ms)
    clock += 260;
    processor.process();
    processor.process();

    // Release should fire once per silence episode, not spam every tick
    expect(outA.releaseCount).toBe(1);
    expect(outB.releaseCount).toBe(1);

    processor.close();
    expect(outA.closed).toBe(true);
    expect(outB.closed).toBe(true);
  });
});
