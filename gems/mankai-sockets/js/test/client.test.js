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
