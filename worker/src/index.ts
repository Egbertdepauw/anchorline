// CCRLog attachments Worker — entry point.
//
// Routes:
//   POST   /sign-upload     mint a presigned R2 PUT URL
//   POST   /sign-download   mint a presigned R2 GET URL
//   POST   /delete          delete an R2 object via the BUCKET binding
//   POST   /usage           current attachment usage and limits
//   OPTIONS *               CORS preflight
//
// Every non-preflight route requires `Authorization: Bearer <jwt>`.
// The JWT is verified against the Supabase project's JWKS; its `sub`
// claim is the owner_id used for the per-user object-key prefix.
//
// The Worker does NOT touch Postgres. Attachment metadata syncs through
// PowerSync on the Flutter side. The Worker owns R2 and only R2.

import { handlePreflight, withCors } from "./cors";
import { keepAlive } from "./keepalive";
import { extractBearerToken, JwtError, verifySupabaseJwt } from "./jwt";
import { usageFor } from "./quota";
import { gateSignUpload, rateLimitResponse } from "./upload_gate";
import { buildObjectKey, presignDownload, presignUpload } from "./r2";
import {
  objectKeyBelongsToUser,
  parseObjectKeyBody,
  parseSignUpload,
  ValidationError,
} from "./validation";
import type {
  DeleteResponse,
  Env,
  ErrorResponse,
  SignDownloadResponse,
  SignUploadResponse,
  UsageResponse,
} from "./types";

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const allowed = env.ALLOWED_ORIGINS ?? "";

    if (request.method === "OPTIONS") {
      return handlePreflight(request, allowed);
    }

    let response: Response;
    try {
      response = await dispatch(request, env, url);
    } catch (err) {
      console.error("worker error:", err);
      response = jsonError(500, "internal_error");
    }
    return withCors(response, request, allowed);
  },

  // Daily cron (see wrangler.toml, issue #98): temporary free-tier
  // keep-alive so Supabase doesn't pause the project.
  async scheduled(_event: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(keepAlive(env));
  },
} satisfies ExportedHandler<Env>;

// Top-level route dispatch. Kept tiny — each handler owns its own
// validation + execution.
async function dispatch(request: Request, env: Env, url: URL): Promise<Response> {
  if (request.method !== "POST") {
    return jsonError(405, "method_not_allowed");
  }
  switch (url.pathname) {
    case "/sign-upload":
      return withAuth(request, env, (sub) => handleSignUpload(request, env, sub));
    case "/sign-download":
      return withAuth(request, env, (sub) => handleSignDownload(request, env, sub));
    case "/delete":
      return withAuth(request, env, (sub) => handleDelete(request, env, sub));
    case "/usage":
      return withAuth(request, env, (sub) => handleUsage(env, sub));
    default:
      return jsonError(404, "not_found");
  }
}

async function handleSignUpload(request: Request, env: Env, sub: string): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;

  let parsed;
  try {
    parsed = parseSignUpload(body);
  } catch (err) {
    return jsonError(400, (err as ValidationError).message);
  }

  const gate = await gateSignUpload(env, sub, parsed.sizeBytes);
  if (!gate.ok) return gate.response;

  const objectKey = buildObjectKey(sub, parsed.diveId, parsed.ext);
  const presigned = await presignUpload({
    accountId: env.R2_ACCOUNT_ID,
    bucket: env.R2_BUCKET_NAME,
    accessKeyId: env.R2_ACCESS_KEY_ID,
    secretAccessKey: env.R2_SECRET_ACCESS_KEY,
    key: objectKey,
    mimeType: parsed.mimeType,
    sizeBytes: parsed.sizeBytes,
  });

  const payload: SignUploadResponse = {
    ...gate.usage,
    object_key: objectKey,
    upload_url: presigned.url,
    expires_at: presigned.expiresAt,
  };
  return Response.json(payload);
}

async function handleSignDownload(request: Request, env: Env, sub: string): Promise<Response> {
  const key = await readOwnedObjectKey(request, sub);
  if (key instanceof Response) return key;

  const presigned = await presignDownload({
    accountId: env.R2_ACCOUNT_ID,
    bucket: env.R2_BUCKET_NAME,
    accessKeyId: env.R2_ACCESS_KEY_ID,
    secretAccessKey: env.R2_SECRET_ACCESS_KEY,
    key,
  });

  const payload: SignDownloadResponse = {
    download_url: presigned.url,
    expires_at: presigned.expiresAt,
  };
  return Response.json(payload);
}

async function handleDelete(request: Request, env: Env, sub: string): Promise<Response> {
  const key = await readOwnedObjectKey(request, sub);
  if (key instanceof Response) return key;

  // The R2 binding gives the Worker direct delete access. No presign
  // dance, no extra HTTP roundtrip. R2.delete is idempotent — deleting
  // a missing key is a successful no-op, which is the right behavior
  // for a "make sure this is gone" call from a client retry path.
  await env.BUCKET.delete(key);

  const payload: DeleteResponse = { ok: true };
  return Response.json(payload);
}

// Read-only, so not behind UPLOADS_ENABLED. It does a full R2 list(), so
// it is rate-limited on its own budget ("usage:" key prefix).
async function handleUsage(env: Env, sub: string): Promise<Response> {
  const limited = await rateLimitResponse(env, `usage:${sub}`);
  if (limited) return limited;

  const payload: UsageResponse = {
    ...(await usageFor(env, sub)),
    uploads_enabled: env.UPLOADS_ENABLED === "true",
  };
  return Response.json(payload);
}

// ---- helpers ---------------------------------------------------------------

/**
 * Runs `handle` only for a request with a verified bearer token, passing it
 * the token's `sub`. Otherwise the answer is 401 (`missing_token` or
 * `invalid_token`) and neither the body nor any binding is touched. Errors
 * other than `JwtError` propagate, so they end as a 500, never as access.
 */
async function withAuth(
  request: Request,
  env: Env,
  handle: (sub: string) => Promise<Response>,
): Promise<Response> {
  const token = extractBearerToken(request);
  if (!token) return jsonError(401, "missing_token");
  let sub: string;
  try {
    ({ sub } = await verifySupabaseJwt(token, env.SUPABASE_URL));
  } catch (err) {
    if (err instanceof JwtError) return jsonError(401, "invalid_token");
    throw err;
  }
  return handle(sub);
}

/**
 * Returns the body's `object_key` only if it is well formed and under `sub`'s
 * own prefix; otherwise the error response (415 or 400 for a bad body, 403 for
 * someone else's key). It never touches R2, so call it before anything that
 * does.
 */
async function readOwnedObjectKey(request: Request, sub: string): Promise<string | Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;

  let key: string;
  try {
    key = parseObjectKeyBody(body);
  } catch (err) {
    return jsonError(400, (err as ValidationError).message);
  }
  if (!objectKeyBelongsToUser(key, sub)) {
    return jsonError(403, "forbidden");
  }
  return key;
}

async function readJson(request: Request): Promise<unknown | Response> {
  const ct = request.headers.get("Content-Type") ?? "";
  if (!ct.toLowerCase().includes("application/json")) {
    return jsonError(415, "unsupported_media_type");
  }
  try {
    return await request.json();
  } catch {
    return jsonError(400, "malformed_json");
  }
}

function jsonError(status: number, error: string): Response {
  const body: ErrorResponse = { error };
  return Response.json(body, { status });
}
