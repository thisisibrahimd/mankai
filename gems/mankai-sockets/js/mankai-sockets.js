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
  if (minDelay <= 0 || maxDelay <= 0) return 0;
  const ceiling = Math.min(maxDelay, minDelay * 2 ** attempt);
  return Math.random() * ceiling;
}

function errorMessage(reason, fallback) {
  return typeof reason === "string" && reason.length > 0 ? reason : fallback;
}

export function createConsumer(url, options = {}) {
  const opts = options || {};
  const reconnect = {minDelay: 500, maxDelay: 30_000, ...(opts.reconnect || {})};
  const logger = opts.logger || null;
  const SocketImpl = opts.WebSocket || (typeof WebSocket !== "undefined" ? WebSocket : null);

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

  function invokeCallback(callback, name, ...args) {
    if (typeof callback !== "function") return;
    try {
      callback(...args);
    } catch (error) {
      log("warn", `${name} callback failed`);
    }
  }

  function safeClose(target, code, reason) {
    try {
      if (code === undefined) target.close();
      else target.close(code, reason);
      return true;
    } catch (error) {
      log("warn", "socket close failed");
      return false;
    }
  }

  function send(frame) {
    if (!socket || socket.readyState !== 1) return false;
    socket.send(JSON.stringify(frame));
    return true;
  }

  function sendSubscribe(subscription) {
    try {
      send({
        type: "subscribe",
        id: subscription.id,
        channel: subscription.params.channel,
        params: subscription.params.params || {},
      });
    } catch (error) {
      log("warn", "could not send subscribe");
    }
  }

  function settlePending(reason) {
    const message = errorMessage(reason, "error");
    const entries = Array.from(pending.values());
    pending.clear();
    for (const {reject} of entries) reject(new Error(message));
  }

  function settlePendingFor(subscriptionId, reason) {
    const message = errorMessage(reason, "error");
    const entries = [];
    for (const [ref, entry] of pending) {
      if (entry.subscriptionId === subscriptionId) {
        pending.delete(ref);
        entries.push(entry);
      }
    }
    for (const {reject} of entries) reject(new Error(message));
  }

  function rejectSubscription(subscription, reason) {
    const index = subscriptions.indexOf(subscription);
    if (index !== -1) subscriptions.splice(index, 1);
    subscription.active = false;
    settlePendingFor(subscription.id, errorMessage(reason, "rejected"));
    invokeCallback(subscription.callbacks.rejected, "rejected", reason);
  }

  function scheduleReconnect() {
    const wait = delayFor(attempts, reconnect.minDelay, reconnect.maxDelay);
    attempts += 1;
    log("info", `reconnecting in ${Math.round(wait)}ms`);
    clearTimeout(reconnectTimer);
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      if (stopped) return;
      connect();
      if (!stopped && !connecting && !socket) scheduleReconnect();
    }, wait);
  }

  function handle(current, frame) {
    switch (frame.type) {
      case "welcome":
        welcomeReceived = true;
        attempts = 0;
        for (const subscription of subscriptions.slice()) {
          if (stopped || !welcomeReceived || socket !== current) break;
          if (!subscriptions.includes(subscription)) continue;
          sendSubscribe(subscription);
        }
        break;
      case "subscribed": {
        const subscription = subscriptions.find((item) => item.id === frame.id);
        if (!subscription) break;
        subscription.active = true;
        invokeCallback(subscription.callbacks.connected, "connected", frame.data);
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
        invokeCallback(subscription.callbacks.received, "received", frame.data);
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
          entry.reject(new Error(errorMessage(frame.reason, "error")));
        }
        break;
      }
      case "ping":
        try {
          send({type: "pong"});
        } catch (error) {
          log("warn", "could not send pong");
        }
        break;
      case "pong":
        break;
      default: {
        const type = typeof frame.type === "string" ? frame.type : typeof frame.type;
        log("warn", `unknown frame type ${type}`);
      }
    }
  }

  function onClose(current, event) {
    if (socket !== current) return;
    welcomeReceived = false;
    connecting = false;
    socket = null;
    settlePending("not connected");
    // Only subscriptions the server accepted hear about the disconnect; rejected and
    // unsubscribed ones are gone.
    const active = [];
    for (const subscription of subscriptions) {
      if (subscription.active) active.push(subscription);
      subscription.active = false;
    }
    for (const subscription of active) {
      if (!subscriptions.includes(subscription)) continue;
      invokeCallback(subscription.callbacks.disconnected, "disconnected");
    }
    if (event && typeof event.code === "number") log("info", `closed (${event.code})`);
    const code = event ? event.code : undefined;
    if (stopped || connecting || socket || NO_RECONNECT.includes(code)) return;

    scheduleReconnect();
  }

  async function tokenFor() {
    if (opts.token === undefined || opts.token === null) return null;
    const value = typeof opts.token === "function" ? await opts.token() : opts.token;
    if (typeof value !== "string") throw new Error("token must be a string");
    return value;
  }

  async function onOpen(current) {
    if (socket !== current || stopped) return;
    let token;
    try {
      token = await tokenFor();
    } catch (error) {
      if (socket !== current || stopped) return;
      log("warn", "could not get a token");
      safeClose(current);
      if (socket === current) onClose(current, {code: 1006});
      return;
    }
    if (socket !== current || stopped) return;
    const frame = {type: "hello"};
    if (token) frame.token = token;
    let sent = false;
    try {
      sent = send(frame);
    } catch (error) {
      if (socket !== current || stopped) return;
      log("warn", "could not send hello");
      safeClose(current);
      if (socket === current) onClose(current, {code: 1006});
      return;
    }
    if (!sent && socket === current && !stopped) {
      log("warn", "could not send hello");
      safeClose(current);
      if (socket === current) onClose(current, {code: 1006});
    }
  }

  function connect() {
    if (stopped || connecting || socket) return;
    if (!SocketImpl) throw new Error("no WebSocket implementation available; pass {WebSocket: Impl}");
    const hadReconnectTimer = reconnectTimer !== null;
    clearTimeout(reconnectTimer);
    reconnectTimer = null;
    let address;
    try {
      address = buildUrl(url);
    } catch (error) {
      log("error", error && typeof error.message === "string" ? error.message : "invalid socket url");
      if (hadReconnectTimer && !stopped && !connecting && !socket) scheduleReconnect();
      return;
    }
    if (stopped || connecting || socket) return;
    connecting = true;
    log("debug", `connecting to ${address}`);
    let current;
    try {
      current = new SocketImpl(address, PROTOCOL);
    } catch (error) {
      connecting = false;
      socket = null;
      log("error", "could not open socket");
      if (hadReconnectTimer && !stopped && !connecting && !socket) scheduleReconnect();
      return;
    }
    socket = current;
    current.onopen = () => onOpen(current);
    current.onmessage = (event) => {
      if (socket !== current || stopped) return;
      let frame;
      try {
        if (!event || typeof event.data !== "string") throw new Error("non-text frame");
        frame = JSON.parse(event.data);
      } catch (error) {
        log("warn", "invalid frame received");
        return;
      }
      if (!frame || typeof frame !== "object" || Array.isArray(frame)) {
        log("warn", "invalid frame received");
        return;
      }
      handle(current, frame);
    };
    current.onclose = (event) => onClose(current, event);
    current.onerror = () => {
      if (socket === current && !stopped) log("warn", "socket error");
    };
  }

  function create(subscriptionParams, callbacks = {}) {
    subscriptionNumber += 1;
    const subscription = {
      id: `s${subscriptionNumber}`,
      params: subscriptionParams || {},
      callbacks: callbacks || {},
      active: false,
      lastStreamId: null,
      perform(name, data = {}) {
        if (!subscriptions.includes(this)) return Promise.reject(new Error("not subscribed"));
        if (stopped || !welcomeReceived) return Promise.reject(new Error("not connected"));
        refNumber += 1;
        const ref = `r${refNumber}`;
        return new Promise((resolve, reject) => {
          pending.set(ref, {resolve, reject, subscriptionId: this.id});
          let sent;
          try {
            sent = send({type: "action", id: this.id, name, data, ref});
          } catch (error) {
            pending.delete(ref);
            reject(error);
            return;
          }
          if (!sent) {
            pending.delete(ref);
            reject(new Error("not connected"));
          }
        });
      },
      unsubscribe() {
        const index = subscriptions.indexOf(this);
        this.active = false;
        if (index === -1) return;
        subscriptions.splice(index, 1);
        settlePendingFor(this.id, "not subscribed");
        if (welcomeReceived) {
          try {
            send({type: "unsubscribe", id: this.id});
          } catch (error) {
            log("warn", "could not send unsubscribe");
          }
        }
      },
    };
    subscriptions.push(subscription);
    if (welcomeReceived) sendSubscribe(subscription);
    return subscription;
  }

  return {
    connect,
    close() {
      stopped = true;
      connecting = false;
      welcomeReceived = false;
      clearTimeout(reconnectTimer);
      reconnectTimer = null;
      for (const subscription of subscriptions) subscription.active = false;
      const current = socket;
      socket = null;
      settlePending("closed");
      if (current) safeClose(current, 1000, "closed");
    },
    subscriptions: {create},
  };
}
