// Supabase JWT verification.
//
// Modern Supabase projects sign JWTs with ES256 (asymmetric) using a
// rotating key set published at the project's JWKS endpoint. Older
// projects used HS256 with a shared secret; we don't support that path
// here because publishable-key projects are the default for any new
// install and the asymmetric path is strictly more secure for a public
// edge worker (no shared secret to leak).
//
// We use `jose` for the heavy lifting: JWKS fetch with kid-based key
// selection, signature verification, and standard-claim checks. The
// `createRemoteJWKSet` helper handles caching and refresh-on-miss
// internally, which means a key rotation on the Supabase side just
// works after the next request.
//
// Cold-start cost: one fetch of the JWKS document on the first request
// per isolate. Subsequent requests reuse the cached key set.

import {
  createRemoteJWKSet,
  jwtVerify,
  type JWTPayload,
  type JWTVerifyGetKey,
} from "jose";

interface CachedJwks {
  url: string;
  jwks: ReturnType<typeof createRemoteJWKSet>;
}

let cached: CachedJwks | null = null;

function getJwks(supabaseUrl: string): ReturnType<typeof createRemoteJWKSet> {
  const url = `${supabaseUrl}/auth/v1/.well-known/jwks.json`;
  if (cached && cached.url === url) {
    return cached.jwks;
  }
  const jwks = createRemoteJWKSet(new URL(url));
  cached = { url, jwks };
  return jwks;
}

export class JwtError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "JwtError";
  }
}

export interface VerifiedJwt {
  sub: string;
  payload: JWTPayload;
}

/**
 * Verify a Supabase JWT and return its `sub` claim (the user UUID).
 *
 * Validates: signature against the project JWKS (asymmetric algorithms
 * only), `exp` not expired, `iss` equals `${SUPABASE_URL}/auth/v1`,
 * `aud` and `role` are `authenticated`, and `sub` is present.
 *
 * Only a signed-in user's token passes. The project's anon and
 * service_role keys already fail on issuer and `sub`; the role and
 * audience checks keep it that way for any other token shape the auth
 * server may issue (#345).
 *
 * Throws `JwtError` on any failure. Callers should map this to a 401.
 */
export async function verifySupabaseJwt(
  token: string,
  supabaseUrl: string,
  keys: JWTVerifyGetKey = getJwks(supabaseUrl),
): Promise<VerifiedJwt> {
  const issuer = `${supabaseUrl}/auth/v1`;

  let payload: JWTPayload;
  try {
    const result = await jwtVerify(token, keys, {
      issuer,
      audience: "authenticated",
      algorithms: ["ES256", "RS256"],
    });
    payload = result.payload;
  } catch (err) {
    // jose throws specific subclasses (JWTExpired, JWSSignatureVerificationFailed,
    // etc). For the Worker's purposes they all collapse to "invalid token".
    // If we ever need to distinguish, the err.code is on the thrown object.
    throw new JwtError(`jwt verification failed: ${(err as Error).message}`);
  }

  const sub = payload.sub;
  if (typeof sub !== "string" || sub.length === 0) {
    throw new JwtError("jwt missing sub claim");
  }
  if (payload.role !== "authenticated") {
    throw new JwtError("jwt role is not authenticated");
  }
  return { sub, payload };
}

/**
 * Extract the bearer token from an `Authorization: Bearer <token>`
 * header. Returns null if missing or malformed; callers should map
 * null to a 401.
 */
export function extractBearerToken(request: Request): string | null {
  const header = request.headers.get("Authorization");
  if (!header) return null;
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  return match ? match[1].trim() : null;
}
