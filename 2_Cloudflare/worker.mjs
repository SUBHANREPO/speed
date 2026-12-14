import bundledPayload from "../1_GitHub/2.lua";

// This is a basic delivery gate, not proof that a request originated inside
// the game. A client can imitate a User-Agent, so do not treat it as a secret.
const GAME_USER_AGENT = "LuaClient/1.0";
const RESPONSE_HEADERS = {
  "Cache-Control": "no-store, no-cache, no-transform, max-age=0",
  "Pragma": "no-cache",
  "X-Content-Type-Options": "nosniff",
};

class RequestError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function response(body, status = 200, headers = {}) {
  return new Response(body, {
    status,
    headers: {
      ...RESPONSE_HEADERS,
      "Content-Type": "text/plain; charset=utf-8",
      ...headers,
    },
  });
}

async function readForm(request) {
  const contentType = (request.headers.get("Content-Type") || "")
    .split(";", 1)[0].trim().toLowerCase();
  if (contentType !== "application/x-www-form-urlencoded") {
    throw new RequestError(400, "Bad request");
  }

  let body;
  try {
    body = await request.text();
  } catch {
    throw new RequestError(400, "Bad request");
  }

  const form = new URLSearchParams(body);
  if (
    form.getAll("key_path").length !== 1 ||
    [...form.keys()].some((key) => key !== "key_path") ||
    form.get("key_path") !== "2.lua"
  ) {
    throw new RequestError(404, "Not found");
  }
}

export function createHandler(payload = bundledPayload) {
  const bytes = payload instanceof ArrayBuffer
    ? payload.slice(0)
    : ArrayBuffer.isView(payload)
      ? new Uint8Array(payload.buffer, payload.byteOffset, payload.byteLength).slice().buffer
      : null;

  if (bytes === null) {
    throw new TypeError("Bundled Lua source must be binary data");
  }

  return async function fetch(request) {
    try {
      const url = new URL(request.url);

      // Only the exact root POST route is accepted. GET, HEAD, health checks,
      // alternate paths, and browser preflight requests receive no payload.
      if (url.pathname !== "/" || request.method.toUpperCase() !== "POST") {
        return response("Not found", 404);
      }

      // Match the User-Agent already supplied by the in-game HTTP loader.
      // This blocks ordinary curl/browser requests, but is spoofable.
      if (request.headers.get("User-Agent") !== GAME_USER_AGENT) {
        return response("Not found", 404);
      }

      await readForm(request);
      return response(bytes);
    } catch (error) {
      return error instanceof RequestError
        ? response(error.message, error.status)
        : response("Internal error", 500);
    }
  };
}

export default { fetch: createHandler() };
