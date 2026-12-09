import type { ControlsState, DiscreteAction } from "@pc/shared";

export interface ControlOutput {
  update(state: ControlsState): void;
  performAction(action: DiscreteAction): void;
  releaseAll(): void;
  close(): void;
}
