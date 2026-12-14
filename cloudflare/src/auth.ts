const SESSION_COOKIE_NAME = 'oura_session';
const SESSION_TTL_SEC = 30 * 24 * 60 * 60; // 30 days

const encoder = new TextEncoder();

export function timingSafeStringEqual(a: string, b: string): boolean {
  const bufA = encoder.encode(a);
  const bufB = encoder.encode(b);
  const len = Math.max(bufA.length, bufB.length);
  let diff = bufA.length ^ bufB.length;
  for (let i = 0; i < len; i++) {
    diff |= (bufA[i] ?? 0) ^ (bufB[i] ?? 0);
  }
  return diff === 0;
}

function toHex(bytes: ArrayBuffer): string {
  return Array.from(new Uint8Array(bytes))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

async function hmacSign(secret: string, payload: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    'raw',
    encoder.encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign']
  );
  const sig = await crypto.subtle.sign('HMAC', key, encoder.encode(payload));
  return toHex(sig);
}

function getSigningSecret(env: Env): string {
  return `oura-session-v1:${env.DASHBOARD_PASSWORD || ''}:${env.SYNC_TOKEN || ''}`;
}

function parseCookies(req: Request): Record<string, string> {
  const header = req.headers.get('Cookie') || '';
  const out: Record<string, string> = {};
  for (const part of header.split(';')) {
    const idx = part.indexOf('=');
    if (idx === -1) continue;
    const k = part.slice(0, idx).trim();
    const v = part.slice(idx + 1).trim();
    if (k) out[k] = decodeURIComponent(v);
  }
  return out;
}

export async function createSessionCookie(env: Env, isSecure: boolean): Promise<string> {
  const exp = Math.floor(Date.now() / 1000) + SESSION_TTL_SEC;
  const payload = `v1.${exp}`;
  const sig = await hmacSign(getSigningSecret(env), payload);
  const value = `${payload}.${sig}`;
  const flags = [
    `${SESSION_COOKIE_NAME}=${encodeURIComponent(value)}`,
    'Path=/',
    `Max-Age=${SESSION_TTL_SEC}`,
    'HttpOnly',
    'SameSite=Lax',
    ...(isSecure ? ['Secure'] : []),
  ];
  return flags.join('; ');
}

export function clearSessionCookie(isSecure: boolean): string {
  const flags = [
    `${SESSION_COOKIE_NAME}=`,
    'Path=/',
    'Max-Age=0',
    'HttpOnly',
    'SameSite=Lax',
    ...(isSecure ? ['Secure'] : []),
  ];
  return flags.join('; ');
}

export async function hasValidSession(req: Request, env: Env): Promise<boolean> {
  if (!env.DASHBOARD_PASSWORD) return false;
  const cookies = parseCookies(req);
  const raw = cookies[SESSION_COOKIE_NAME];
  if (!raw) return false;
  const parts = raw.split('.');
  if (parts.length !== 3 || parts[0] !== 'v1') return false;
  const exp = Number(parts[1]);
  if (!Number.isFinite(exp) || exp < Math.floor(Date.now() / 1000)) return false;
  const payload = `${parts[0]}.${parts[1]}`;
  const expectedSig = await hmacSign(getSigningSecret(env), payload);
  return timingSafeStringEqual(parts[2], expectedSig);
}

export function checkBearerToken(req: Request, expectedToken: string | undefined): boolean {
  if (!expectedToken) return true;
  const header = req.headers.get('Authorization') || '';
  if (!header.startsWith('Bearer ')) return false;
  const provided = header.slice(7).trim();
  return timingSafeStringEqual(provided, expectedToken);
}

export async function checkApiReadAuth(req: Request, env: Env): Promise<boolean> {
  // Open-source default: if neither SYNC_TOKEN nor DASHBOARD_PASSWORD is set, allow local dev access
  if (!env.SYNC_TOKEN && !env.DASHBOARD_PASSWORD) return true;
  if (env.SYNC_TOKEN && checkBearerToken(req, env.SYNC_TOKEN)) return true;
  if (env.DASHBOARD_PASSWORD && (await hasValidSession(req, env))) return true;
  return false;
}

export function renderLoginPage(errorMsg?: string): Response {
  const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Oura Ring 4 · Sign In</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      min-height: 100vh;
      display: grid;
      place-items: center;
      background: #f8fafc;
      color: #0f172a;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", system-ui, sans-serif;
      padding: 20px;
    }
    .card {
      width: 100%;
      max-width: 360px;
      background: #ffffff;
      border: 1px solid #e2e8f0;
      border-radius: 18px;
      padding: 28px 26px;
      box-shadow: 0 12px 32px -12px rgba(15, 23, 42, 0.08);
    }
    h1 { font-size: 20px; font-weight: 650; letter-spacing: -0.02em; }
    p { font-size: 13px; color: #64748b; margin-top: 6px; line-height: 1.45; }
    form { margin-top: 20px; display: flex; flex-direction: column; gap: 12px; }
    input {
      width: 100%;
      padding: 11px 13px;
      border-radius: 10px;
      border: 1px solid #cbd5e1;
      font-size: 14px;
      outline: none;
      transition: border-color 0.15s ease;
    }
    input:focus { border-color: #0f172a; }
    button {
      padding: 11px 14px;
      border: none;
      border-radius: 10px;
      background: #0f172a;
      color: #ffffff;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
    }
    button:hover { background: #1e293b; }
    .err {
      margin-top: 12px;
      padding: 9px 11px;
      border-radius: 9px;
      background: #fff1f2;
      color: #be123c;
      border: 1px solid #fecdd3;
      font-size: 12.5px;
      font-weight: 500;
    }
  </style>
</head>
<body>
  <div class="card">
    <h1>Oura Ring 4</h1>
    <p>Enter your dashboard passphrase to view personal biometrics.</p>
    ${errorMsg ? `<div class="err">${errorMsg}</div>` : ''}
    <form method="POST" action="/auth/login">
      <input type="password" name="password" placeholder="Passphrase" autocomplete="current-password" required autofocus />
      <button type="submit">Unlock Dashboard</button>
    </form>
  </div>
</body>
</html>`;

  return new Response(html, {
    status: errorMsg ? 401 : 200,
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
      'Cache-Control': 'no-store',
    },
  });
}
