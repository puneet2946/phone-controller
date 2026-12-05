import type {
  ClientMessage,
  ControlsSnapshotMessage,
} from "./protocol";

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isControlsSnapshotMessage(
  value: unknown,
): value is ControlsSnapshotMessage {
  if (!isRecord(value) || value.type !== "controls") {
    return false;
  }

  if (!Number.isInteger(value.sequence)) {
    return false;
  }

  const state = value.state;

  if (!isRecord(state)) {
    return false;
  }

  const { steering, throttle, brake } = state;

  if (
    typeof steering !== "number" ||
    typeof throttle !== "number" ||
    typeof brake !== "number" ||
    !Number.isFinite(steering) ||
    !Number.isFinite(throttle) ||
    !Number.isFinite(brake)
  ) {
    return false;
  }

  return (
    steering >= -1 &&
    steering <= 1 &&
    throttle >= 0 &&
    throttle <= 1 &&
    brake >= 0 &&
    brake <= 1
  );
}

export function isClientMessage(value: unknown): value is ClientMessage {
  if (!isRecord(value)) {
    return false;
  }

  switch (value.type) {
    case "hello":
      return Number.isInteger(value.protocolVersion);

    case "pair":
      return (
        typeof value.pairingCode === "string" &&
        value.pairingCode.length > 0
      );

    case "resume":
      return (
        typeof value.sessionToken === "string" &&
        value.sessionToken.length > 0
      );

    case "controls":
      return isControlsSnapshotMessage(value);

    case "action":
      return (
        typeof value.actionId === "string" &&
        value.actionId.length > 0 &&
        (
          value.action === "gearUp" ||
          value.action === "gearDown" ||
          value.action === "drs" ||
          value.action === "pause"
        )
      );

    default:
      return false;
  }
}
