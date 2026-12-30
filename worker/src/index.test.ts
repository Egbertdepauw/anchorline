import { beforeEach, describe, expect, it, vi } from "vitest";
import worker from "./index";
import { JwtError, verifySupabaseJwt } from "./jwt";
import { presignDownload, presignUpload } from "./r2";
import type { Env } from "./types";

vi.mock("./jwt", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./jwt")>()),
  verifySupabaseJwt: vi.fn(),
}));
vi.mock("./r2", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./r2")>()),
  presignUpload: vi.fn(),
  presignDownload: vi.fn(),
}));

const ROUTES = ["/sign-upload", "/sign-download", "/delete", "/usage"];
const BODY_ROUTES = ["/sign-upload", "/sign-download", "/delete"];
const KEY_ROUTES = ["/sign-download", "/delete"];

function fakeEnv() {
  const list = vi.fn(async () => ({ objects: [], truncated: false }));
  const del = vi.fn(async () => {});
  const limit = vi.fn(async () => ({ success: true }));
  const env = {
    BUCKET: { list, delete: del },
    SIGN_UPLOAD_LIMITER: { limit },
    QUOTA_BYTES: "1000",
    QUOTA_FILES: "10",
    UPLOADS_ENABLED: "true",
  } as unknown as Env;
  return { env, list, del, limit };
}

function post(path: string, opts: { auth?: string | null; type?: string; body?: string } = {}) {
  const headers: Record<string, string> = { "Content-Type": opts.type ?? "application/json" };
  const auth = opts.auth === undefined ? "Bearer t" : opts.auth;
  if (auth !== null) headers.Authorization = auth;
  return new Request(`https://w.test${path}`, {
    method: "POST",
    headers,
    body: opts.body ?? "{}",
  });
}

async function call(request: Request, env: Env) {
  const res = await worker.fetch(request, env);
  return { status: res.status, body: await res.json() };
}

beforeEach(() => {
  vi.mocked(verifySupabaseJwt).mockReset().mockResolvedValue({ sub: "me", payload: {} });
  vi.mocked(presignUpload).mockReset();
  vi.mocked(presignDownload).mockReset().mockResolvedValue({ url: "https://r2/x", expiresAt: 123 });
});

describe.each(ROUTES)("auth on %s", (path) => {
  // A body and content type that would be rejected on their own show that
  // auth is checked first.
  const bad = { type: "text/plain", body: "nope" };

  it("is 401 missing_token without a bearer token", async () => {
    const { env, list, del, limit } = fakeEnv();
    const r = await call(post(path, { ...bad, auth: null }), env);
    expect(r).toEqual({ status: 401, body: { error: "missing_token" } });
    expect(verifySupabaseJwt).not.toHaveBeenCalled();
    for (const spy of [list, del, limit]) expect(spy).not.toHaveBeenCalled();
  });

  it("is 401 invalid_token when verification fails", async () => {
    vi.mocked(verifySupabaseJwt).mockRejectedValue(new JwtError("bad"));
    const { env, list, del, limit } = fakeEnv();
    const r = await call(post(path, bad), env);
    expect(r).toEqual({ status: 401, body: { error: "invalid_token" } });
    for (const spy of [list, del, limit]) expect(spy).not.toHaveBeenCalled();
  });

  it("is 500 internal_error when verification breaks otherwise", async () => {
    vi.mocked(verifySupabaseJwt).mockRejectedValue(new Error("jwks down"));
    vi.spyOn(console, "error").mockImplementationOnce(() => {});
    const r = await call(post(path), fakeEnv().env);
    expect(r).toEqual({ status: 500, body: { error: "internal_error" } });
  });
});

describe.each(BODY_ROUTES)("body of %s", (path) => {
  it("is 415 for a non-JSON content type", async () => {
    const r = await call(post(path, { type: "text/plain" }), fakeEnv().env);
    expect(r).toEqual({ status: 415, body: { error: "unsupported_media_type" } });
  });

  it("is 400 for malformed JSON", async () => {
    const r = await call(post(path, { body: "{" }), fakeEnv().env);
    expect(r).toEqual({ status: 400, body: { error: "malformed_json" } });
  });
});

describe.each(KEY_ROUTES)("object key on %s", (path) => {
  async function send(body: unknown) {
    const fake = fakeEnv();
    const r = await call(post(path, { body: JSON.stringify(body) }), fake.env);
    expect(presignDownload).not.toHaveBeenCalled();
    expect(fake.del).not.toHaveBeenCalled();
    return r;
  }

  it("is 400 with the validation message for a missing key", async () => {
    expect(await send({})).toEqual({
      status: 400,
      body: { error: "object_key must be 1..1024 chars" },
    });
  });

  it("is 400 for a traversal, before ownership", async () => {
    expect(await send({ object_key: "attachments/other/../x" })).toEqual({
      status: 400,
      body: { error: "object_key has invalid shape" },
    });
  });

  it("is 403 for another user's key, without touching R2", async () => {
    expect(await send({ object_key: "attachments/other/d/f" })).toEqual({
      status: 403,
      body: { error: "forbidden" },
    });
  });
});

describe("owned object key", () => {
  const key = "attachments/me/d/f";
  const body = JSON.stringify({ object_key: key });

  it("is presigned for download", async () => {
    const r = await call(post("/sign-download", { body }), fakeEnv().env);
    expect(r).toEqual({ status: 200, body: { download_url: "https://r2/x", expires_at: 123 } });
    expect(presignDownload).toHaveBeenCalledWith(expect.objectContaining({ key }));
  });

  it("is deleted", async () => {
    const { env, del } = fakeEnv();
    const r = await call(post("/delete", { body }), env);
    expect(r).toEqual({ status: 200, body: { ok: true } });
    expect(del).toHaveBeenCalledWith(key);
  });
});
