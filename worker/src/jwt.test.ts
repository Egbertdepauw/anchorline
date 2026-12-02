import { describe, expect, it } from "vitest";
import {
  createLocalJWKSet,
  exportJWK,
  generateKeyPair,
  SignJWT,
  type JWTPayload,
} from "jose";
import { JwtError, verifySupabaseJwt } from "./jwt";

const supabaseUrl = "https://project.supabase.co";
const issuer = `${supabaseUrl}/auth/v1`;

async function setup() {
  const { publicKey, privateKey } = await generateKeyPair("ES256");
  const jwk = { ...(await exportJWK(publicKey)), kid: "k1", alg: "ES256" };
  const keys = createLocalJWKSet({ keys: [jwk] });
  const sign = (claims: JWTPayload, opts: { aud?: string } = {}) => {
    const jwt = new SignJWT(claims)
      .setProtectedHeader({ alg: "ES256", kid: "k1" })
      .setIssuer(issuer)
      .setIssuedAt()
      .setExpirationTime("5m");
    if (opts.aud !== undefined) jwt.setAudience(opts.aud);
    return jwt.sign(privateKey);
  };
  return { keys, sign };
}

const user = { sub: "user-1", role: "authenticated" };

describe("verifySupabaseJwt (#345)", () => {
  it("accepts a signed-in user's token", async () => {
    const { keys, sign } = await setup();
    const token = await sign(user, { aud: "authenticated" });
    const verified = await verifySupabaseJwt(token, supabaseUrl, keys);
    expect(verified.sub).toBe("user-1");
  });

  for (const role of ["anon", "service_role", undefined]) {
    it(`rejects role ${role}`, async () => {
      const { keys, sign } = await setup();
      const token = await sign({ sub: "user-1", role }, { aud: "authenticated" });
      await expect(verifySupabaseJwt(token, supabaseUrl, keys)).rejects.toThrow(
        JwtError,
      );
    });
  }

  it("rejects a wrong or missing audience", async () => {
    const { keys, sign } = await setup();
    for (const token of [await sign(user, { aud: "other" }), await sign(user)]) {
      await expect(verifySupabaseJwt(token, supabaseUrl, keys)).rejects.toThrow(
        JwtError,
      );
    }
  });

  it("rejects a token without sub", async () => {
    const { keys, sign } = await setup();
    const token = await sign({ role: "authenticated" }, { aud: "authenticated" });
    await expect(verifySupabaseJwt(token, supabaseUrl, keys)).rejects.toThrow(
      JwtError,
    );
  });

  it("rejects an HS256 token", async () => {
    const { keys } = await setup();
    const token = await new SignJWT(user)
      .setProtectedHeader({ alg: "HS256" })
      .setIssuer(issuer)
      .setAudience("authenticated")
      .setExpirationTime("5m")
      .sign(new TextEncoder().encode("a-shared-secret-of-enough-length!!"));
    await expect(verifySupabaseJwt(token, supabaseUrl, keys)).rejects.toThrow(
      JwtError,
    );
  });
});
