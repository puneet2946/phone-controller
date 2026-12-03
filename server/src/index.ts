import { WebSocketServer } from "ws";

const PORT = 8080;
const wss = new WebSocketServer({ port: PORT });

wss.on("connection", (socket, request) => {
    console.log(`client connected from ${request.socket.remoteAddress}`);

    socket.on("message", (raw) => {
        console.log("received:", raw.toString());
    });

    socket.on("close", () => console.log("client disconnected"));
    socket.on("error", (error) => console.error("socket error:", error));
});

console.log(`server listening on ws://0.0.0.0:${PORT}`);