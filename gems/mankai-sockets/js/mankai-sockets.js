// Dependency-free browser client for mankai-sockets. See PROTOCOL.md for the wire contract.

const PROTOCOL = "mankai.sockets.v1";
// Reconnecting would fail the same way: an invalid frame, failed authentication, too many
// subscriptions (re-sent on every reconnect) or too many connections.
const NO_RECONNECT = [4400, 4401, 4429, 4430];

function buildUrl(url) {
  const value = typeof url === "function" ? url() : url;
  if (typeof value !== "string" || value.length === 0) {
    throw new Error("socket url must be a non-empty string or a function returning one");
  }
  if (value.startsWith("ws://") || value.startsWith("wss://")) return value;
  if (value.startsWith("/") && typeof location !== "undefined") {
    const scheme = location.protocol === "https:" ? "wss:" : "ws:";
    return `${scheme}//${location.host}${value}`;
  }
  throw new Error("socket url must be a path or a ws:// or wss:// URL");
}

function delayFor(attempt, minDelay, maxDelay) {
  const ceiling = Math.min(maxDelay, minDelay * 2 ** attempt);
  return Math.random() * ceiling;
}

export function createConsumer(url, options = {}) {
  const reconnect = {minDelay: 500, maxDelay: 30_000, ...(options.reconnect || {})};
  const logger = options.logger || null;
  const SocketImpl = options.WebSocket || (typeof WebSocket !== "undefined" ? WebSocket : null);

  let socket = null;
  let welcomeReceived = false;
  let stopped = false;
  let connecting = false;
  let attempts = 0;
  let reconnectTimer = null;
  let subscriptionNumber = 0;
  let refNumber = 0;
  const subscriptions = [];
  const pending = new Map();

  function log(level, message) {
    if (logger && typeof logger[level] === "function") logger[level](`[mankai-sockets] ${message}`);
  }

  function send(frame) {
    if (!socket || socket.readyState !== 1) return false;
    socket.send(JSON.stringify(frame));
    return true;
  }

  function settlePending(reason) {
    for (const {reject} of pending.values()) reject(new Error(reason));
    pending.clear();
  }

  function rejectSubscription(subscription, reason) {
    const index = subscriptions.indexOf(subscription);
    if (index !== -1) subscriptions.splice(index, 1);
    subscription.active = false;
    if (typeof subscription.callbacks.rejected === "function") {
      subscription.callbacks.rejected(reason);
    }
  }

  function handle(frame) {
    switch (frame.type) {
      case "welcome":
        welcomeReceived = true;
        attempts = 0;
        for (const subscription of subscriptions.slice()) {
          send({type: "subscribe", id: subscription.id, channel: subscription.params.channel,
            params: subscription.params.params || {}});
        }
        break;
      case "subscribed": {
        const subscription = subscriptions.find((item) => item.id === frame.id);
        if (!subscription) break;
        subscription.active = true;
        if (typeof subscription.callbacks.connected === "function") {
          subscription.callbacks.connected(frame.data);
        }
        break;
      }
      case "rejected": {
        const subscription = subscriptions.find((item) => item.id === frame.id);
        if (subscription) rejectSubscription(subscription, frame.reason);
        break;
      }
      case "message": {
        const subscription = subscriptions.find((item) => item.id === frame.id);
        if (!subscription) break;
        subscription.lastStreamId = frame.stream_id;
        if (typeof subscription.callbacks.received === "function") {
          subscription.callbacks.received(frame.data);
        }
        break;
      }
      case "ack": {
        const entry = pending.get(frame.ref);
        if (entry) {
          pending.delete(frame.ref);
          entry.resolve(frame.data);
        }
        break;
      }
      case "error": {
        const entry = pending.get(frame.ref);
        if (entry) {
          pending.delete(frame.ref);
          entry.reject(new Error(frame.reason || "error"));
        }
        break;
      }
      case "ping":
        send({type: "pong"});
        break;
      case "pong":
        break;
      default:
        log("warn", `unknown frame type ${String(frame.type)}`);
    }
  }

  function onClose(event) {
    welcomeReceived = false;
    connecting = false;
    socket = null;
    settlePending("not connected");
    // Only subscriptions the server accepted hear about the disconnect; rejected and
    // unsubscribed ones are gone.
    for (const subscription of subscriptions.slice()) {
      if (!subscription.active) continue;
      subscription.active = false;
      if (typeof subscription.callbacks.disconnected === "function") {
        subscription.callbacks.disconnected();
      }
    }
    if (event && typeof event.code === "number") log("info", `closed (${event.code})`);
    const code = event && event.code;
    if (stopped || NO_RECONNECT.includes(code)) return;

    const wait = delayFor(attempts, reconnect.minDelay, reconnect.maxDelay);
    attempts += 1;
    log("info", `reconnecting in ${Math.round(wait)}ms`);
    clearTimeout(reconnectTimer);
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      if (!stopped) connect();
    }, wait);
  }

  async function tokenFor() {
    if (options.token === undefined || options.token === null) return null;
    const value = typeof options.token === "function" ? await options.token() : options.token;
    if (typeof value !== "string") throw new Error("token must be a string");
    return value;
  }

  async function onOpen(current) {
    try {
      const token = await tokenFor();
      if (socket !== current || stopped) return;
      const frame = {type: "hello"};
      if (token) frame.token = token;
      send(frame);
    } catch (error) {
      log("warn", "could not get a token");
      if (socket === current) current.close();
    }
  }

  function connect() {
    if (stopped || connecting || (socket && (socket.readyState === 0 || socket.readyState === 1))) return;
    if (!SocketImpl) throw new Error("no WebSocket implementation available; pass {WebSocket: Impl}");
    let address;
    try {
      address = buildUrl(url);
    } catch (error) {
      log("error", error.message);
      return;
    }
    connecting = true;
    log("debug", `connecting to ${address}`);
    const current = new SocketImpl(address, PROTOCOL);
    socket = current;
    current.onopen = () => onOpen(current);
    current.onmessage = (event) => {
      try {
        handle(JSON.parse(event.data));
      } catch (error) {
        log("warn", "invalid frame received");
      }
    };
    current.onclose = onClose;
    current.onerror = () => log("warn", "socket error");
  }

  function create(subscriptionParams, callbacks = {}) {
    subscriptionNumber += 1;
    const subscription = {
      id: `s${subscriptionNumber}`,
      params: subscriptionParams || {},
      callbacks,
      active: false,
      lastStreamId: null,
      perform(name, data = {}) {
        if (!welcomeReceived) return Promise.reject(new Error("not connected"));
        refNumber += 1;
        const ref = `r${refNumber}`;
        return new Promise((resolve, reject) => {
          pending.set(ref, {resolve, reject});
          const sent = send({type: "action", id: this.id, name, data, ref});
          if (!sent) {
            pending.delete(ref);
            reject(new Error("not connected"));
          }
        });
      },
      unsubscribe() {
        const index = subscriptions.indexOf(this);
        if (index !== -1) subscriptions.splice(index, 1);
        this.active = false;
        if (welcomeReceived) send({type: "unsubscribe", id: this.id});
      },
    };
    subscriptions.push(subscription);
    if (welcomeReceived) {
      send({type: "subscribe", id: subscription.id, channel: subscription.params.channel,
        params: subscription.params.params || {}});
    }
    return subscription;
  }

  return {
    connect,
    close() {
      stopped = true;
      connecting = false;
      clearTimeout(reconnectTimer);
      reconnectTimer = null;
      settlePending("closed");
      if (socket) socket.close(1000, "closed");
      socket = null;
      welcomeReceived = false;
    },
    subscriptions: {create},
  };
}
