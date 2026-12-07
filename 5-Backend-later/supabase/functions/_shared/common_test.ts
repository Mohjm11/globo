import { isUUID, json, serveJSON } from "./common.ts";

const url = "https://example.test/functions/v1/test";
const handler = serveJSON(16, (_req, body) => Promise.resolve(json(body)));
const request = (body: BodyInit, headers: Record<string, string> = {}) =>
  new Request(url, { method: "POST", body, headers: { "Content-Type": "application/json", ...headers } });

function equal<T>(actual: T, expected: T) {
  if (actual !== expected) throw new Error(`Expected ${expected}, received ${actual}`);
}

Deno.test("native endpoints reject browser origins and other methods", async () => {
  const browser = await handler(request("{}", { Origin: "https://example.test" }));
  equal(browser.status, 403);
  equal(browser.headers.has("Access-Control-Allow-Origin"), false);

  const unsupported = await handler(new Request(url, { method: "OPTIONS" }));
  equal(unsupported.status, 405);
  equal(unsupported.headers.get("Allow"), "POST");
});

Deno.test("JSON requests require valid object syntax and content type", async () => {
  equal((await handler(request("{}", { "Content-Type": "text/plain" }))).status, 415);
  for (const body of ["", "{", "[]", "null", "42"]) equal((await handler(request(body))).status, 400);
  equal((await handler(request(new Uint8Array([255])))).status, 400);
  const response = await handler(request('{"a":1}', { "Content-Type": "application/json; charset=utf-8" }));
  equal(response.status, 200);
  equal(await response.text(), '{"a":1}');
  equal(response.headers.get("Cache-Control"), "no-store");
});

Deno.test("body caps cover streaming requests and dishonest lengths", async () => {
  equal((await handler(request("{}", { "Content-Length": "17" }))).status, 413);
  equal((await handler(request('{"a":"0123456789"}', { "Content-Length": "2" }))).status, 413);
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of ['{"a":"', "012345", '6789"}']) controller.enqueue(new TextEncoder().encode(chunk));
      controller.close();
    },
  });
  equal((await handler(request(stream))).status, 413);
});

Deno.test("UUID fields accept scalar IDs only", () => {
  const fixture = "97a83b4c-2bb6-4bbd-af86-c4074f18284e";
  equal(isUUID(fixture), true);
  equal(isUUID([fixture]), false);
  equal(isUUID(` ${fixture}`), false);
});

Deno.test("unexpected errors use a fixed public response", async () => {
  const failing = serveJSON(16, () => Promise.reject(new Error("internal error details")));
  const response = await failing(request("{}"));
  equal(response.status, 503);
  equal(await response.text(), '{"error":"service_unavailable"}');
});
