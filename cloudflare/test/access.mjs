import assert from 'node:assert/strict';
import { build } from 'esbuild';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';

const { outputFiles } = await build({
  entryPoints: ['src/index.ts'], write: false, format: 'esm', bundle: true,
});
const worker = (await import('data:text/javascript;base64,' + Buffer.from(outputFiles[0].contents).toString('base64'))).default;
const env = {
  ACCESS_HOST: 'ring.example.org', ACCESS_EMAIL: 'owner@example.org',
  ACCESS_ISSUER: 'https://team.cloudflareaccess.com', ACCESS_AUD: 'dashboard',
  ASSETS: { fetch: () => new Response('dashboard') },
  SYNC_TOKEN: 'sync', MCP_TOKEN: 'mcp', DASHBOARD_PASSWORD: 'old',
};
const origin = 'https://' + env.ACCESS_HOST;
const api = 'https://example.workers.dev';
const { publicKey, privateKey } = await generateKeyPair('RS256');
const key = await exportJWK(publicKey);
globalThis.fetch = async url => {
  assert.equal(String(url), env.ACCESS_ISSUER + '/cdn-cgi/access/certs');
  return Response.json({ keys: [{ ...key, kid: 'test' }] });
};
async function sign(claims = {}) {
  return new SignJWT({ type: 'app', email: env.ACCESS_EMAIL, sub: 'user', aud: env.ACCESS_AUD,
    iss: env.ACCESS_ISSUER, exp: Math.floor(Date.now()/1000)+60, ...claims })
    .setProtectedHeader({ alg: 'RS256', kid: 'test' }).setIssuedAt().sign(privateKey);
}
function request(url, headers = {}, method = 'GET', config = env) {
  return worker.fetch(new Request(url, { headers, method }), config);
}
const jwt = token => ({ 'Cf-Access-Jwt-Assertion': token });
const login = jwt(await sign());
const sync = { authorization: 'Bearer sync' };
const page = await request(origin, login);
assert.equal(await page.text(), 'dashboard');
assert.match(page.headers.get('Cache-Control'), /no-store/);
for (const claims of [{ email: 'guest@example.org' }, { type: 'org' }, { exp: 1 }, { aud: 'other' }, { iss: 'https://other.cloudflareaccess.com' }]) {
  assert.equal((await request(origin, jwt(await sign(claims)))).status, 403);
}
assert.equal((await request(origin + '/api/state', sync)).status, 403);
assert.equal((await request(origin + '/mcp', login)).status, 404);
assert.equal((await request(origin + '/api/activities', login, 'POST')).status, 403);
assert.equal((await request(origin + '/api/activities/0', { ...login, origin }, 'DELETE')).status, 400);
assert.equal((await request(api)).headers.get('location'), origin+'/');
assert.equal((await request(api + '/auth/login', {}, 'POST')).status, 404);
assert.equal((await request(api + '/api/state', login)).status, 401);
assert.equal((await request(api + '/api/activities/0', sync, 'DELETE')).status, 400);
assert.equal((await request(api + '/mcp?token=mcp', sync)).status, 401);
assert.equal((await request(api + '/mcp', { authorization: 'Bearer mcp' }, 'DELETE')).status, 204);
assert.equal((await request(api, {}, 'GET', { ...env, ACCESS_AUD: undefined })).status, 503);
console.log('Access identity, origin, protected assets and client token separation passed');
const unchanged = await request(origin + '/api/state?since=12345', login, 'GET', {
  ...env, DB: { prepare(sql) {
    assert.match(sql, /^SELECT last_sync_at FROM ring_status/);
    return { bind() { return { first: async () => 12345 }; } };
  }},
});
assert.equal(unchanged.status,204);
assert.equal(await unchanged.text(), '');
const limited = await request(api + '/api/state', sync, 'GET', {
  ...env, DB: { prepare() { throw new Error("D1_ERROR: Your account has exceeded D1's free tier daily row read limit."); } },
});
assert.equal(limited.status,503);
assert.equal((await limited.json()).error,'D1_DAILY_LIMIT');
assert.equal(new Date(limited.headers.get('Retry-After')).getUTCHours(),0);
console.log('Unchanged dashboard and quota reset response passed');
