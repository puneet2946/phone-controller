
import { useEffect, useRef, useState } from "react";
import { PROTOCOL_VERSION } from "@pc/shared";

type ConnectionState =
  | "connecting"
  | "waiting"
  | "pairing"
  | "connected"
  | "error";

const SERVER_URL = `ws://${window.location.hostname}:8080`;
const TOKEN_KEY = "pc_session_token";

function App() {
  const [connection, setConnection] = useState<ConnectionState>("connecting");
  const [message, setMessage] = useState("Connecting to Mac...");
  const [code, setCode] = useState("");

  const socketRef = useRef<WebSocket | null>(null);

  useEffect(() => {
    const socket = new WebSocket(SERVER_URL);
    socketRef.current = socket;

    socket.onopen = () => {
      socket.send(
        JSON.stringify({
          type: "hello",
          protocolVersion: PROTOCOL_VERSION,
        })
      );
    };

    socket.onmessage = (event) => {
      const data = JSON.parse(event.data);

      switch (data.type) {
        case "helloResult": {
          if (!data.accepted) {
            setConnection("error");
            setMessage(data.reason);
            return;
          }

          const savedToken = localStorage.getItem(TOKEN_KEY);

          if (savedToken) {
            socket.send(
              JSON.stringify({
                type: "resume",
                sessionToken: savedToken,
              })
            );
            setConnection("pairing");
            setMessage("Resuming previous session...");
          } else {
            setConnection("waiting");
            setMessage("Enter the pairing code displayed on your Mac.");
          }
          break;
        }

        case "pairResult":
          if (!data.accepted) {
            setConnection("error");
            setMessage(data.reason);
            return;
          }

          localStorage.setItem(TOKEN_KEY, data.sessionToken);
          setConnection("connected");
          setMessage("Phone successfully paired!");
          break;

        case "resumeResult":
          if (!data.accepted) {
            localStorage.removeItem(TOKEN_KEY);
            setConnection("error");
            setMessage(data.reason);
            return;
          }

          setConnection("connected");
          setMessage("Session restored successfully.");
          break;

        case "status":
          if (data.connected) {
            setConnection("connected");
            setMessage(data.message);
          }
          break;

        case "error":
          setMessage(data.message);
          break;
      }
    };

    socket.onerror = () => {
      setConnection("error");
      setMessage("Could not connect to the Mac server.");
    };

    socket.onclose = () => {
      if (socketRef.current === socket) {
        setConnection((current) =>
          current === "connected" ? "error" : current
        );
        setMessage("Connection closed. Refresh to reconnect.");
      }
    };

    return () => {
      socket.close();
      socketRef.current = null;
    };
  }, []);

  function handlePair() {
    const socket = socketRef.current;

    if (!socket || socket.readyState !== WebSocket.OPEN) {
      setMessage("Server connection is not ready.");
      return;
    }

    if (!/^\d{6}$/.test(code)) {
      setMessage("Enter a valid six-digit pairing code.");
      return;
    }

    setConnection("pairing");
    setMessage("Sending pairing request...");

    socket.send(
      JSON.stringify({
        type: "pair",
        pairingCode: code,
      })
    );
  }

  return (
    <main style={styles.page}>
      <section style={styles.card}>
        <div style={styles.icon}>⌘</div>

        <h1>Phone Controller</h1>

        <p style={styles.subtitle}>
          Connect your phone to your Mac
        </p>

        <div style={styles.status}>
          <span
            style={{
              ...styles.dot,
              background:
                connection === "connected"
                  ? "#22c55e"
                  : connection === "error"
                    ? "#ef4444"
                    : "#eab308",
            }}
          />
          {connection.toUpperCase()}
        </div>

        <p style={styles.message}>{message}</p>

        {connection === "waiting" && (
          <div style={styles.form}>
            <input
              value={code}
              onChange={(event) =>
                setCode(event.target.value.replace(/\D/g, "").slice(0, 6))
              }
              placeholder="000000"
              inputMode="numeric"
              maxLength={6}
              style={styles.input}
            />

            <button onClick={handlePair} style={styles.button}>
              Pair Device
            </button>
          </div>
        )}

        {connection === "connected" && (
          <div style={styles.success}>
            Your phone is paired with your Mac.
          </div>
        )}
      </section>
    </main>
  );
}

const styles: Record<string, React.CSSProperties> = {
  page: {
    minHeight: "100dvh",
    background: "#090d18",
    color: "#fff",
    display: "flex",
    alignItems: "center",
    justifyContent: "center",
    padding: 24,
    fontFamily: "system-ui, sans-serif",
  },
  card: {
    width: "100%",
    maxWidth: 380,
    background: "#141c2e",
    border: "1px solid #27344d",
    borderRadius: 20,
    padding: 28,
    textAlign: "center",
  },
  icon: {
    fontSize: 42,
    color: "#60a5fa",
  },
  subtitle: {
    color: "#94a3b8",
    fontSize: 14,
  },
  status: {
    display: "inline-flex",
    alignItems: "center",
    gap: 8,
    background: "#1e293b",
    padding: "9px 15px",
    borderRadius: 30,
    fontSize: 12,
    marginTop: 20,
  },
  dot: {
    width: 9,
    height: 9,
    borderRadius: "50%",
  },
  message: {
    color: "#cbd5e1",
    fontSize: 14,
    margin: "20px 0",
  },
  form: {
    display: "grid",
    gap: 14,
  },
  input: {
    padding: 15,
    borderRadius: 10,
    border: "1px solid #334155",
    background: "#0f172a",
    color: "#fff",
    fontSize: 24,
    textAlign: "center",
    letterSpacing: 8,
    width: "100%",
  },
  button: {
    padding: 15,
    border: 0,
    borderRadius: 10,
    background: "#2563eb",
    color: "#fff",
    fontSize: 16,
    fontWeight: 600,
  },
  success: {
    padding: 15,
    background: "#14532d",
    borderRadius: 10,
    color: "#bbf7d0",
  },
};

export default App;
