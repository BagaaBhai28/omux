import { deepStrictEqual, strictEqual } from "node:assert/strict";
import {
  handlePush,
  type PushDependencies,
  type PushMessage,
} from "./handler.ts";

const owner = "00000000-0000-4000-8000-000000000001";
const device = "00000000-0000-4000-8000-000000000002";
const terminal = "00000000-0000-4000-8000-000000000003";
const event = "00000000-0000-4000-8000-000000000004";
const token = "synthetic-registration-token";
const send = { action: "send", device, terminal, event, status: "blocked" };

function fixture({
  signedIn = true,
  registerResult = true,
  registrations = [] as string[],
  provider = () => new Response(null, { status: 200 }),
} = {}) {
  const calls = {
    auth: [] as string[],
    register: [] as [string, string][],
    remove: [] as [string, string][],
    claim: [] as [string, string, string][],
    accessTokens: 0,
    messages: [] as PushMessage[],
  };
  const dependencies: PushDependencies = {
    authenticate(bearer) {
      calls.auth.push(bearer);
      return Promise.resolve(signedIn ? owner : null);
    },
    register(account, registration) {
      calls.register.push([account, registration]);
      return Promise.resolve(registerResult);
    },
    remove(account, registration) {
      calls.remove.push([account, registration]);
      return Promise.resolve(true);
    },
    claim(account, host, notification) {
      calls.claim.push([account, host, notification]);
      return Promise.resolve(registrations.map((token) => ({ token })));
    },
    delivery: {
      getAccessToken() {
        calls.accessTokens++;
        return Promise.resolve("synthetic-fcm-access-token");
      },
      send(accessToken, message) {
        strictEqual(accessToken, "synthetic-fcm-access-token");
        calls.messages.push(message);
        return Promise.resolve(provider());
      },
    },
  };
  const request = (body: Record<string, unknown>) =>
    handlePush(
      new Request("https://omux.example.invalid/omux-push", {
        method: "POST",
        headers: { Authorization: "Bearer synthetic-account-token" },
        body: JSON.stringify(body),
      }),
      dependencies,
    );
  return { calls, request };
}

Deno.test("an unauthenticated request cannot register or claim a notification", async () => {
  const { calls, request } = fixture({ signedIn: false });
  strictEqual((await request({ action: "register", token })).status, 401);
  strictEqual((await request(send)).status, 401);
  deepStrictEqual(calls.register, []);
  deepStrictEqual(calls.claim, []);
  deepStrictEqual(calls.messages, []);
});

Deno.test("registration and unregistration are scoped to the authenticated owner", async () => {
  const { calls, request } = fixture();
  strictEqual(
    (await request({ action: "register", token, owner: device })).status,
    204,
  );
  strictEqual(
    (await request({ action: "unregister", token, owner: device })).status,
    204,
  );
  deepStrictEqual(calls.auth, [
    "synthetic-account-token",
    "synthetic-account-token",
  ]);
  deepStrictEqual(calls.register, [[owner, token]]);
  deepStrictEqual(calls.remove, [[owner, token]]);
  strictEqual(calls.accessTokens, 0);
});

Deno.test("a registration conflict returns 409", async () => {
  const { calls, request } = fixture({ registerResult: false });
  strictEqual((await request({ action: "register", token })).status, 409);
  deepStrictEqual(calls.register, [[owner, token]]);
  deepStrictEqual(calls.messages, []);
});

Deno.test("an empty registration list returns 204 without contacting the provider", async () => {
  const { calls, request } = fixture();
  strictEqual((await request(send)).status, 204);
  deepStrictEqual(calls.claim, [[owner, device, event]]);
  strictEqual(calls.accessTokens, 0);
  deepStrictEqual(calls.messages, []);
});

Deno.test("successful delivery sends only client routing fields and an applicable action", async () => {
  const { calls, request } = fixture({ registrations: [token] });
  const body = {
    ...send,
    owner: device,
    codexAction: "permission",
    terminalText: "synthetic terminal contents",
    output: "synthetic terminal output",
  };
  strictEqual((await request(body)).status, 204);
  strictEqual((await request({ ...body, status: "done" })).status, 204);
  const data = { owner, device, terminal, event };
  const android = { priority: "high", ttl: "300s" };
  deepStrictEqual(calls.messages, [
    {
      token,
      data: { ...data, status: "blocked", codexAction: "permission" },
      android,
    },
    { token, data: { ...data, status: "done" }, android },
  ]);
  deepStrictEqual(calls.remove, []);
});

Deno.test("an expired provider registration is removed for this account and returns 204", async () => {
  const { calls, request } = fixture({
    registrations: [token],
    provider: () =>
      Response.json(
        { error: { details: [{ errorCode: "UNREGISTERED" }] } },
        { status: 404 },
      ),
  });
  strictEqual((await request(send)).status, 204);
  deepStrictEqual(calls.remove, [[owner, token]]);
});

Deno.test("a transient provider failure returns 502 without removing the registration", async () => {
  const { calls, request } = fixture({
    registrations: [token],
    provider: () =>
      Response.json(
        { error: { details: [{ errorCode: "UNAVAILABLE" }] } },
        { status: 503 },
      ),
  });
  strictEqual((await request(send)).status, 502);
  strictEqual(calls.messages.length, 1);
  deepStrictEqual(calls.remove, []);
});
