import test from "node:test";
import assert from "node:assert/strict";
import {createConsumer} from "../mankai-sockets.js";

class FakeSocket {
  static instances = [];

  constructor(url, protocol) {
    this.url = url;
    this.protocol = protocol;
    this.readyState = 0;
    this.sent = [];
    FakeSocket.instances.push(this);
  }

  open() {
    this.readyState = 1;
    this.onopen && this.onopen();
  }

  send(data) {
    this.sent.push(JSON.parse(data));
  }

  receive(frame) {
    this.onmessage && this.onmessage({data: JSON.stringify(frame)});
  }

  close(code = 1000) {
    this.readyState = 3;
    this.onclose && this.onclose({code});
  }

  frames(type) {
    return this.sent.filter((frame) => frame.type === type);
  }
}

const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function connectedConsumer(options = {}) {
  const consumer = createConsumer("ws://example.test/sockets", {WebSocket: FakeSocket, ...options});
  consumer.connect();
  const socket = FakeSocket.instances.at(-1);
  socket.open();
  return {consumer, socket};
}

test("builds ws URLs from paths and rejects other schemes", () => {
  globalThis.location = {protocol: "https:", host: "example.test"};
  try {
    const consumer = createConsumer("/sockets", {WebSocket: FakeSocket});
    consumer.connect();
    assert.equal(FakeSocket.instances.at(-1).url, "wss://example.test/sockets");
    assert.equal(FakeSocket.instances.at(-1).protocol, "mankai.sockets.v1");
    const bad = createConsumer("http://example.test", {WebSocket: FakeSocket});
    bad.connect();
  } finally {
    delete globalThis.location;
  }
});

test("opens nothing before connect and ignores a second connect", () => {
  const before = FakeSocket.instances.length;
  const consumer = createConsumer("ws://example.test/sockets", {WebSocket: FakeSocket});
  consumer.subscriptions.create({channel: "chat"});
  assert.equal(FakeSocket.instances.length, before);
  consumer.connect();
  consumer.connect();
  assert.equal(FakeSocket.instances.length, before + 1);
});

test("sends hello, then subscriptions after welcome", async () => {
  const {consumer, socket} = connectedConsumer({token: "abc"});
  await flush();
  assert.deepEqual(socket.frames("hello"), [{type: "hello", token: "abc"}]);
  consumer.subscriptions.create({channel: "chat", params: {room: 1}});
  assert.equal(socket.frames("subscribe").length, 0);
  socket.receive({type: "welcome", session_id: "s"});
  assert.deepEqual(socket.frames("subscribe"), [
    {type: "subscribe", id: "s1", channel: "chat", params: {room: 1}},
  ]);
});

test("calls a token function on every connect", async () => {
  let calls = 0;
  const {consumer, socket} = connectedConsumer({token: () => `t${++calls}`, reconnect: {minDelay: 1, maxDelay: 2}});
  await flush();
  assert.deepEqual(socket.frames("hello"), [{type: "hello", token: "t1"}]);
  socket.close(3000);
  await wait(30);
  const next = FakeSocket.instances.at(-1);
  next.open();
  await flush();
  assert.equal(next.frames("hello")[0].token, "t2");
  consumer.close();
});

test("resolves perform on ack and rejects on error", async () => {
  const {consumer, socket} = connectedConsumer();
  await flush();
  socket.receive({type: "welcome"});
  const subscription = consumer.subscriptions.create({channel: "chat"});
  const promise = subscription.perform("speak", {body: "hi"});
  assert.equal(socket.frames("action")[0].name, "speak");
  socket.receive({type: "ack", ref: "r1"});
  assert.equal(await promise, undefined);
  const failing = subscription.perform("speak", {});
  socket.receive({type: "error", ref: "r2", reason: "unauthorized"});
  await assert.rejects(failing, /unauthorized/);
});

test("hands callbacks data and tracks the last stream", async () => {
  const {consumer, socket} = connectedConsumer();
  await flush();
  socket.receive({type: "welcome"});
  const seen = [];
  const subscription = consumer.subscriptions.create({channel: "chat"}, {
    connected: (data) => seen.push(["connected", data]),
    received: (data) => seen.push(["received", data]),
    rejected: (reason) => seen.push(["rejected", reason]),
    disconnected: () => seen.push(["disconnected"]),
  });
  socket.receive({type: "subscribed", id: "s1", data: {room: 1}});
  socket.receive({type: "message", id: "s1", stream_id: "chat:1", data: {body: "hi"}});
  assert.equal(subscription.lastStreamId, "chat:1");
  assert.deepEqual(seen, [["connected", {room: 1}], ["received", {body: "hi"}]]);
  socket.receive({type: "rejected", id: "s1", reason: "invalid"});
  assert.deepEqual(seen.at(-1), ["rejected", "invalid"]);
  socket.receive({type: "message", id: "s1", stream_id: "chat:1", data: {body: "ignored"}});
  assert.equal(seen.length, 3);
  socket.close(1001);
  assert.equal(seen.length, 3, "a rejected subscription does not hear about the disconnect");
  consumer.close();
});

test("answers ping with pong and does not log secrets", async () => {
  const lines = [];
  const logger = {debug: (m) => lines.push(m), info: (m) => lines.push(m), warn: (m) => lines.push(m)};
  const {socket} = connectedConsumer({token: "secret-token", logger});
  await flush();
  socket.receive({type: "ping"});
  assert.deepEqual(socket.frames("pong"), [{type: "pong"}]);
  assert.ok(lines.length > 0);
  assert.ok(lines.every((line) => !line.includes("secret")));
});

test("does not reconnect after a fatal code or close", async () => {
  const {socket} = connectedConsumer({reconnect: {minDelay: 1, maxDelay: 2}});
  const count = FakeSocket.instances.length;
  socket.close(4401);
  await wait(20);
  assert.equal(FakeSocket.instances.length, count);
  const other = connectedConsumer({reconnect: {minDelay: 1, maxDelay: 2}});
  const before = FakeSocket.instances.length;
  other.consumer.close();
  other.socket.close(1000);
  await wait(20);
  assert.equal(FakeSocket.instances.length, before);
});

test("unsubscribes and rejects pending performs on close", async () => {
  const {consumer, socket} = connectedConsumer();
  await flush();
  socket.receive({type: "welcome"});
  const first = consumer.subscriptions.create({channel: "chat"});
  const second = consumer.subscriptions.create({channel: "chat"});
  first.unsubscribe();
  assert.deepEqual(socket.frames("unsubscribe"), [{type: "unsubscribe", id: "s1"}]);
  const pending = second.perform("speak", {});
  consumer.close();
  await assert.rejects(pending, /closed/);
  await assert.rejects(consumer.subscriptions.create({channel: "chat"}).perform("speak", {}), /not connected/);
});

test("calls disconnected only for subscriptions the server accepted", async () => {
  const {consumer, socket} = connectedConsumer({reconnect: {minDelay: 1, maxDelay: 2}});
  await flush();
  socket.receive({type: "welcome"});
  const seen = [];
  const callbacks = (name) => ({
    disconnected: () => seen.push(name),
  });
  consumer.subscriptions.create({channel: "chat"}, callbacks("accepted"));
  consumer.subscriptions.create({channel: "chat"}, callbacks("rejected"));
  const left = consumer.subscriptions.create({channel: "chat"}, callbacks("unsubscribed"));
  consumer.subscriptions.create({channel: "chat"}, callbacks("pending"));
  socket.receive({type: "subscribed", id: "s1"});
  socket.receive({type: "rejected", id: "s2", reason: "invalid"});
  socket.receive({type: "subscribed", id: "s3"});
  left.unsubscribe();
  socket.close(1001);
  assert.deepEqual(seen, ["accepted"]);
  consumer.close();
});

test("resets the reconnect backoff after a successful connection", async (t) => {
  t.mock.method(Math, "random", () => 1);
  const lines = [];
  const logger = {info: (m) => lines.push(m), debug: () => {}, warn: () => {}};
  const delays = () => lines.filter((line) => line.includes("reconnecting")).map((line) => Number(line.match(/(\d+)ms/)[1]));
  const consumer = createConsumer("ws://example.test/sockets", {
    WebSocket: FakeSocket, logger, reconnect: {minDelay: 5, maxDelay: 1000},
  });
  consumer.connect();
  for (let i = 0; i < 3; i += 1) {
    FakeSocket.instances.at(-1).close(3000);
    await wait(delays().at(-1) + 15);
  }
  assert.deepEqual(delays(), [5, 10, 20]);
  const socket = FakeSocket.instances.at(-1);
  socket.open();
  await flush();
  socket.receive({type: "welcome"});
  socket.close(3000);
  assert.equal(delays().at(-1), 5);
  consumer.close();
});

test("does not reconnect after too many subscriptions (4429)", async () => {
  const {consumer, socket} = connectedConsumer({reconnect: {minDelay: 1, maxDelay: 2}});
  const count = FakeSocket.instances.length;
  socket.close(4429);
  await wait(20);
  assert.equal(FakeSocket.instances.length, count);
  consumer.close();
});

function createLogger() {
  const entries = [];
  const push = (level) => (message) => entries.push([level, message]);
  return {
    entries,
    logger: {debug: push("debug"), info: push("info"), warn: push("warn"), error: push("error")},
  };
}

async function trackPendingRefs(fn) {
  const live = [];
  const origSet = Map.prototype.set;
  const origDelete = Map.prototype.delete;
  Map.prototype.set = function trackedSet(key, value) {
    if (typeof key === "string" && /^r\d+$/.test(key) && !live.includes(key)) live.push(key);
    return origSet.call(this, key, value);
  };
  Map.prototype.delete = function trackedDelete(key) {
    if (typeof key === "string" && /^r\d+$/.test(key)) {
      const idx = live.indexOf(key);
      if (idx !== -1) live.splice(idx, 1);
    }
    return origDelete.call(this, key);
  };
  try {
    await fn();
  } finally {
    Map.prototype.set = origSet;
    Map.prototype.delete = origDelete;
  }
  return live;
}

test("clears active, notifies remaining subscriptions, and reconnects when disconnected throws", async (t) => {
  t.mock.method(Math, "random", () => 0);
  const {entries, logger} = createLogger();
  const {consumer, socket} = connectedConsumer({logger, reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => consumer.close());
  await flush();
  socket.receive({type: "welcome"});

  const seen = [];
  const sub1 = consumer.subscriptions.create({channel: "chat", params: {room: 1}}, {
    disconnected: () => {
      seen.push("s1");
      throw new Error("secret-callback-error-1");
    },
  });
  const sub2 = consumer.subscriptions.create({channel: "chat", params: {room: 2}}, {
    disconnected: () => {
      seen.push(["s2", sub1.active, sub2.active, sub3.active]);
      throw new Error("secret-callback-error-2");
    },
  });
  const sub3 = consumer.subscriptions.create({channel: "chat", params: {room: 3}}, {
    disconnected: () => seen.push("s3"),
  });

  socket.receive({type: "subscribed", id: "s1"});
  socket.receive({type: "subscribed", id: "s2"});
  socket.receive({type: "subscribed", id: "s3"});
  assert.equal(sub1.active, true);
  assert.equal(sub2.active, true);
  assert.equal(sub3.active, true);

  const before = FakeSocket.instances.length;
  assert.doesNotThrow(() => socket.close(3000));
  assert.equal(sub1.active, false);
  assert.equal(sub2.active, false);
  assert.equal(sub3.active, false);
  assert.deepEqual(seen, ["s1", ["s2", false, false, false], "s3"]);
  assert.ok(entries.some(([level, msg]) => level === "warn" && msg.includes("disconnected callback failed")));
  assert.ok(entries.every(([, msg]) => !msg.includes("secret-callback-error")));

  await flush();
  assert.equal(FakeSocket.instances.length, before + 1);
  const next = FakeSocket.instances.at(-1);
  next.open();
  await flush();
  next.receive({type: "welcome"});
  assert.deepEqual(next.frames("subscribe").map((frame) => frame.id), ["s1", "s2", "s3"]);
});

test("honors fatal codes and reentrant close, unsubscribe, or connect inside disconnected", async (t) => {
  t.mock.method(Math, "random", () => 0);

  // Subcase A: fatal code 4401 with throwing disconnected
  const fatalSeen = [];
  const fatal = connectedConsumer({reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => fatal.consumer.close());
  await flush();
  fatal.socket.receive({type: "welcome"});
  const f1 = fatal.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => { throw new Error("boom"); },
  });
  const f2 = fatal.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => fatalSeen.push("f2"),
  });
  fatal.socket.receive({type: "subscribed", id: "s1"});
  fatal.socket.receive({type: "subscribed", id: "s2"});
  const beforeFatal = FakeSocket.instances.length;
  assert.doesNotThrow(() => fatal.socket.close(4401));
  assert.equal(f1.active, false);
  assert.equal(f2.active, false);
  assert.deepEqual(fatalSeen, ["f2"]);
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeFatal);

  // Subcase B: reentrant consumer.close() after a throwing disconnected
  const closeSeen = [];
  const closing = connectedConsumer({reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => closing.consumer.close());
  await flush();
  closing.socket.receive({type: "welcome"});
  const c1 = closing.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => { throw new Error("boom"); },
  });
  const c2 = closing.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => closing.consumer.close(),
  });
  const c3 = closing.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => closeSeen.push("c3"),
  });
  closing.socket.receive({type: "subscribed", id: "s1"});
  closing.socket.receive({type: "subscribed", id: "s2"});
  closing.socket.receive({type: "subscribed", id: "s3"});
  const beforeClose = FakeSocket.instances.length;
  assert.doesNotThrow(() => closing.socket.close(3000));
  assert.equal(c1.active, false);
  assert.equal(c2.active, false);
  assert.equal(c3.active, false);
  assert.deepEqual(closeSeen, ["c3"]);
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeClose);

  // Subcase C: reentrant sub.unsubscribe() skips later subscription's disconnected and re-subscribe
  const unsubSeen = [];
  const unsubbing = connectedConsumer({reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => unsubbing.consumer.close());
  await flush();
  unsubbing.socket.receive({type: "welcome"});
  let u2;
  unsubbing.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => {
      unsubSeen.push("u1");
      u2.unsubscribe();
    },
  });
  u2 = unsubbing.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => unsubSeen.push("u2"),
  });
  unsubbing.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => unsubSeen.push("u3"),
  });
  unsubbing.socket.receive({type: "subscribed", id: "s1"});
  unsubbing.socket.receive({type: "subscribed", id: "s2"});
  unsubbing.socket.receive({type: "subscribed", id: "s3"});
  unsubbing.socket.close(3000);
  assert.deepEqual(unsubSeen, ["u1", "u3"]);
  await flush();
  const reconnected = FakeSocket.instances.at(-1);
  reconnected.open();
  await flush();
  reconnected.receive({type: "welcome"});
  assert.deepEqual(reconnected.frames("subscribe").map((frame) => frame.id), ["s1", "s3"]);

  // Subcase D: reentrant consumer.connect() inside disconnected does not schedule a duplicate reconnect
  const reconnecting = connectedConsumer({reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => reconnecting.consumer.close());
  await flush();
  reconnecting.socket.receive({type: "welcome"});
  reconnecting.consumer.subscriptions.create({channel: "chat"}, {
    disconnected: () => reconnecting.consumer.connect(),
  });
  reconnecting.socket.receive({type: "subscribed", id: "s1"});
  const beforeConnect = FakeSocket.instances.length;
  reconnecting.socket.close(3000);
  assert.equal(FakeSocket.instances.length, beforeConnect + 1);
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeConnect + 1);
});

test("resets connecting and recovers when WebSocket constructor throws on direct connect or reconnect", async (t) => {
  t.mock.method(Math, "random", () => 0);
  let failCount = 1;
  class FlakySocket extends FakeSocket {
    constructor(url, protocol) {
      if (failCount > 0) {
        failCount -= 1;
        throw new Error("security error");
      }
      super(url, protocol);
    }
  }

  const {entries, logger} = createLogger();
  const consumer = createConsumer("ws://example.test/sockets", {
    WebSocket: FlakySocket, logger, reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => consumer.close());
  consumer.subscriptions.create({channel: "chat"});

  // Direct connect throws synchronously in WebSocket constructor -> resets connecting, retries cleanly
  const before = FakeSocket.instances.length;
  assert.doesNotThrow(() => consumer.connect());
  assert.equal(FakeSocket.instances.length, before);
  assert.ok(entries.some(([level, msg]) => level === "error" && msg.includes("could not open socket")));

  consumer.connect();
  assert.equal(FakeSocket.instances.length, before + 1);
  const first = FakeSocket.instances.at(-1);
  first.open();
  await flush();
  assert.equal(first.frames("hello").length, 1);
  first.receive({type: "welcome"});
  assert.equal(first.frames("subscribe").length, 1);

  // Constructor throws twice during automatic reconnect timer -> reschedules and recovers on 3rd attempt
  failCount = 2;
  first.close(3000);
  await flush();
  assert.equal(FakeSocket.instances.length, before + 1);
  await flush();
  assert.equal(FakeSocket.instances.length, before + 1);
  await flush();
  assert.equal(FakeSocket.instances.length, before + 2);
  const recovered = FakeSocket.instances.at(-1);
  recovered.open();
  await flush();
  assert.equal(recovered.frames("hello").length, 1);
  recovered.receive({type: "welcome"});
  assert.equal(recovered.frames("subscribe").length, 1);
});

test("ignores frames arriving after consumer.close() and clears state if socket.close() throws", async () => {
  const {entries, logger} = createLogger();
  const {consumer, socket} = connectedConsumer({logger});
  await flush();
  socket.receive({type: "welcome"});

  const seen = [];
  const sub = consumer.subscriptions.create({channel: "chat"}, {
    connected: (data) => seen.push(["connected", data]),
    received: (data) => seen.push(["received", data]),
    rejected: (reason) => seen.push(["rejected", reason]),
    disconnected: () => seen.push(["disconnected"]),
  });
  socket.receive({type: "subscribed", id: "s1", data: {room: 1}});
  socket.receive({type: "message", id: "s1", stream_id: "chat:1", data: {body: "before"}});
  consumer.close();

  const seenCount = seen.length;
  const sentCount = socket.sent.length;
  const logCount = entries.length;

  socket.receive({type: "message", id: "s1", stream_id: "chat:2", data: {body: "after"}});
  socket.receive({type: "subscribed", id: "s1", data: {room: 2}});
  socket.receive({type: "rejected", id: "s1", reason: "late"});
  socket.receive({type: "welcome"});
  socket.receive({type: "ping"});
  socket.onmessage({data: "{invalid json"});

  assert.equal(seen.length, seenCount);
  assert.equal(sub.lastStreamId, "chat:1");
  assert.equal(sub.active, false);
  assert.equal(socket.sent.length, sentCount);
  assert.equal(entries.length, logCount);
  await assert.rejects(sub.perform("speak", {}), /not connected/);

  // socket.close() throwing synchronously inside consumer.close() still clears state cleanly
  class ThrowingCloseSocket extends FakeSocket {
    close() {
      throw new Error("close failed");
    }
  }
  const {entries: closeEntries, logger: closeLogger} = createLogger();
  const failing = connectedConsumer({WebSocket: ThrowingCloseSocket, logger: closeLogger});
  await flush();
  failing.socket.receive({type: "welcome"});
  const failingSub = failing.consumer.subscriptions.create({channel: "chat"});
  failing.socket.receive({type: "subscribed", id: "s1"});
  const inFlight = failingSub.perform("speak", {body: "hi"});
  assert.doesNotThrow(() => failing.consumer.close());
  await assert.rejects(inFlight, /closed/);
  assert.equal(failingSub.active, false);
  assert.ok(closeEntries.some(([level, msg]) => level === "warn" && msg.includes("socket close failed")));
  await assert.rejects(failingSub.perform("speak", {}), /not connected/);
});

test("ignores all events arriving on a superseded socket after reconnect", async (t) => {
  t.mock.method(Math, "random", () => 0);
  let tokenCalls = 0;
  const {entries, logger} = createLogger();
  const {consumer, socket: socket1} = connectedConsumer({
    token: () => `t${++tokenCalls}`,
    logger,
    reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => consumer.close());
  await flush();
  socket1.receive({type: "welcome"});

  const seen = [];
  const sub = consumer.subscriptions.create({channel: "chat"}, {
    connected: () => seen.push("connected"),
    received: (data) => seen.push(["received", data]),
    rejected: (reason) => seen.push(["rejected", reason]),
    disconnected: () => seen.push("disconnected"),
  });
  socket1.receive({type: "subscribed", id: "s1"});

  socket1.close(3000);
  await flush();
  const socket2 = FakeSocket.instances.at(-1);
  socket2.open();
  await flush();
  socket2.receive({type: "welcome"});
  socket2.receive({type: "subscribed", id: "s1"});

  const pendingPerform = sub.perform("speak", {body: "live"});

  const tokenCallsBefore = tokenCalls;
  const seenCount = seen.length;
  const socket2Sent = socket2.sent.length;
  const logCount = entries.length;
  const instancesBefore = FakeSocket.instances.length;

  socket1.receive({type: "message", id: "s1", stream_id: "stale:1", data: {body: "stale"}});
  socket1.receive({type: "rejected", id: "s1", reason: "stale"});
  socket1.receive({type: "error", ref: "r1", reason: "stale error"});
  socket1.receive({type: "ack", ref: "r1", data: "stale ack"});
  socket1.receive({type: "ping"});
  socket1.onerror();
  socket1.onopen();
  socket1.close(3000);
  await flush();

  assert.equal(tokenCalls, tokenCallsBefore);
  assert.equal(seen.length, seenCount);
  assert.equal(sub.lastStreamId, null);
  assert.equal(sub.active, true);
  assert.equal(socket2.sent.length, socket2Sent);
  assert.equal(entries.length, logCount);
  assert.equal(FakeSocket.instances.length, instancesBefore);

  socket2.receive({type: "ack", ref: "r1", data: {ok: true}});
  assert.deepEqual(await pendingPerform, {ok: true});
});

test("rejects perform after unsubscribe or rejection, settles own pending performs, and deduplicates unsubscribe", async (t) => {
  const {consumer, socket} = connectedConsumer();
  t.after(() => consumer.close());
  await flush();
  socket.receive({type: "welcome"});

  const unsub = consumer.subscriptions.create({channel: "chat"});
  const rejectedSub = consumer.subscriptions.create({channel: "chat"});
  const activeSub = consumer.subscriptions.create({channel: "chat"});
  socket.receive({type: "subscribed", id: "s1"});
  socket.receive({type: "subscribed", id: "s3"});

  const unsubPending = unsub.perform("speak", {body: "in-flight-1"});
  const rejectedPending = rejectedSub.perform("speak", {body: "in-flight-2"});
  const activePending = activeSub.perform("speak", {body: "in-flight-3"});

  unsub.unsubscribe();
  unsub.unsubscribe();
  assert.deepEqual(socket.frames("unsubscribe"), [{type: "unsubscribe", id: "s1"}]);
  await assert.rejects(unsubPending, /not subscribed/);

  socket.receive({type: "rejected", id: "s2", reason: "denied"});
  await assert.rejects(rejectedPending, /denied/);

  const actionsBefore = socket.frames("action").length;
  await assert.rejects(unsub.perform("speak", {body: "nope"}), /not subscribed/);
  await assert.rejects(rejectedSub.perform("speak", {body: "nope"}), /not subscribed/);
  assert.equal(socket.frames("action").length, actionsBefore);

  // Sibling subscription's in-flight perform still resolves cleanly
  socket.receive({type: "ack", ref: "r3", data: {ok: true}});
  assert.deepEqual(await activePending, {ok: true});

  // unsubscribe() when socket.send throws still removes subscription locally without throwing
  const {entries: unsubEntries, logger: unsubLogger} = createLogger();
  class ThrowOnUnsubSocket extends FakeSocket {
    send(data) {
      if (JSON.parse(data).type === "unsubscribe") throw new Error("unsub send failed");
      super.send(data);
    }
  }
  const throwUnsub = connectedConsumer({WebSocket: ThrowOnUnsubSocket, logger: unsubLogger});
  t.after(() => throwUnsub.consumer.close());
  await flush();
  throwUnsub.socket.receive({type: "welcome"});
  const localSub = throwUnsub.consumer.subscriptions.create({channel: "chat"});
  assert.doesNotThrow(() => localSub.unsubscribe());
  await assert.rejects(localSub.perform("speak", {}), /not subscribed/);
  assert.ok(unsubEntries.some(([level, msg]) => level === "warn" && msg.includes("could not send unsubscribe")));
});

test("cleans up pending entry when perform JSON.stringify or socket.send throws", async (t) => {
  class ThrowingSendSocket extends FakeSocket {
    constructor(url, protocol) {
      super(url, protocol);
      this.failSend = false;
    }

    send(data) {
      if (this.failSend) throw new Error("send failed");
      super.send(data);
    }
  }

  const {consumer, socket} = connectedConsumer({WebSocket: ThrowingSendSocket});
  t.after(() => consumer.close());
  await flush();
  socket.receive({type: "welcome"});
  const sub = consumer.subscriptions.create({channel: "chat"});

  const circular = {};
  circular.self = circular;
  const circularRefs = await trackPendingRefs(async () => {
    await assert.rejects(sub.perform("speak", circular), TypeError);
  });
  assert.deepEqual(circularRefs, []);

  const bigintRefs = await trackPendingRefs(async () => {
    await assert.rejects(sub.perform("speak", {n: 1n}), TypeError);
  });
  assert.deepEqual(bigintRefs, []);

  socket.failSend = true;
  const sendRefs = await trackPendingRefs(async () => {
    await assert.rejects(sub.perform("speak", {body: "hi"}), /send failed/);
  });
  assert.deepEqual(sendRefs, []);

  socket.failSend = false;
  const recovered = sub.perform("speak", {body: "ok"});
  const lastAction = socket.frames("action").at(-1);
  socket.receive({type: "ack", ref: lastAction.ref, data: {sent: true}});
  assert.deepEqual(await recovered, {sent: true});
});

test("isolates subscribe send errors during welcome on initial connect and reconnect", async (t) => {
  t.mock.method(Math, "random", () => 0);
  const {entries, logger} = createLogger();
  const {consumer, socket} = connectedConsumer({logger, reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => consumer.close());
  await flush();

  const circular = {};
  circular.self = circular;
  const seen = [];
  consumer.subscriptions.create({channel: "first", params: {room: 1}});
  consumer.subscriptions.create({channel: "bad_cycle", params: circular});
  consumer.subscriptions.create({channel: "bad_bigint", params: {n: 1n}});
  consumer.subscriptions.create({channel: "last", params: {room: 2}}, {
    connected: (data) => seen.push(["connected", data]),
    received: (data) => seen.push(["received", data]),
  });

  socket.receive({type: "welcome"});
  assert.deepEqual(socket.frames("subscribe"), [
    {type: "subscribe", id: "s1", channel: "first", params: {room: 1}},
    {type: "subscribe", id: "s4", channel: "last", params: {room: 2}},
  ]);
  assert.equal(entries.filter(([level, msg]) => level === "warn" && msg.includes("could not send subscribe")).length, 2);

  socket.receive({type: "subscribed", id: "s4", data: {room: 2}});
  socket.receive({type: "message", id: "s4", stream_id: "last:1", data: {body: "ok"}});
  assert.deepEqual(seen, [["connected", {room: 2}], ["received", {body: "ok"}]]);

  // Reconnect with one subscription mutated to be unserializable
  const reconn = connectedConsumer({reconnect: {minDelay: 0, maxDelay: 0}});
  t.after(() => reconn.consumer.close());
  await flush();
  const mutable = {room: 2};
  reconn.consumer.subscriptions.create({channel: "a", params: {room: 1}});
  reconn.consumer.subscriptions.create({channel: "b", params: mutable});
  reconn.consumer.subscriptions.create({channel: "c", params: {room: 3}});
  reconn.socket.receive({type: "welcome"});
  assert.deepEqual(reconn.socket.frames("subscribe").map((frame) => frame.id), ["s1", "s2", "s3"]);

  mutable.self = mutable;
  reconn.socket.close(3000);
  await flush();
  const next = FakeSocket.instances.at(-1);
  next.open();
  await flush();
  next.receive({type: "welcome"});
  assert.deepEqual(next.frames("subscribe").map((frame) => frame.id), ["s1", "s3"]);

  // Throwing socket.send on one subscribe frame during welcome still subscribes remaining subscriptions
  class FailOnceSendSocket extends FakeSocket {
    constructor(url, protocol) {
      super(url, protocol);
      this.failChannel = "fail_me";
    }

    send(data) {
      const parsed = JSON.parse(data);
      if (parsed.type === "subscribe" && parsed.channel === this.failChannel) {
        throw new Error("transient send failure");
      }
      super.send(data);
    }
  }
  const sendFail = connectedConsumer({WebSocket: FailOnceSendSocket});
  t.after(() => sendFail.consumer.close());
  await flush();
  sendFail.consumer.subscriptions.create({channel: "fail_me"});
  sendFail.consumer.subscriptions.create({channel: "still_sent"});
  sendFail.socket.receive({type: "welcome"});
  assert.deepEqual(sendFail.socket.frames("subscribe").map((frame) => frame.channel), ["still_sent"]);
});

test("rejects non-object JSON frames, isolates callbacks, and recovers from token + socket.close errors in onOpen", async (t) => {
  t.mock.method(Math, "random", () => 0);
  const {entries, logger} = createLogger();
  const {consumer, socket} = connectedConsumer({logger});
  t.after(() => consumer.close());
  await flush();
  socket.receive({type: "welcome"});

  // Non-object JSON frames and non-string data are rejected as invalid frames
  socket.onmessage({data: "null"});
  socket.onmessage({data: "[1]"});
  socket.onmessage({data: "123"});
  socket.onmessage({data: 42});
  assert.equal(entries.filter(([level, msg]) => level === "warn" && msg.includes("invalid frame received")).length, 4);

  // Throwing connected, received, and rejected callbacks are isolated without logging invalid frame
  const okSeen = [];
  consumer.subscriptions.create({channel: "chat"}, {
    connected: () => { throw new Error("secret-connected-err"); },
    received: () => { throw new Error("secret-received-err"); },
    rejected: () => { throw new Error("secret-rejected-err"); },
  });
  consumer.subscriptions.create({channel: "chat"}, {
    received: (data) => okSeen.push(data),
  });
  const invalidBefore = entries.filter(([, msg]) => msg.includes("invalid frame received")).length;
  assert.doesNotThrow(() => socket.receive({type: "subscribed", id: "s1"}));
  assert.doesNotThrow(() => socket.receive({type: "message", id: "s1", stream_id: "c:1", data: {x: 1}}));
  assert.doesNotThrow(() => socket.receive({type: "rejected", id: "s1", reason: "nope"}));
  assert.doesNotThrow(() => socket.receive({type: "message", id: "s2", stream_id: "c:2", data: {x: 2}}));
  assert.deepEqual(okSeen, [{x: 2}]);
  assert.equal(entries.filter(([, msg]) => msg.includes("invalid frame received")).length, invalidBefore);
  assert.ok(entries.some(([level, msg]) => level === "warn" && msg.includes("connected callback failed")));
  assert.ok(entries.some(([level, msg]) => level === "warn" && msg.includes("received callback failed")));
  assert.ok(entries.some(([level, msg]) => level === "warn" && msg.includes("rejected callback failed")));
  assert.ok(entries.every(([, msg]) => !msg.includes("secret-")));

  // token() rejection + throwing socket.close() inside onOpen does not wedge consumer or cause unhandledRejection
  let failToken = true;
  class ThrowOnCloseOnceSocket extends FakeSocket {
    close(code, reason) {
      if (failToken) throw new Error("cannot close");
      super.close(code, reason);
    }
  }
  const unhandled = [];
  const onUnhandled = (reason) => unhandled.push(reason);
  process.on("unhandledRejection", onUnhandled);
  t.after(() => process.off("unhandledRejection", onUnhandled));

  const {entries: openEntries, logger: openLogger} = createLogger();
  const tokenConsumer = createConsumer("ws://example.test/sockets", {
    WebSocket: ThrowOnCloseOnceSocket,
    logger: openLogger,
    reconnect: {minDelay: 0, maxDelay: 0},
    token: async () => {
      if (failToken) throw new Error("token endpoint down");
      return "fresh-token";
    },
  });
  t.after(() => tokenConsumer.close());

  const before = FakeSocket.instances.length;
  tokenConsumer.connect();
  FakeSocket.instances.at(-1).open();
  await flush();
  assert.ok(openEntries.some(([level, msg]) => level === "warn" && msg.includes("could not get a token")));
  assert.ok(openEntries.some(([level, msg]) => level === "warn" && msg.includes("socket close failed")));
  assert.ok(openEntries.every(([, msg]) => !msg.includes("NaNms")));

  // Automatic reconnect fires and succeeds once token() recovers
  failToken = false;
  await flush();
  assert.equal(FakeSocket.instances.length, before + 2);
  const nextSocket = FakeSocket.instances.at(-1);
  nextSocket.open();
  await flush();
  assert.deepEqual(nextSocket.frames("hello"), [{type: "hello", token: "fresh-token"}]);
  assert.deepEqual(unhandled, []);

  // Defensive null options and null callbacks do not throw
  const nullOptsConsumer = createConsumer("ws://example.test/sockets", null);
  assert.doesNotThrow(() => nullOptsConsumer.close());
  const nullCbSub = consumer.subscriptions.create({channel: "chat"}, null);
  assert.doesNotThrow(() => socket.receive({type: "subscribed", id: nullCbSub.id}));
  assert.doesNotThrow(() => socket.receive({type: "message", id: nullCbSub.id, stream_id: "c:3", data: {}}));
  assert.doesNotThrow(() => socket.receive({type: "rejected", id: nullCbSub.id, reason: "no"}));
});

test("detaches and reconnects from onOpen failures even when socket.close() never fires onclose", async (t) => {
  t.mock.method(Math, "random", () => 0);

  class SilentCloseSocket extends FakeSocket {
    close() {
      this.readyState = 2;
    }
  }

  // Subcase A: async token() rejection + silent close()
  let asyncTokenAttempt = 0;
  const asyncTokenConsumer = createConsumer("ws://example.test/sockets", {
    WebSocket: SilentCloseSocket,
    reconnect: {minDelay: 0, maxDelay: 0},
    token: async () => {
      asyncTokenAttempt += 1;
      if (asyncTokenAttempt === 1) throw new Error("token down");
      return "recovered-token";
    },
  });
  t.after(() => asyncTokenConsumer.close());

  const beforeAsync = FakeSocket.instances.length;
  asyncTokenConsumer.connect();
  const s1 = FakeSocket.instances.at(-1);
  s1.open();
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeAsync + 2);
  const s2 = FakeSocket.instances.at(-1);
  s2.open();
  await flush();
  assert.deepEqual(s2.frames("hello"), [{type: "hello", token: "recovered-token"}]);

  // Late async onclose from detached s1 must be ignored without disrupting s2
  s1.onclose({code: 1006});
  await flush();
  assert.equal(FakeSocket.instances.length, beforeAsync + 2);

  // Subcase B: synchronous token() throw + silent close()
  let syncTokenAttempt = 0;
  const syncTokenConsumer = createConsumer("ws://example.test/sockets", {
    WebSocket: SilentCloseSocket,
    reconnect: {minDelay: 0, maxDelay: 0},
    token: () => {
      syncTokenAttempt += 1;
      if (syncTokenAttempt === 1) throw "non-error-throw";
      return "sync-recovered";
    },
  });
  t.after(() => syncTokenConsumer.close());

  const beforeSync = FakeSocket.instances.length;
  syncTokenConsumer.connect();
  FakeSocket.instances.at(-1).open();
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeSync + 2);
  const syncNext = FakeSocket.instances.at(-1);
  syncNext.open();
  await flush();
  assert.deepEqual(syncNext.frames("hello"), [{type: "hello", token: "sync-recovered"}]);

  // Subcase C: send(hello) throws synchronously + silent close()
  let failHelloSend = true;
  class FailHelloSilentCloseSocket extends SilentCloseSocket {
    send(data) {
      if (failHelloSend && JSON.parse(data).type === "hello") {
        failHelloSend = false;
        throw new Error("hello send boom");
      }
      super.send(data);
    }
  }
  const sendThrowConsumer = createConsumer("ws://example.test/sockets", {
    WebSocket: FailHelloSilentCloseSocket,
    reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => sendThrowConsumer.close());

  const beforeSendThrow = FakeSocket.instances.length;
  sendThrowConsumer.connect();
  FakeSocket.instances.at(-1).open();
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeSendThrow + 2);
  const sendNext = FakeSocket.instances.at(-1);
  sendNext.open();
  await flush();
  assert.deepEqual(sendNext.frames("hello"), [{type: "hello"}]);

  // Subcase D: send(hello) returns false (socket closed during async token) + silent close()
  let firstOpen = true;
  let resolveToken;
  const unsentHelloConsumer = createConsumer("ws://example.test/sockets", {
    WebSocket: SilentCloseSocket,
    reconnect: {minDelay: 0, maxDelay: 0},
    token: () => {
      if (firstOpen) {
        firstOpen = false;
        return new Promise((resolve) => {
          resolveToken = resolve;
        });
      }
      return "after-closing";
    },
  });
  t.after(() => unsentHelloConsumer.close());

  const beforeUnsent = FakeSocket.instances.length;
  unsentHelloConsumer.connect();
  const closingSocket = FakeSocket.instances.at(-1);
  closingSocket.open();
  closingSocket.readyState = 2;
  resolveToken("stale-token");
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeUnsent + 2);
  const unsentNext = FakeSocket.instances.at(-1);
  unsentNext.open();
  await flush();
  assert.deepEqual(unsentNext.frames("hello"), [{type: "hello", token: "after-closing"}]);

  // Subcase E: manual connect() is not wedged after silent-close onOpen failure even with long backoff
  let manualAttempt = 0;
  const manualConsumer = createConsumer("ws://example.test/sockets", {
    WebSocket: SilentCloseSocket,
    reconnect: {minDelay: 60_000, maxDelay: 60_000},
    token: async () => {
      manualAttempt += 1;
      if (manualAttempt === 1) throw new Error("token down");
      return "manual-token";
    },
  });
  t.after(() => manualConsumer.close());

  const beforeManual = FakeSocket.instances.length;
  manualConsumer.connect();
  FakeSocket.instances.at(-1).open();
  await flush();
  manualConsumer.connect();
  assert.equal(FakeSocket.instances.length, beforeManual + 2);
  const manualNext = FakeSocket.instances.at(-1);
  manualNext.open();
  await flush();
  assert.deepEqual(manualNext.frames("hello"), [{type: "hello", token: "manual-token"}]);
});

test("survives dynamic url() throwing non-object values during connect and reconnect", async (t) => {
  t.mock.method(Math, "random", () => 0);

  // Subcase A: initial connect() with url() throwing null logs fallback and leaks no timer
  const {entries: initEntries, logger: initLogger} = createLogger();
  const beforeInit = FakeSocket.instances.length;
  const initConsumer = createConsumer(() => { throw null; }, {
    WebSocket: FakeSocket,
    logger: initLogger,
    reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => initConsumer.close());

  assert.doesNotThrow(() => initConsumer.connect());
  assert.ok(initEntries.some(([level, msg]) => level === "error" && msg.includes("invalid socket url")));
  await flush();
  await flush();
  assert.equal(FakeSocket.instances.length, beforeInit);

  // Subcase B: url() throwing null inside automatic reconnect timer recovers on next retry
  let urlCalls = 0;
  const {entries, logger} = createLogger();
  const consumer = createConsumer(() => {
    urlCalls += 1;
    if (urlCalls === 2) throw null;
    return "ws://example.test/sockets";
  }, {
    WebSocket: FakeSocket,
    logger,
    reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => consumer.close());

  const before = FakeSocket.instances.length;
  consumer.connect();
  assert.equal(FakeSocket.instances.length, before + 1);
  const first = FakeSocket.instances.at(-1);
  first.open();
  await flush();
  first.close(3000);

  // First reconnect attempt throws null inside url(), logs fallback, and reschedules
  await flush();
  assert.equal(urlCalls, 2);
  assert.equal(FakeSocket.instances.length, before + 1);
  assert.ok(entries.some(([level, msg]) => level === "error" && msg.includes("invalid socket url")));

  // Second reconnect attempt succeeds cleanly
  await flush();
  assert.equal(urlCalls, 3);
  assert.equal(FakeSocket.instances.length, before + 2);
});

test("preserves automatic reconnection when manual connect() fails during a pending reconnect timer", async (t) => {
  t.mock.method(Math, "random", () => 0);

  // Subcase A: new SocketImpl throws during manual connect() while reconnectTimer is pending
  let ctorCalls = 0;
  class FailSecondCtorSocket extends FakeSocket {
    constructor(url, protocol) {
      ctorCalls += 1;
      if (ctorCalls === 2) throw new Error("manual connect fail");
      super(url, protocol);
    }
  }

  const beforeCtor = FakeSocket.instances.length;
  const consumer = createConsumer("ws://example.test/sockets", {
    WebSocket: FailSecondCtorSocket,
    reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => consumer.close());

  consumer.connect();
  assert.equal(FakeSocket.instances.length, beforeCtor + 1);
  const first = FakeSocket.instances.at(-1);
  first.open();
  await flush();
  first.close(1006); // schedules pending reconnectTimer

  // Manual connect() cancels pending timer, throws synchronously, and restores reconnect loop
  assert.doesNotThrow(() => consumer.connect());
  assert.equal(ctorCalls, 2);
  assert.equal(FakeSocket.instances.length, beforeCtor + 1);

  await flush();
  assert.equal(ctorCalls, 3);
  assert.equal(FakeSocket.instances.length, beforeCtor + 2);

  // Subcase B: url() throws during manual connect() while reconnectTimer is pending
  let urlCalls = 0;
  const beforeUrl = FakeSocket.instances.length;
  const urlConsumer = createConsumer(() => {
    urlCalls += 1;
    if (urlCalls === 2) throw new Error("temporary url error");
    return "ws://example.test/sockets";
  }, {
    WebSocket: FakeSocket,
    reconnect: {minDelay: 0, maxDelay: 0},
  });
  t.after(() => urlConsumer.close());

  urlConsumer.connect();
  const urlFirst = FakeSocket.instances.at(-1);
  urlFirst.open();
  await flush();
  urlFirst.close(1006);

  assert.doesNotThrow(() => urlConsumer.connect());
  assert.equal(urlCalls, 2);
  assert.equal(FakeSocket.instances.length, beforeUrl + 1);

  await flush();
  assert.equal(urlCalls, 3);
  assert.equal(FakeSocket.instances.length, beforeUrl + 2);
});

test("handles non-string poison objects in error, rejected, and unknown frame types without throwing or stranding promises", async (t) => {
  const {entries, logger} = createLogger();
  const {consumer, socket} = connectedConsumer({logger});
  t.after(() => consumer.close());
  await flush();
  socket.receive({type: "welcome"});

  const poison = {toString: null, valueOf: null};

  // Error frame with non-string poison reason rejects perform() cleanly without stranding pending
  const sub1 = consumer.subscriptions.create({channel: "chat"});
  const errorRefs = await trackPendingRefs(async () => {
    const promise = sub1.perform("speak", {body: "hi"});
    const {ref} = socket.frames("action").at(-1);
    assert.doesNotThrow(() => socket.receive({type: "error", ref, reason: poison}));
    await assert.rejects(promise, /^Error: error$/);
  });
  assert.deepEqual(errorRefs, []);

  // Rejected frame with non-string poison reason rejects perform(), clears pending, and invokes rejected callback
  const rejectedReasons = [];
  const sub2 = consumer.subscriptions.create({channel: "chat"}, {
    rejected: (reason) => rejectedReasons.push(reason),
  });
  const rejectedRefs = await trackPendingRefs(async () => {
    const promise = sub2.perform("speak", {body: "hi"});
    assert.doesNotThrow(() => socket.receive({type: "rejected", id: sub2.id, reason: poison}));
    await assert.rejects(promise, /^Error: rejected$/);
  });
  assert.deepEqual(rejectedRefs, []);
  assert.deepEqual(rejectedReasons, [poison]);

  // Unknown frame with non-string poison type logs safely without throwing
  assert.doesNotThrow(() => socket.receive({type: poison}));
  assert.ok(entries.some(([level, msg]) => level === "warn" && msg.includes("unknown frame type object")));
});

test("halts stale welcome subscribe loop when send triggers reentrant close, reconnect, and welcome", async (t) => {
  const sockets = [];
  let consumer;
  class ReentrantWelcomeSocket extends FakeSocket {
    constructor(url, protocol) {
      super(url, protocol);
      sockets.push(this);
    }

    send(data) {
      super.send(data);
      const parsed = JSON.parse(data);
      if (this === sockets[0] && parsed.type === "subscribe" && parsed.channel === "c1") {
        this.onclose({code: 1006});
        consumer.connect();
        sockets[1].readyState = 1;
        sockets[1].receive({type: "welcome"});
      }
    }
  }

  consumer = createConsumer("ws://example.test/sockets", {
    WebSocket: ReentrantWelcomeSocket,
    reconnect: {minDelay: 50, maxDelay: 50},
  });
  t.after(() => consumer.close());

  consumer.subscriptions.create({channel: "c1"});
  consumer.subscriptions.create({channel: "c2"});
  consumer.subscriptions.create({channel: "c3"});

  consumer.connect();
  sockets[0].readyState = 1;
  sockets[0].receive({type: "welcome"});

  assert.equal(sockets.length, 2);
  assert.deepEqual(
    sockets[1].frames("subscribe").map((frame) => frame.channel),
    ["c1", "c2", "c3"],
  );
});
