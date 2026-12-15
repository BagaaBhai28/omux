const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const statuses = new Set(["blocked", "done", "error"]);
const codexActions = new Set(["question", "permission", "auth"]);
const isUUID = (value: unknown): value is string =>
  typeof value === "string" && uuid.test(value);

export type PushMessage = {
  token: string;
  data: {
    owner: string;
    device: string;
    terminal: string;
    event: string;
    status: string;
    codexAction?: string;
  };
  android: { priority: "high"; ttl: "300s" };
};

export type PushDependencies = {
  authenticate(token: string): Promise<string | null>;
  register(owner: string, token: string): Promise<boolean>;
  remove(owner: string, token: string): Promise<boolean>;
  claim(
    owner: string,
    device: string,
    event: string,
  ): Promise<{ token: string }[] | null>;
  delivery: {
    getAccessToken(): Promise<string | null | undefined>;
    send(accessToken: string, message: PushMessage): Promise<Response>;
  } | null;
};

const reply = (status: number) => new Response(null, { status });

const MAX_REQUEST_BYTES = 8 * 1024;

async function boundedJSON(request: Request): Promise<unknown> {
  const reader = request.body?.getReader();
  if (!reader) return null;
  const buffer = new Uint8Array(MAX_REQUEST_BYTES);
  let length = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value.byteLength > buffer.length - length) {
        await reader.cancel();
        return null;
      }
      buffer.set(value, length);
      length += value.byteLength;
    }
    return JSON.parse(
      new TextDecoder("utf-8", { fatal: true }).decode(
        buffer.subarray(0, length),
      ),
    );
  } catch {
    return null;
  } finally {
    reader.releaseLock();
  }
}

export async function handlePush(
  request: Request,
  deps: PushDependencies,
): Promise<Response> {
  if (request.method !== "POST") return reply(405);
  const match = /^Bearer ([^\s]+)$/.exec(
    request.headers.get("Authorization") ?? "",
  );
  if (!match) return reply(401);
  const owner = await deps.authenticate(match[1]);
  if (!owner) return reply(401);

  const payload = await boundedJSON(request);
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    return reply(400);
  }
  const { action, token, device, terminal, event, status, codexAction } =
    payload as Record<string, unknown>;
  const { delivery } = deps;
  try {
    if (action === "register" || action === "unregister") {
      if (typeof token !== "string" || !/^[!-~]{20,4096}$/.test(token)) {
        return reply(400);
      }
      if (action === "unregister") {
        return reply(await deps.remove(owner, token) ? 204 : 503);
      }
      if (!delivery) return reply(503);
      return reply(await deps.register(owner, token) ? 204 : 409);
    }
    if (
      action !== "send" || !isUUID(device) || !isUUID(terminal) ||
      !isUUID(event) ||
      typeof status !== "string" || !statuses.has(status)
    ) {
      return reply(400);
    }
    if (!delivery) return reply(503);

    const registrations = await deps.claim(owner, device, event);
    if (registrations?.length === 0) return reply(204);
    const accessToken = await delivery.getAccessToken();
    if (!accessToken) return reply(503);
    const results = await Promise.allSettled(
      (registrations ?? []).map(async ({ token }) => {
        const response = await delivery.send(accessToken, {
          token,
          data: {
            owner,
            device,
            terminal,
            event,
            status,
            ...(status === "blocked" && typeof codexAction === "string" &&
                codexActions.has(codexAction)
              ? { codexAction }
              : {}),
          },
          android: { priority: "high", ttl: "300s" },
        });
        if (response.ok) return;
        const error = await response.json().catch(() => null);
        if (
          error?.error?.details?.some((item: { errorCode?: string }) =>
            item.errorCode === "UNREGISTERED"
          )
        ) {
          await deps.remove(owner, token);
          return;
        }
        throw new Error("FCM delivery failed");
      }),
    );
    return reply(
      results.some((item) => item.status === "rejected") ? 502 : 204,
    );
  } catch {
    // Neither notification tokens nor credentials belong in the function logs.
    return reply(503);
  }
}
