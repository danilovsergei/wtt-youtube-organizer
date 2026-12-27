import assert from 'node:assert/strict';
import { handleRequest, type HandlerDeps } from './index.ts';

const ALLOWED_GH_ORIGIN = 'https://danilovsergei.github.io';
const ALLOWED_LOCAL_ORIGIN = 'http://localhost:8088';
const ALLOWED_LOOPBACK_ORIGIN = 'http://127.0.0.1:8088';
const DISALLOWED_ORIGIN = 'https://evil.example';
const VALID_REDIRECT_URI = 'https://danilovsergei.github.io/wtt-youtube-organizer/';

function makeEnv(overrides: Record<string, string | undefined> = {}): (key: string) => string | undefined {
  const values: Record<string, string | undefined> = {
    WTT_OAUTH_CLIENT_ID: 'client-id-123',
    WTT_OAUTH_CLIENT_SECRET: 'super-secret-xyz',
    ...overrides,
  };
  return (key: string) => values[key];
}

function makePostRequest(
  body: unknown,
  origin: string | null = ALLOWED_GH_ORIGIN,
  method = 'POST',
): Request {
  const headers = new Headers({ 'Content-Type': 'application/json' });
  if (origin !== null) {
    headers.set('Origin', origin);
  }
  return new Request('https://example.supabase.co/functions/v1/supabase-oauth-provision', {
    method,
    headers,
    body: method === 'GET' || method === 'OPTIONS' ? undefined : JSON.stringify(body),
  });
}

function jsonResponse(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

Deno.test('OPTIONS preflight allows GitHub Pages, localhost, and 127.0.0.1 origins', async () => {
  for (const origin of [ALLOWED_GH_ORIGIN, ALLOWED_LOCAL_ORIGIN, ALLOWED_LOOPBACK_ORIGIN]) {
    const req = new Request('https://example.supabase.co/functions/v1/supabase-oauth-provision', {
      method: 'OPTIONS',
      headers: { Origin: origin },
    });
    const res = await handleRequest(req, { getEnv: makeEnv() });
    assert.equal(res.status, 204);
    assert.equal(res.headers.get('Access-Control-Allow-Origin'), origin);
    assert.equal(res.headers.get('Vary'), 'Origin');
    assert.equal(res.headers.get('Access-Control-Allow-Methods'), 'POST, OPTIONS');
    assert.equal(
      res.headers.get('Access-Control-Allow-Headers'),
      'authorization, apikey, content-type, x-client-info',
    );
  }
});

Deno.test('OPTIONS and POST from disallowed origin return 403 without ACAO header', async () => {
  const optionsReq = new Request('https://example.supabase.co/functions/v1/supabase-oauth-provision', {
    method: 'OPTIONS',
    headers: { Origin: DISALLOWED_ORIGIN },
  });
  const optionsRes = await handleRequest(optionsReq, { getEnv: makeEnv() });
  assert.equal(optionsRes.status, 403);
  assert.equal(optionsRes.headers.get('Access-Control-Allow-Origin'), null);

  const postRes = await handleRequest(
    makePostRequest({ code: 'abc', redirect_uri: VALID_REDIRECT_URI }, DISALLOWED_ORIGIN),
    { getEnv: makeEnv() },
  );
  assert.equal(postRes.status, 403);
  assert.equal(postRes.headers.get('Access-Control-Allow-Origin'), null);
});

Deno.test('rejects non-POST methods with 405', async () => {
  const res = await handleRequest(
    makePostRequest(undefined, ALLOWED_GH_ORIGIN, 'GET'),
    { getEnv: makeEnv() },
  );
  assert.equal(res.status, 405);
  assert.equal(res.headers.get('Access-Control-Allow-Origin'), ALLOWED_GH_ORIGIN);
});

Deno.test('rejects invalid JSON, missing code, and disallowed redirect_uri with 400', async () => {
  const badJsonReq = new Request('https://example.supabase.co/functions/v1/supabase-oauth-provision', {
    method: 'POST',
    headers: {
      Origin: ALLOWED_GH_ORIGIN,
      'Content-Type': 'application/json',
    },
    body: '{not-json',
  });
  assert.equal((await handleRequest(badJsonReq, { getEnv: makeEnv() })).status, 400);

  const missingCodeRes = await handleRequest(
    makePostRequest({ redirect_uri: VALID_REDIRECT_URI }),
    { getEnv: makeEnv() },
  );
  assert.equal(missingCodeRes.status, 400);

  const badRedirectRes = await handleRequest(
    makePostRequest({ code: 'abc', redirect_uri: 'https://evil.example/cb' }),
    { getEnv: makeEnv() },
  );
  assert.equal(badRedirectRes.status, 400);
});

Deno.test('returns 500 when WTT_OAUTH_CLIENT_SECRET is missing', async () => {
  const res = await handleRequest(
    makePostRequest({ code: 'abc', redirect_uri: VALID_REDIRECT_URI }),
    { getEnv: makeEnv({ WTT_OAUTH_CLIENT_SECRET: '' }) },
  );
  assert.equal(res.status, 500);
  const body = await res.json();
  assert.match(String(body.error), /WTT_OAUTH_CLIENT_SECRET/);
});

Deno.test('propagates OAuth token exchange failure without leaking secret or access token', async () => {
  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    fetch: async (input) => {
      const url = String(input);
      if (url === 'https://mock.api/v1/oauth/token') {
        return jsonResponse({ error: 'invalid_grant', error_description: 'Code expired' }, 400);
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  };

  const res = await handleRequest(
    makePostRequest({ code: 'expired-code', redirect_uri: VALID_REDIRECT_URI }),
    deps,
  );
  assert.equal(res.status, 400);
  const raw = await res.text();
  assert.match(raw, /Code expired|invalid_grant/);
  assert.equal(raw.includes('super-secret-xyz'), false);
  assert.equal(raw.includes('access_token'), false);
});

Deno.test('existing wtt-organizer project skips creation wait and returns only url, anon_key, project_ref', async () => {
  const calls: string[] = [];
  let tokenRequestBody = '';

  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    fetch: async (input, init) => {
      const url = String(input);
      const method = init?.method ?? 'GET';
      calls.push(`${method} ${url}`);

      if (method === 'POST' && url === 'https://mock.api/v1/oauth/token') {
        tokenRequestBody = String(init?.body ?? '');
        return jsonResponse({ access_token: 'sba_secret_token_never_return' });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/organizations') {
        return jsonResponse([
          { id: 'org_1', name: 'Personal' },
          { id: 'org_wtt', name: 'WTT Organizer' },
        ]);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects') {
        return jsonResponse([
          { id: 'proj_existing', name: 'wtt-organizer', status: 'ACTIVE_HEALTHY' },
        ]);
      }
      if (method === 'POST' && url === 'https://mock.api/v1/projects/proj_existing/database/query') {
        return jsonResponse({ result: [] });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects/proj_existing/api-keys') {
        return jsonResponse([
          { name: 'service_role', api_key: 'sr_do_not_pick' },
          { name: 'anon', api_key: 'anon_existing_123' },
        ]);
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`);
    },
  };

  const res = await handleRequest(
    makePostRequest({ code: 'auth-code-1', redirect_uri: VALID_REDIRECT_URI }),
    deps,
  );

  assert.equal(res.status, 200);
  assert.equal(res.headers.get('Access-Control-Allow-Origin'), ALLOWED_GH_ORIGIN);
  assert.match(tokenRequestBody, /grant_type=authorization_code/);
  assert.match(tokenRequestBody, /code=auth-code-1/);
  assert.match(tokenRequestBody, /client_id=client-id-123/);
  assert.match(tokenRequestBody, /client_secret=super-secret-xyz/);

  const raw = await res.text();
  assert.equal(raw.includes('sba_secret_token_never_return'), false);
  assert.equal(raw.includes('super-secret-xyz'), false);

  const data = JSON.parse(raw);
  assert.deepEqual(data, {
    url: 'https://proj_existing.supabase.co',
    anon_key: 'anon_existing_123',
    project_ref: 'proj_existing',
  });
  assert.equal(calls.some((c) => c === 'GET https://mock.api/v1/projects/proj_existing'), false);
  assert.equal(calls.some((c) => c === 'POST https://mock.api/v1/projects'), false);
});

Deno.test('new project flow creates org, polls health, retries 502 migration', async () => {
  let statusChecks = 0;
  let migrationAttempts = 0;
  const captured: { createdProjectBody: Record<string, unknown> | null } = {
    createdProjectBody: null,
  };
  let sleepCalls = 0;

  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    maxPollAttempts: 5,
    pollIntervalMs: 10,
    sleep: async () => {
      sleepCalls++;
    },
    fetch: async (input, init) => {
      const url = String(input);
      const method = init?.method ?? 'GET';

      if (method === 'POST' && url === 'https://mock.api/v1/oauth/token') {
        return jsonResponse({ access_token: 'tok_new_proj' });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/organizations') {
        return jsonResponse([]);
      }
      if (method === 'POST' && url === 'https://mock.api/v1/organizations') {
        return jsonResponse({ id: 'org_created', name: 'WTT Organizer' }, 201);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects') {
        return jsonResponse([]);
      }
      if (method === 'POST' && url === 'https://mock.api/v1/projects') {
        captured.createdProjectBody = JSON.parse(String(init?.body ?? '{}'));
        return jsonResponse({ id: 'proj_new_42', name: 'wtt-organizer', status: 'COMING_UP' }, 201);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects/proj_new_42') {
        statusChecks++;
        return jsonResponse({ status: statusChecks < 2 ? 'COMING_UP' : 'ACTIVE_HEALTHY' });
      }
      if (method === 'POST' && url === 'https://mock.api/v1/projects/proj_new_42/database/query') {
        migrationAttempts++;
        if (migrationAttempts === 1) {
          return jsonResponse({ message: 'Bad Gateway' }, 502);
        }
        return jsonResponse({ result: [] });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects/proj_new_42/api-keys') {
        return jsonResponse([{ tags: ['anon'], api_key: 'anon_new_42' }]);
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`);
    },
  };

  const res = await handleRequest(
    makePostRequest({ code: 'new-code', redirect_uri: 'http://localhost:8088/' }, ALLOWED_LOCAL_ORIGIN),
    deps,
  );

  assert.equal(res.status, 200);
  const data = await res.json();
  assert.deepEqual(data, {
    url: 'https://proj_new_42.supabase.co',
    anon_key: 'anon_new_42',
    project_ref: 'proj_new_42',
  });
  assert.equal(captured.createdProjectBody?.name, 'wtt-organizer');
  assert.equal(captured.createdProjectBody?.organization_id, 'org_created');
  assert.equal(captured.createdProjectBody?.plan, 'free');
  assert.equal(typeof captured.createdProjectBody?.db_pass, 'string');
  assert.equal((captured.createdProjectBody?.db_pass as string).length, 20);
  assert.equal(statusChecks, 2);
  assert.equal(migrationAttempts, 2);
  assert.ok(sleepCalls >= 2);
});

Deno.test('returns 202 with encrypted resume_token when initial poll burst does not finish', async () => {
  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    maxPollAttempts: 2,
    pollIntervalMs: 1,
    sleep: async () => {},
    fetch: async (input, init) => {
      const url = String(input);
      const method = init?.method ?? 'GET';

      if (method === 'POST' && url === 'https://mock.api/v1/oauth/token') {
        return jsonResponse({ access_token: 'tok_sealed_secret_value' });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/organizations') {
        return jsonResponse([{ id: 'org_1', name: 'WTT Organizer' }]);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects') {
        return jsonResponse([]);
      }
      if (method === 'POST' && url === 'https://mock.api/v1/projects') {
        return jsonResponse({ id: 'proj_slow', name: 'wtt-organizer' }, 201);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects/proj_slow') {
        return jsonResponse({ status: 'COMING_UP' });
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`);
    },
  };

  const res = await handleRequest(
    makePostRequest({ code: 'slow-code', redirect_uri: VALID_REDIRECT_URI }),
    deps,
  );
  assert.equal(res.status, 202);
  const raw = await res.text();
  assert.equal(raw.includes('tok_sealed_secret_value'), false);
  const body = JSON.parse(raw);
  assert.equal(body.status, 'provisioning');
  assert.equal(body.project_ref, 'proj_slow');
  assert.equal(typeof body.resume_token, 'string');
  assert.ok(body.resume_token.length > 40);
});

Deno.test('returns 502 and never leaks service_role when no anon key exists', async () => {
  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    fetch: async (input, init) => {
      const url = String(input);
      const method = init?.method ?? 'GET';
      if (method === 'POST' && url === 'https://mock.api/v1/oauth/token') {
        return jsonResponse({ access_token: 'tok_keys_test' });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/organizations') {
        return jsonResponse([{ id: 'org_1', name: 'WTT Organizer' }]);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects') {
        return jsonResponse([{ id: 'proj_1', name: 'wtt-organizer' }]);
      }
      if (method === 'POST' && url === 'https://mock.api/v1/projects/proj_1/database/query') {
        return jsonResponse({ result: [] });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects/proj_1/api-keys') {
        return jsonResponse([
          { name: 'service_role', api_key: 'sr_must_never_leak' },
          { tags: ['secret'], api_key: 'sec_must_never_leak' },
        ]);
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`);
    },
  };

  const res = await handleRequest(
    makePostRequest({ code: 'auth-code', redirect_uri: VALID_REDIRECT_URI }),
    deps,
  );
  assert.equal(res.status, 502);
  const raw = await res.text();
  assert.equal(raw.includes('sr_must_never_leak'), false);
  assert.equal(raw.includes('sec_must_never_leak'), false);
});

Deno.test('redacts generated db_pass when echoed in project creation error', async () => {
  const captured: { dbPass: string } = { dbPass: '' };
  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    fetch: async (input, init) => {
      const url = String(input);
      const method = init?.method ?? 'GET';
      if (method === 'POST' && url === 'https://mock.api/v1/oauth/token') {
        return jsonResponse({ access_token: 'tok_redact' });
      }
      if (method === 'GET' && url === 'https://mock.api/v1/organizations') {
        return jsonResponse([{ id: 'org_1', name: 'WTT Organizer' }]);
      }
      if (method === 'GET' && url === 'https://mock.api/v1/projects') {
        return jsonResponse([]);
      }
      if (method === 'POST' && url === 'https://mock.api/v1/projects') {
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>;
        captured.dbPass = String(body.db_pass ?? '');
        return jsonResponse({ message: `Rejected db_pass=${captured.dbPass}` }, 400);
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`);
    },
  };

  const res = await handleRequest(
    makePostRequest({ code: 'auth-code', redirect_uri: VALID_REDIRECT_URI }),
    deps,
  );
  assert.equal(res.status, 400);
  const raw = await res.text();
  assert.ok(captured.dbPass.length === 20);
  assert.equal(raw.includes(captured.dbPass), false);
  assert.match(raw, /\[redacted\]/);
});

Deno.test('respects ALLOWED_ORIGINS and ALLOWED_REDIRECT_URIS env overrides', async () => {
  const customOrigin = 'https://preview.example.com';
  const customRedirect = 'https://preview.example.com/app/';
  const env = makeEnv({
    ALLOWED_ORIGINS: customOrigin,
    ALLOWED_REDIRECT_URIS: customRedirect,
  });

  const optionsRes = await handleRequest(
    new Request('https://example.supabase.co/functions/v1/supabase-oauth-provision', {
      method: 'OPTIONS',
      headers: { Origin: customOrigin },
    }),
    { getEnv: env },
  );
  assert.equal(optionsRes.status, 204);
  assert.equal(optionsRes.headers.get('Access-Control-Allow-Origin'), customOrigin);

  const postRes = await handleRequest(
    makePostRequest({ code: 'ok', redirect_uri: customRedirect }, customOrigin),
    {
      getEnv: env,
      apiBase: 'https://mock.api/v1',
      fetch: async (input, init) => {
        const url = String(input);
        if (init?.method === 'POST' && url.endsWith('/oauth/token')) {
          return jsonResponse({ access_token: 'tok_custom' });
        }
        if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
        if (url.endsWith('/projects')) return jsonResponse([{ id: 'p1', name: 'wtt-organizer' }]);
        if (url.endsWith('/database/query')) return jsonResponse({ result: [] });
        if (url.endsWith('/api-keys')) return jsonResponse([{ name: 'anon', api_key: 'anon_ok' }]);
        throw new Error(`Unexpected fetch: ${url}`);
      },
    },
  );
  assert.equal(postRes.status, 200);
});

Deno.test('rejects redirect_uri containing query, hash, or userinfo', async () => {
  for (const badUri of [
    'https://danilovsergei.github.io/wtt-youtube-organizer/?extra=1',
    'https://danilovsergei.github.io/wtt-youtube-organizer/#frag',
    'https://user:pass@danilovsergei.github.io/wtt-youtube-organizer/',
  ]) {
    const res = await handleRequest(
      makePostRequest({ code: 'abc', redirect_uri: badUri }),
      { getEnv: makeEnv() },
    );
    assert.equal(res.status, 400);
  }
});

Deno.test('health polling survives non-2xx and malformed JSON and honors duration deadline', async () => {
  let statusCall = 0;
  const depsOk: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    maxPollAttempts: 5,
    pollIntervalMs: 1,
    sleep: async () => {},
    fetch: async (input, init) => {
      const url = String(input);
      if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 't' });
      if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
      if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) return jsonResponse([]);
      if (init?.method === 'POST' && url.endsWith('/projects')) return jsonResponse({ id: 'p1' }, 201);
      if (url.endsWith('/projects/p1') && (init?.method ?? 'GET') === 'GET') {
        statusCall++;
        if (statusCall === 1) return new Response('bad', { status: 503 });
        if (statusCall === 2) return new Response('{broken', { status: 200 });
        return jsonResponse({ status: 'ACTIVE_HEALTHY' });
      }
      if (url.endsWith('/database/query')) return jsonResponse({ result: [] });
      if (url.endsWith('/api-keys')) return jsonResponse([{ name: 'anon', api_key: 'a1' }]);
      throw new Error(`Unexpected fetch: ${url}`);
    },
  };
  const okRes = await handleRequest(
    makePostRequest({ code: 'c', redirect_uri: VALID_REDIRECT_URI }),
    depsOk,
  );
  assert.equal(okRes.status, 200);
  assert.equal(statusCall, 3);

  let fakeTime = 0;
  const depsDeadline: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    maxPollAttempts: 100,
    maxPollDurationMs: 50,
    pollIntervalMs: 1,
    now: () => {
      fakeTime += 30;
      return fakeTime;
    },
    sleep: async () => {},
    fetch: async (input, init) => {
      const url = String(input);
      if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 't' });
      if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
      if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) return jsonResponse([]);
      if (init?.method === 'POST' && url.endsWith('/projects')) return jsonResponse({ id: 'p1' }, 201);
      if (url.endsWith('/projects/p1') && (init?.method ?? 'GET') === 'GET') return jsonResponse({ status: 'COMING_UP' });
      throw new Error(`Unexpected fetch: ${url}`);
    },
  };
  const timeoutRes = await handleRequest(
    makePostRequest({ code: 'c', redirect_uri: VALID_REDIRECT_URI }),
    depsDeadline,
  );
  assert.equal(timeoutRes.status, 202);
  const timeoutBody = await timeoutRes.json();
  assert.equal(timeoutBody.status, 'provisioning');
  assert.equal(typeof timeoutBody.resume_token, 'string');
});

Deno.test('202 resume_token polls until ACTIVE_HEALTHY, rejects tampered/wrong-origin/expired tokens', async () => {
  let statusChecks = 0;
  let clock = 1_000_000;
  const deps: HandlerDeps = {
    getEnv: makeEnv(),
    apiBase: 'https://mock.api/v1',
    maxPollAttempts: 1,
    pollIntervalMs: 1,
    now: () => clock,
    sleep: async () => {},
    fetch: async (input, init) => {
      const url = String(input);
      if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 'tok_resume_1' });
      if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
      if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) return jsonResponse([]);
      if (init?.method === 'POST' && url.endsWith('/projects')) return jsonResponse({ id: 'p_resume' }, 201);
      if (url.endsWith('/projects/p_resume') && (init?.method ?? 'GET') === 'GET') {
        statusChecks++;
        return jsonResponse({ status: statusChecks < 3 ? 'COMING_UP' : 'ACTIVE_HEALTHY' });
      }
      if (url.endsWith('/projects/p_resume/database/query')) return jsonResponse({ result: [] });
      if (url.endsWith('/projects/p_resume/api-keys')) return jsonResponse([{ name: 'anon', api_key: 'anon_resume_ok' }]);
      throw new Error(`Unexpected fetch: ${url}`);
    },
  };

  // Phase 1: initial request returns 202 with sealed token.
  const firstRes = await handleRequest(
    makePostRequest({ code: 'resume-code', redirect_uri: VALID_REDIRECT_URI }, ALLOWED_GH_ORIGIN),
    deps,
  );
  assert.equal(firstRes.status, 202);
  const firstBody = await firstRes.json();
  const resumeToken = String(firstBody.resume_token);

  // Tampered token -> 400.
  const tamperedRes = await handleRequest(
    makePostRequest({ resume_token: resumeToken.slice(0, -2) + 'AA' }, ALLOWED_GH_ORIGIN),
    deps,
  );
  assert.equal(tamperedRes.status, 400);

  // Wrong Origin -> 400 (AAD binding prevents cross-origin replay).
  const wrongOriginRes = await handleRequest(
    makePostRequest({ resume_token: resumeToken }, ALLOWED_LOCAL_ORIGIN),
    deps,
  );
  assert.equal(wrongOriginRes.status, 400);

  // Phase 2: still COMING_UP -> 202.
  const secondRes = await handleRequest(
    makePostRequest({ resume_token: resumeToken }, ALLOWED_GH_ORIGIN),
    deps,
  );
  assert.equal(secondRes.status, 202);

  // Phase 3: ACTIVE_HEALTHY -> runs migration & returns 200.
  const thirdRes = await handleRequest(
    makePostRequest({ resume_token: resumeToken }, ALLOWED_GH_ORIGIN),
    deps,
  );
  assert.equal(thirdRes.status, 200);
  const thirdBody = await thirdRes.json();
  assert.deepEqual(thirdBody, {
    url: 'https://p_resume.supabase.co',
    anon_key: 'anon_resume_ok',
    project_ref: 'p_resume',
  });

  // Expired token (>10m) -> 401.
  clock += 11 * 60 * 1000;
  const expiredRes = await handleRequest(
    makePostRequest({ resume_token: resumeToken }, ALLOWED_GH_ORIGIN),
    deps,
  );
  assert.equal(expiredRes.status, 401);
});

Deno.test('retry polls health when existing wtt-organizer project is COMING_UP or RESTORING', async () => {
  for (const status of ['COMING_UP', 'RESTORING']) {
    let statusCalls = 0;
    const deps: HandlerDeps = {
      getEnv: makeEnv(),
      apiBase: 'https://mock.api/v1',
      maxPollAttempts: 3,
      pollIntervalMs: 1,
      sleep: async () => {},
      fetch: async (input, init) => {
        const url = String(input);
        if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 't' });
        if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
        if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) {
          return jsonResponse([{ id: 'p_boot', name: 'wtt-organizer', status }]);
        }
        if (url.endsWith('/projects/p_boot') && (init?.method ?? 'GET') === 'GET') {
          statusCalls++;
          return jsonResponse({ status: statusCalls >= 2 ? 'ACTIVE_HEALTHY' : status });
        }
        if (url.endsWith('/database/query')) return jsonResponse({ result: [] });
        if (url.endsWith('/api-keys')) return jsonResponse([{ name: 'anon', api_key: 'anon_boot_ok' }]);
        throw new Error(`Unexpected fetch: ${url}`);
      },
    };
    const res = await handleRequest(
      makePostRequest({ code: 'retry-code', redirect_uri: VALID_REDIRECT_URI }),
      deps,
    );
    assert.equal(res.status, 200);
    assert.equal(statusCalls, 2);
  }
});

Deno.test('fails fast on terminal project status and permanent 401/403/404 status errors', async () => {
  // Terminal status on initial burst poll -> 502.
  const terminalRes = await handleRequest(
    makePostRequest({ code: 'term-code', redirect_uri: VALID_REDIRECT_URI }, ALLOWED_GH_ORIGIN),
    {
      getEnv: makeEnv(),
      apiBase: 'https://mock.api/v1',
      maxPollAttempts: 3,
      pollIntervalMs: 1,
      sleep: async () => {},
      fetch: async (input, init) => {
        const url = String(input);
        if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 't' });
        if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
        if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) return jsonResponse([]);
        if (init?.method === 'POST' && url.endsWith('/projects')) return jsonResponse({ id: 'p_term' }, 201);
        if (url.endsWith('/projects/p_term') && (init?.method ?? 'GET') === 'GET') return jsonResponse({ status: 'INIT_FAILED' });
        throw new Error(`Unexpected fetch: ${url}`);
      },
    },
  );
  assert.equal(terminalRes.status, 502);
  assert.match(await terminalRes.text(), /INIT_FAILED/);

  // Permanent 401 on initial burst poll -> 401 (does not return 202).
  const unauthBurstRes = await handleRequest(
    makePostRequest({ code: 'u-code', redirect_uri: VALID_REDIRECT_URI }, ALLOWED_GH_ORIGIN),
    {
      getEnv: makeEnv(),
      apiBase: 'https://mock.api/v1',
      maxPollAttempts: 3,
      pollIntervalMs: 1,
      sleep: async () => {},
      fetch: async (input, init) => {
        const url = String(input);
        if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 't' });
        if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
        if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) return jsonResponse([]);
        if (init?.method === 'POST' && url.endsWith('/projects')) return jsonResponse({ id: 'p_u' }, 201);
        if (url.endsWith('/projects/p_u') && (init?.method ?? 'GET') === 'GET') return jsonResponse({ message: 'Revoked' }, 401);
        throw new Error(`Unexpected fetch: ${url}`);
      },
    },
  );
  assert.equal(unauthBurstRes.status, 401);

  // Resume path: 403/404 and RESTORE_FAILED fail immediately instead of returning 202.
  const firstRes = await handleRequest(
    makePostRequest({ code: 'r-code', redirect_uri: VALID_REDIRECT_URI }, ALLOWED_GH_ORIGIN),
    {
      getEnv: makeEnv(),
      apiBase: 'https://mock.api/v1',
      maxPollAttempts: 1,
      pollIntervalMs: 1,
      sleep: async () => {},
      fetch: async (input, init) => {
        const url = String(input);
        if (init?.method === 'POST' && url.endsWith('/oauth/token')) return jsonResponse({ access_token: 't' });
        if (url.endsWith('/organizations')) return jsonResponse([{ id: 'o1', name: 'WTT Organizer' }]);
        if ((init?.method ?? 'GET') === 'GET' && url.endsWith('/projects')) return jsonResponse([]);
        if (init?.method === 'POST' && url.endsWith('/projects')) return jsonResponse({ id: 'p_res' }, 201);
        if (url.endsWith('/projects/p_res') && (init?.method ?? 'GET') === 'GET') return jsonResponse({ status: 'COMING_UP' });
        throw new Error(`Unexpected fetch: ${url}`);
      },
    },
  );
  const { resume_token } = await firstRes.json();

  for (const [statusCode, expected] of [[403, 403], [404, 404]] as const) {
    const res = await handleRequest(
      makePostRequest({ resume_token }, ALLOWED_GH_ORIGIN),
      {
        getEnv: makeEnv(),
        apiBase: 'https://mock.api/v1',
        fetch: async () => jsonResponse({ message: 'Gone' }, statusCode),
      },
    );
    assert.equal(res.status, expected);
  }

  const restoreFailedRes = await handleRequest(
    makePostRequest({ resume_token }, ALLOWED_GH_ORIGIN),
    {
      getEnv: makeEnv(),
      apiBase: 'https://mock.api/v1',
      fetch: async () => jsonResponse({ status: 'RESTORE_FAILED' }),
    },
  );
  assert.equal(restoreFailedRes.status, 502);
  assert.match(await restoreFailedRes.text(), /RESTORE_FAILED/);
});
