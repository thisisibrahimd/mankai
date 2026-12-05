// The demo chat page. Loaded by app/templates/chat/show.html.erb; served from public/js by the
// Rack::Static middleware in config/app.rb.
import {createConsumer} from "./mankai-sockets.js";

const root = document.getElementById("chat");
const room = Number(root.dataset.room);
const messages = document.getElementById("messages");
const status = document.getElementById("status");
const form = document.getElementById("chat-form");
const input = document.getElementById("chat-input");
const button = form.querySelector("button");

function setEnabled(enabled) {
  input.disabled = !enabled;
  button.disabled = !enabled;
}

const consumer = createConsumer("/sockets", {
  // Called before every connect and reconnect, so each attempt gets a fresh token.
  token: async () => {
    const response = await fetch("/chat/token", {credentials: "same-origin"});
    if (!response.ok) throw new Error(`token request failed (${response.status})`);
    return response.text();
  },
});

const subscription = consumer.subscriptions.create(
  {channel: "chat", params: {room}},
  {
    connected(data) {
      status.textContent = `Joined room ${data.room} at ${data.joined_at}`;
      setEnabled(true);
    },
    received(data) {
      const item = document.createElement("li");
      item.textContent = `${data.user_id}: ${data.body}`;
      messages.appendChild(item);
    },
    rejected(reason) {
      status.textContent = `Rejected: ${reason}`;
      setEnabled(false);
    },
    disconnected() {
      status.textContent = "Disconnected, reconnecting…";
      setEnabled(false);
    },
  },
);

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  try {
    // perform rejects until the connection is welcomed, and on an error reply.
    await subscription.perform("speak", {body: input.value});
    input.value = "";
  } catch (error) {
    status.textContent = `Not sent: ${error.message}`;
  }
});

consumer.connect();
