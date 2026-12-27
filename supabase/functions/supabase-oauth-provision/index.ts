const DEFAULT_API_BASE = 'https://api.supabase.com/v1';
const DEFAULT_CLIENT_ID = 'a4db211c-460f-4b7a-916b-73ee522da633';
const DEFAULT_MAX_POLL_ATTEMPTS = 4;
const DEFAULT_POLL_INTERVAL_MS = 3000;
const DEFAULT_MAX_POLL_DURATION_MS = 12_000;
const RESUME_TOKEN_TTL_MS = 10 * 60 * 1000;
const MAX_RESUME_TOKEN_LENGTH = 8192;
const TERMINAL_PROJECT_STATUSES = new Set([
  'INIT_FAILED',
  'RESTORE_FAILED',
  'PAUSE_FAILED',
  'PAUSING',
  'GOING_DOWN',
  'REMOVED',
  'INACTIVE',
  'PAUSED',
]);
const ALLOWED_CORS_HEADERS = 'authorization, apikey, content-type, x-client-info';
const ALLOWED_CORS_METHODS = 'POST, OPTIONS';
const DB_PASSWORD_CHARS = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#%^*';
const TEXT_ENCODER = new TextEncoder();
const TEXT_DECODER = new TextDecoder();

// Keep schema in sync with frontend/lib/services/supabase_management_service.dart (migrationSql).
const MIGRATION_SQL = `
create table if not exists public.playback_progress (
    match_id text primary key,
    youtube_id text,
    position_seconds integer not null,
    default_offset_seconds integer not null default 0,
    duration_seconds integer,
    updated_at timestamptz not null default now()
);
alter table public.playback_progress enable row level security;
do $$ begin
  if not exists (select 1 from pg_policies where tablename = 'playback_progress' and policyname = 'Allow anon progress') then
    create policy "Allow anon progress" on public.playback_progress for all using (true) with check (true);
  end if;
end $$;

create table if not exists public.user_settings (
    key text primary key,
    value jsonb not null,
    updated_at timestamptz not null default now()
);
alter table public.user_settings enable row level security;
do $$ begin
  if not exists (select 1 from pg_policies where tablename = 'user_settings' and policyname = 'Allow anon settings') then
    create policy "Allow anon settings" on public.user_settings for all using (true) with check (true);
  end if;
end $$;

create table if not exists public._wtt_keepalive (
    id int primary key default 1,
    last_ping timestamptz not null default now()
);
alter table public._wtt_keepalive enable row level security;
do $$ begin
  if not exists (select 1 from pg_policies where tablename = '_wtt_keepalive' and policyname = 'Allow anon keepalive') then
    create policy "Allow anon keepalive" on public._wtt_keepalive for all using (true) with check (true);
  end if;
end $$;
insert into public._wtt_keepalive (id, last_ping) values (1, now()) on conflict (id) do update set last_ping = now();
`;

export interface HandlerDeps {
  fetch?: typeof fetch;
  getEnv?: (key: string) => string | undefined;
  sleep?: (ms: number) => Promise<void>;
  now?: () => number;
  apiBase?: string;
  maxPollAttempts?: number;
  pollIntervalMs?: number;
  maxPollDurationMs?: number;
}

class HttpError extends Error {
  readonly status: number;

  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

function defaultGetEnv(key: string): string | undefined {
  try {
    return Deno.env.get(key);
  } catch {
    return undefined;
  }
}

function defaultSleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function parseCsvEnv(value: string | undefined): string[] {
  if (!value) return [];
  return value
    .split(',')
    .map((entry) => entry.trim())
    .filter((entry) => entry.length > 0);
}

function isAllowedOrigin(origin: string, getEnv: (key: string) => string | undefined): boolean {
  let parsed: URL;
  try {
    parsed = new URL(origin);
  } catch {
    return false;
  }

  if (origin === 'https://danilovsergei.github.io') {
    return true;
  }
  if (
    parsed.protocol === 'http:' &&
    (parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1')
  ) {
    return true;
  }

  const extraOrigins = parseCsvEnv(getEnv('ALLOWED_ORIGINS'));
  return extraOrigins.includes(origin);
}

function isAllowedRedirectUri(
  redirectUri: string,
  getEnv: (key: string) => string | undefined,
): boolean {
  let parsed: URL;
  try {
    parsed = new URL(redirectUri);
  } catch {
    return false;
  }

  if (
    parsed.username ||
    parsed.password ||
    parsed.hash ||
    parsed.search ||
    redirectUri.includes('?') ||
    redirectUri.includes('#')
  ) {
    return false;
  }

  const normalized = redirectUri.replace(/\/+$/, '');
  if (normalized === 'https://danilovsergei.github.io/wtt-youtube-organizer') {
    return true;
  }
  if (
    parsed.protocol === 'http:' &&
    (parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1')
  ) {
    return true;
  }

  const extraRedirects = parseCsvEnv(getEnv('ALLOWED_REDIRECT_URIS')).map((u) =>
    u.replace(/\/+$/, '')
  );
  return extraRedirects.includes(normalized);
}

function corsHeadersFor(origin: string | null): Record<string, string> {
  if (!origin) {
    return { Vary: 'Origin' };
  }
  return {
    'Access-Control-Allow-Origin': origin,
    'Access-Control-Allow-Methods': ALLOWED_CORS_METHODS,
    'Access-Control-Allow-Headers': ALLOWED_CORS_HEADERS,
    Vary: 'Origin',
  };
}

function jsonResponse(
  body: unknown,
  status: number,
  origin: string | null,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      ...corsHeadersFor(origin),
    },
  });
}

function generateDbPassword(): string {
  const bytes = new Uint8Array(20);
  crypto.getRandomValues(bytes);
  let password = '';
  for (const b of bytes) {
    password += DB_PASSWORD_CHARS[b % DB_PASSWORD_CHARS.length];
  }
  return password;
}

function extractErrorMessage(rawBody: string, fallback: string): string {
  const trimmed = rawBody.trim();
  if (!trimmed) return fallback;
  try {
    const decoded = JSON.parse(trimmed) as Record<string, unknown>;
    const desc = decoded.error_description ?? decoded.message ?? decoded.error;
    if (typeof desc === 'string' && desc.trim().length > 0) {
      return desc.trim();
    }
  } catch {
    // Plain-text upstream error body.
  }
  return trimmed.slice(0, 300);
}

function sanitizeUpstreamMessage(
  message: string,
  secrets: string[],
): string {
  let sanitized = message;
  for (const secret of secrets) {
    if (!secret) continue;
    sanitized = sanitized.split(secret).join('[redacted]');
    const encoded = encodeURIComponent(secret);
    if (encoded !== secret) {
      sanitized = sanitized.split(encoded).join('[redacted]');
    }
  }
  return sanitized;
}

async function readJsonOrThrow<T>(
  resp: Response,
  stepLabel: string,
  secrets: string[],
): Promise<T> {
  const text = await resp.text();
  if (!resp.ok) {
    const detail = sanitizeUpstreamMessage(
      extractErrorMessage(text, `${stepLabel} failed`),
      secrets,
    );
    throw new HttpError(resp.status, `${stepLabel} failed (${resp.status}): ${detail}`);
  }
  try {
    return JSON.parse(text) as T;
  } catch {
    throw new HttpError(502, `${stepLabel} returned invalid JSON`);
  }
}

interface ResumeTokenPayload {
  access_token: string;
  project_ref: string;
  exp: number;
}

function bytesToBase64Url(bytes: Uint8Array): string {
  let binary = '';
  for (const byte of bytes) {
    binary += String.fromCharCode(byte);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function base64UrlToBytes(input: string): Uint8Array {
  const normalized = input.replace(/-/g, '+').replace(/_/g, '/');
  const padded = normalized.padEnd(normalized.length + ((4 - (normalized.length % 4)) % 4), '=');
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

async function deriveResumeKey(clientSecret: string): Promise<CryptoKey> {
  const hash = await crypto.subtle.digest(
    'SHA-256',
    TEXT_ENCODER.encode(`wtt-oauth-resume-v1:${clientSecret}`),
  );
  return crypto.subtle.importKey('raw', hash, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt']);
}

async function sealResumeToken(
  payload: ResumeTokenPayload,
  clientSecret: string,
  origin: string | null,
): Promise<string> {
  const key = await deriveResumeKey(clientSecret);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encrypted = new Uint8Array(
    await crypto.subtle.encrypt(
      {
        name: 'AES-GCM',
        iv,
        additionalData: TEXT_ENCODER.encode(origin ?? ''),
      },
      key,
      TEXT_ENCODER.encode(JSON.stringify(payload)),
    ),
  );
  const combined = new Uint8Array(iv.length + encrypted.length);
  combined.set(iv, 0);
  combined.set(encrypted, iv.length);
  return bytesToBase64Url(combined);
}

async function unsealResumeToken(
  token: string,
  clientSecret: string,
  origin: string | null,
  nowMs: number,
): Promise<ResumeTokenPayload> {
  if (token.length > MAX_RESUME_TOKEN_LENGTH) {
    throw new HttpError(400, 'Invalid resume_token length');
  }
  let combined: Uint8Array;
  try {
    combined = base64UrlToBytes(token);
  } catch {
    throw new HttpError(400, 'Invalid resume_token encoding');
  }
  if (combined.length <= 28) {
    throw new HttpError(400, 'Invalid resume_token');
  }

  const key = await deriveResumeKey(clientSecret);
  const iv = combined.slice(0, 12);
  const ciphertext = combined.slice(12);
  let decryptedBytes: ArrayBuffer;
  try {
    decryptedBytes = await crypto.subtle.decrypt(
      {
        name: 'AES-GCM',
        iv,
        additionalData: TEXT_ENCODER.encode(origin ?? ''),
      },
      key,
      ciphertext,
    );
  } catch {
    throw new HttpError(400, 'Invalid or tampered resume_token');
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(TEXT_DECODER.decode(decryptedBytes));
  } catch {
    throw new HttpError(400, 'Invalid resume_token payload');
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new HttpError(400, 'Invalid resume_token payload');
  }
  const obj = parsed as Record<string, unknown>;
  const accessToken = obj.access_token;
  const projectRef = obj.project_ref;
  const exp = obj.exp;
  if (
    typeof accessToken !== 'string' ||
    accessToken.length === 0 ||
    typeof projectRef !== 'string' ||
    projectRef.trim().length === 0 ||
    typeof exp !== 'number' ||
    !Number.isFinite(exp)
  ) {
    throw new HttpError(400, 'Invalid resume_token fields');
  }
  if (nowMs > exp) {
    throw new HttpError(401, 'Provisioning session expired. Please click Sign in with Supabase again.');
  }
  return { access_token: accessToken, project_ref: projectRef.trim(), exp };
}

export async function handleRequest(
  req: Request,
  deps: HandlerDeps = {},
): Promise<Response> {
  const fetchFn = deps.fetch ?? globalThis.fetch;
  const getEnv = deps.getEnv ?? defaultGetEnv;
  const sleep = deps.sleep ?? defaultSleep;
  const now = deps.now ?? Date.now;
  const apiBase = (deps.apiBase ?? DEFAULT_API_BASE).replace(/\/+$/, '');
  const maxPollAttempts = deps.maxPollAttempts ?? DEFAULT_MAX_POLL_ATTEMPTS;
  const pollIntervalMs = deps.pollIntervalMs ?? DEFAULT_POLL_INTERVAL_MS;
  const maxPollDurationMs = deps.maxPollDurationMs ?? DEFAULT_MAX_POLL_DURATION_MS;

  const origin = req.headers.get('Origin');
  if (origin !== null && !isAllowedOrigin(origin, getEnv)) {
    return new Response(JSON.stringify({ error: 'Origin not allowed' }), {
      status: 403,
      headers: { 'Content-Type': 'application/json', Vary: 'Origin' },
    });
  }

  if (req.method === 'OPTIONS') {
    return new Response(null, {
      status: 204,
      headers: corsHeadersFor(origin),
    });
  }

  if (req.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405, origin);
  }

  let payload: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return jsonResponse({ error: 'Request body must be a JSON object' }, 400, origin);
    }
    payload = parsed as Record<string, unknown>;
  } catch {
    return jsonResponse({ error: 'Invalid JSON request body' }, 400, origin);
  }

  const resumeToken = typeof payload.resume_token === 'string'
    ? payload.resume_token.trim()
    : '';
  const code = typeof payload.code === 'string' ? payload.code.trim() : '';
  const redirectUri = typeof payload.redirect_uri === 'string'
    ? payload.redirect_uri.trim()
    : '';

  if (!resumeToken) {
    if (!code) {
      return jsonResponse({ error: 'Missing required field: code' }, 400, origin);
    }
    if (!redirectUri || !isAllowedRedirectUri(redirectUri, getEnv)) {
      return jsonResponse({ error: 'Invalid or disallowed redirect_uri' }, 400, origin);
    }
  }

  const clientId = (
    getEnv('WTT_OAUTH_CLIENT_ID') ??
    getEnv('SUPABASE_OAUTH_CLIENT_ID') ??
    DEFAULT_CLIENT_ID
  ).trim();
  const clientSecret = (
    getEnv('WTT_OAUTH_CLIENT_SECRET') ??
    getEnv('SUPABASE_OAUTH_CLIENT_SECRET') ??
    ''
  ).trim();
  if (!clientSecret) {
    return jsonResponse(
      { error: 'WTT_OAUTH_CLIENT_SECRET is not configured on the Edge Function.' },
      500,
      origin,
    );
  }

  const secretsToRedact = [clientSecret];

  try {
    let accessToken: string;
    let projectRef: string;
    let shouldPollHealth = false;
    let activeResumeToken = resumeToken;

    if (resumeToken) {
      // Resume path: unseal encrypted token and check project status once.
      const resumed = await unsealResumeToken(resumeToken, clientSecret, origin, now());
      accessToken = resumed.access_token;
      projectRef = resumed.project_ref;
      secretsToRedact.push(accessToken);

      const encodedProjectRef = encodeURIComponent(projectRef);
      const statusResp = await fetchFn(`${apiBase}/projects/${encodedProjectRef}`, {
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      let currentStatus = '';
      if (statusResp.ok) {
        try {
          const statusData = await statusResp.json() as Record<string, unknown>;
          currentStatus = String(statusData?.status ?? '').toUpperCase();
        } catch {
          // Transient malformed status payload; keep polling.
        }
      } else if (statusResp.status === 401 || statusResp.status === 403 || statusResp.status === 404) {
        const errText = await statusResp.text();
        const detail = sanitizeUpstreamMessage(
          extractErrorMessage(errText, 'Checking project status failed'),
          secretsToRedact,
        );
        throw new HttpError(statusResp.status, `Checking project status failed (${statusResp.status}): ${detail}`);
      } else {
        await statusResp.body?.cancel();
      }

      if (TERMINAL_PROJECT_STATUSES.has(currentStatus)) {
        throw new HttpError(
          502,
          `Supabase project entered unexpected status: ${currentStatus}. Check your Supabase dashboard and try again.`,
        );
      }
      if (currentStatus !== 'ACTIVE_HEALTHY') {
        return jsonResponse(
          {
            status: 'provisioning',
            project_ref: projectRef,
            resume_token: activeResumeToken,
            message: 'Initializing your personal Supabase database...',
          },
          202,
          origin,
        );
      }
    } else {
      // 1. Exchange authorization code for an OAuth access token server-side.
      const tokenBody = new URLSearchParams({
        grant_type: 'authorization_code',
        code,
        client_id: clientId,
        client_secret: clientSecret,
        redirect_uri: redirectUri,
      });
      const tokenResp = await fetchFn(`${apiBase}/oauth/token`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: tokenBody.toString(),
      });
      const tokenData = await readJsonOrThrow<Record<string, unknown>>(
        tokenResp,
        'OAuth token exchange',
        secretsToRedact,
      );
      accessToken = typeof tokenData.access_token === 'string'
        ? tokenData.access_token
        : '';
      if (!accessToken) {
        throw new HttpError(502, 'OAuth token response did not include an access token');
      }
      secretsToRedact.push(accessToken);

      const authHeadersInit = {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
      };

      // 2. Find "WTT Organizer" org, fallback to first authorized org, or create one.
      const orgsResp = await fetchFn(`${apiBase}/organizations`, {
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      const orgs = await readJsonOrThrow<unknown>(
        orgsResp,
        'Fetching organizations',
        secretsToRedact,
      );
      if (!Array.isArray(orgs)) {
        throw new HttpError(502, 'Fetching organizations returned an unexpected format');
      }

      const orgList = orgs as Array<Record<string, unknown>>;
      const wttOrg = orgList.find((o) => {
        const name = String(o.name ?? '').trim().toLowerCase();
        return name === 'wtt organizer' || name === 'wtt-organizer';
      });

      let orgId: string;
      if (wttOrg && typeof wttOrg.id === 'string' && wttOrg.id.trim().length > 0) {
        orgId = wttOrg.id.trim();
      } else if (orgList.length > 0 && typeof orgList[0].id === 'string' && orgList[0].id.trim().length > 0) {
        orgId = orgList[0].id.trim();
      } else {
        const createOrgResp = await fetchFn(`${apiBase}/organizations`, {
          method: 'POST',
          headers: authHeadersInit,
          body: JSON.stringify({ name: 'WTT Organizer' }),
        });
        const createdOrg = await readJsonOrThrow<Record<string, unknown>>(
          createOrgResp,
          'Creating organization',
          secretsToRedact,
        );
        orgId = String(createdOrg.id ?? '');
        if (!orgId) {
          throw new HttpError(502, 'Organization creation did not return an ID');
        }
      }

      // 3. Reuse existing "wtt-organizer" project or create a new free project.
      const projectsResp = await fetchFn(`${apiBase}/projects`, {
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      const projects = await readJsonOrThrow<unknown>(
        projectsResp,
        'Fetching projects',
        secretsToRedact,
      );
      if (!Array.isArray(projects)) {
        throw new HttpError(502, 'Fetching projects returned an unexpected format');
      }
      const existingProject = (projects as Array<Record<string, unknown>>).find(
        (p) => p.name === 'wtt-organizer',
      );

      if (existingProject && typeof existingProject.id === 'string' && existingProject.id.trim().length > 0) {
        projectRef = existingProject.id.trim();
        const existingStatus = String(existingProject.status ?? '').toUpperCase();
        // Poll if the project is still booting, but never wait on PAUSED/INACTIVE.
        shouldPollHealth = existingStatus === 'COMING_UP' || existingStatus === 'RESTORING';
      } else {
        shouldPollHealth = true;
        const dbPass = generateDbPassword();
        secretsToRedact.push(dbPass);
        const createProjResp = await fetchFn(`${apiBase}/projects`, {
          method: 'POST',
          headers: authHeadersInit,
          body: JSON.stringify({
            name: 'wtt-organizer',
            organization_id: orgId,
            plan: 'free',
            region: 'us-east-1',
            db_pass: dbPass,
          }),
        });
        const createdProj = await readJsonOrThrow<Record<string, unknown>>(
          createProjResp,
          'Creating project',
          secretsToRedact,
        );
        projectRef = typeof createdProj.id === 'string' ? createdProj.id.trim() : '';
        if (!projectRef) {
          throw new HttpError(502, 'Project creation did not return a project ref');
        }
      }
    }

    const authHeaders = {
      Authorization: `Bearer ${accessToken}`,
      'Content-Type': 'application/json',
    };
    const encodedProjectRef = encodeURIComponent(projectRef);

    // 4. Short initial burst poll for newly created or still-starting databases.
    // If still booting after the burst, return 202 with an encrypted resume_token so the
    // browser can continue polling across multiple short requests without hitting timeouts.
    if (shouldPollHealth) {
      let healthy = false;
      const deadline = now() + maxPollDurationMs;
      for (let attempt = 0; attempt < maxPollAttempts; attempt++) {
        if (now() >= deadline) {
          break;
        }
        const statusResp = await fetchFn(`${apiBase}/projects/${encodedProjectRef}`, {
          headers: { Authorization: `Bearer ${accessToken}` },
        });
        if (statusResp.ok) {
          try {
            const statusData = await statusResp.json() as Record<string, unknown>;
            const currentStatus = String(statusData?.status ?? '').toUpperCase();
            if (currentStatus === 'ACTIVE_HEALTHY') {
              healthy = true;
              break;
            }
            if (TERMINAL_PROJECT_STATUSES.has(currentStatus)) {
              throw new HttpError(
                502,
                `Supabase project entered unexpected status: ${currentStatus}. Check your Supabase dashboard and try again.`,
              );
            }
          } catch (err) {
            if (err instanceof HttpError) throw err;
            // Transient malformed status payload; keep polling until deadline.
          }
        } else if (statusResp.status === 401 || statusResp.status === 403) {
          const errText = await statusResp.text();
          const detail = sanitizeUpstreamMessage(
            extractErrorMessage(errText, 'Checking project status failed'),
            secretsToRedact,
          );
          throw new HttpError(statusResp.status, `Checking project status failed (${statusResp.status}): ${detail}`);
        } else {
          await statusResp.body?.cancel();
        }
        if (attempt < maxPollAttempts - 1 && now() < deadline) {
          await sleep(pollIntervalMs);
        }
      }
      if (!healthy) {
        activeResumeToken = await sealResumeToken(
          {
            access_token: accessToken,
            project_ref: projectRef,
            exp: now() + RESUME_TOKEN_TTL_MS,
          },
          clientSecret,
          origin,
        );
        return jsonResponse(
          {
            status: 'provisioning',
            project_ref: projectRef,
            resume_token: activeResumeToken,
            message: 'Initializing your personal Supabase database...',
          },
          202,
          origin,
        );
      }
    }

    // 5. Run idempotent schema migration (with 1 retry on transient 5xx).
    let migrationResp = await fetchFn(`${apiBase}/projects/${encodedProjectRef}/database/query`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({ query: MIGRATION_SQL }),
    });
    if (migrationResp.status >= 500) {
      await migrationResp.text();
      await sleep(Math.min(pollIntervalMs, 1500));
      migrationResp = await fetchFn(`${apiBase}/projects/${encodedProjectRef}/database/query`, {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({ query: MIGRATION_SQL }),
      });
    }
    if (!migrationResp.ok) {
      const migText = await migrationResp.text();
      const detail = sanitizeUpstreamMessage(
        extractErrorMessage(migText, 'Database migration failed'),
        secretsToRedact,
      );
      throw new HttpError(
        migrationResp.status,
        `Database migration failed (${migrationResp.status}): ${detail}`,
      );
    }
    await migrationResp.text();

    // 6. Retrieve anon API key and return only public client config.
    const keysResp = await fetchFn(`${apiBase}/projects/${encodedProjectRef}/api-keys`, {
      headers: { Authorization: `Bearer ${accessToken}` },
    });
    const keys = await readJsonOrThrow<unknown>(
      keysResp,
      'Fetching project API keys',
      secretsToRedact,
    );
    if (!Array.isArray(keys)) {
      throw new HttpError(502, 'Fetching project API keys returned an unexpected format');
    }
    const anonKeyEntry = (keys as Array<Record<string, unknown>>).find((k) => {
      const name = String(k.name ?? '').toLowerCase();
      const tags = k.tags;
      const tagList = Array.isArray(tags)
        ? tags.map((t) => String(t).toLowerCase())
        : String(tags ?? '').toLowerCase().split(/[\s,]+/).filter(Boolean);
      const isPrivileged =
        name === 'service_role' ||
        name === 'secret' ||
        tagList.includes('service_role') ||
        tagList.includes('secret');
      if (isPrivileged) {
        return false;
      }
      return name === 'anon' || tagList.includes('anon');
    });

    const anonKey = anonKeyEntry && typeof anonKeyEntry.api_key === 'string'
      ? anonKeyEntry.api_key
      : '';
    if (!anonKey) {
      throw new HttpError(502, 'Could not find anon API key for project');
    }

    return jsonResponse(
      {
        url: `https://${projectRef}.supabase.co`,
        anon_key: anonKey,
        project_ref: projectRef,
      },
      200,
      origin,
    );
  } catch (err) {
    if (err instanceof HttpError) {
      return jsonResponse({ error: err.message }, err.status, origin);
    }
    const rawMsg = err instanceof Error ? err.message : String(err);
    const message = sanitizeUpstreamMessage(rawMsg, secretsToRedact);
    return jsonResponse({ error: message }, 502, origin);
  }
}

if (import.meta.main) {
  Deno.serve((req) => handleRequest(req));
}
