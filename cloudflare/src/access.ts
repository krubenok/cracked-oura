import { createRemoteJWKSet, jwtVerify } from 'jose';

let provider: { issuer: string; keys: ReturnType<typeof createRemoteJWKSet> } | undefined;

export async function verifyAccess(req: Request, env: Env): Promise<boolean> {
  const token = req.headers.get('Cf-Access-Jwt-Assertion');
  const issuer = env.ACCESS_ISSUER;
  if (!token || !issuer || !env.ACCESS_AUD || !env.ACCESS_EMAIL ||
      !/^https:\/\/[a-z0-9-]+\.cloudflareaccess\.com$/.test(issuer)) return false;
  if (provider?.issuer !== issuer) {
    provider = { issuer, keys: createRemoteJWKSet(new URL('/cdn-cgi/access/certs', issuer)) };
  }
  try {
    const { payload } = await jwtVerify(token, provider.keys, {
      issuer, audience: env.ACCESS_AUD, algorithms: ['RS256'], requiredClaims: ['exp', 'iat', 'sub'],
    });
    return payload.type === 'app' && typeof payload.email === 'string' &&
      payload.email.toLowerCase() === env.ACCESS_EMAIL.toLowerCase();
  } catch {
    return false;
  }
}
