import { WebSocket, WebSocketServer } from "ws";
import { PairingManager } from "./pairing";
import { PhoneClient } from "./client";
import { KeyboardBridge, ControlProcessor } from "./input";
import { MidiBridge } from "./midi";

const HOST = "127.0.0.1";
const PORT = 8080;
const HEARTBEAT_INTERVAL_MS = 5_000;

const pairing = new PairingManager();
const keyboard = new KeyboardBridge();
const midi = new MidiBridge();
const controls = new ControlProcessor([keyboard, midi]);

const wss = new WebSocketServer({
  host: HOST,
  port: PORT,
  maxPayload: 16 * 1024,
  perMessageDeflate: false,
});

type LivenessSocket = WebSocket & { isAlive?: boolean };

let activeController: WebSocket | null = null;
let shuttingDown = false;

wss.on("connection", (socket: LivenessSocket, request) => {
  console.log(`Client connected from ${request.socket.remoteAddress}`);

  socket.isAlive = true;
  socket.on("pong", () => {
    socket.isAlive = true;
  });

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
      controls.performAction(message.action);
    },

    onDisconnected: (clientSocket) => {
      if (activeController === clientSocket) {
        activeController = null;
        controls.releaseAll();
        console.log("Active controller disconnected.");
      } else {
        console.log("Unauthenticated client disconnected.");
      }
    },

    onPairingCodeRotated: (newCode) => {
      console.log(`Pairing code rotated after failed attempts: ${newCode}`);
    },
  });
});

const heartbeat = setInterval(() => {
  for (const client of wss.clients as Set<LivenessSocket>) {
    if (client.isAlive === false) {
      console.warn("Terminating unresponsive WebSocket client.");
      client.terminate();
      continue;
    }
    client.isAlive = false;
    client.ping();
  }
}, HEARTBEAT_INTERVAL_MS);
heartbeat.unref();

function shutdown(): void {
  if (shuttingDown) return;
  shuttingDown = true;

  console.log("\nShutting down controller server...");
  clearInterval(heartbeat);

  controls.close();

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

console.log(`Server listening on ws://${HOST}:${PORT}`);
console.log(`Pairing code: ${pairing.getPairingCode()}`);
