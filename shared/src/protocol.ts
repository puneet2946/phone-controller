
export const PROTOCOL_VERSION = 1;

export type ControlsState = {
    steering: number;
    throttle: number;
    brake: number;
};

export type DiscreteAction =
    | "gearUp"
    | "gearDown"
    | "drs"
    | "pause";

export type HelloMessage = {
    type: "hello";
    protocolVersion: number;
};

export type PairMessage = {
    type: "pair";
    pairingCode: string;
};

export type ResumeMessage = {
    type: "resume";
    sessionToken: string;
};

export type ControlsSnapshotMessage = {
    type: "controls";
    sequence: number;
    state: ControlsState;
};

export type ActionMessage = {
    type: "action";
    actionId: string;
    action: DiscreteAction;
};

export type ClientMessage =
    | HelloMessage
    | PairMessage
    | ResumeMessage
    | ControlsSnapshotMessage
    | ActionMessage;

export type PairResultMessage =
    | {
        type: "pairResult";
        accepted: true;
        sessionToken: string;
    }
    | {
        type: "pairResult";
        accepted: false;
        reason: string;
    };

export type ConnectionStatusMessage = {
    type: "status";
    connected: boolean;
    message: string;
};

export type ErrorCode =
    | "invalid_message"
    | "unauthorized"
    | "unsupported_version"
    | "session_expired"
    | "server_error";

export type ErrorMessage = {
    type: "error";
    code: ErrorCode;
    message: string;
};

export type ServerMessage =
    | PairResultMessage
    | ConnectionStatusMessage
    | ErrorMessage;
