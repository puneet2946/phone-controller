import { WebSocket, WebSocketServer } from "ws";
import { PairingManager } from "./pairing";
import { PhoneClient } from "./client";
import { KeyboardBridge, ControlProcessor } from "./input";
import { MidiBridge } from "./midi";

const PORT = 8080;
const pairing = new PairingManager();

const keyboard = new KeyboardBridge();
const midi = new MidiBridge();
const controls = new ControlProcessor(keyboard, midi);

const wss = new WebSocketServer({
  port: PORT,
  maxPayload: 16 * 1024,
  perMessageDeflate: false,
});

let activeController: WebSocket | null = null;
let shuttingDown = false;

function releaseControls(): void {
  controls.releaseAll();
}

wss.on("connection", (socket, request) => {
  console.log(`Client connected from ${request.socket.remoteAddress}`);

  new PhoneClient(socket, pairing, {
    onAuthenticated: (clientSocket) => {
      if (shuttingDown) return false;
      if (activeController && activeController !== clientSocket) return false;

      activeController = clientSocket;
      console.log("Phone authenticated. Controller is active.");
      return true;
    },

    onControls: (message) => {
      controls.update(message.state);
    },

    onAction: (message) => {
      keyboard.performAction(message.action);
      midi.performAction(message.action);
    },

    onDisconnected: (clientSocket) => {
      if (activeController === clientSocket) {
        activeController = null;
        releaseControls();
        console.log("Active controller disconnected.");
      } else {
        console.log("Unauthenticated client disconnected.");
      }
    },
  });
});

function shutdown(): void {
  if (shuttingDown) return;
  shuttingDown = true;

  console.log("\nShutting down controller server...");

  controls.close();
  midi.close();
  keyboard.close();

  if (activeController?.readyState === WebSocket.OPEN) {
    activeController.close(1001, "Server shutting down");
  }

  wss.close(() => {
    console.log("WebSocket server closed.");
    process.exit(0);
  });

  setTimeout(() => process.exit(1), 3000).unref();
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);

console.log(`Server listening on ws://0.0.0.0:${PORT}`);
console.log(`Pairing code: ${pairing.getPairingCode()}`);
