import assert from 'node:assert/strict';
import test from 'node:test';

import { createProxyServer } from '../src/proxy.mjs';

async function withServer(options, fn) {
  const server = createProxyServer(options);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;
  try {
    await fn(baseUrl);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

test('GET /health reports healthy status, provider, and supported tiers', async () => {
  await withServer(
    { geminiApiKey: 'AIza-test-key', vertexLocation: 'global' },
    async (baseUrl) => {
      const resp = await fetch(`${baseUrl}/health`);
      assert.equal(resp.status, 200);
      const data = await resp.json();
      assert.equal(data.ok, true);
      assert.equal(data.service, 'nurai-ai-proxy');
      assert.equal(data.provider, 'gemini-api');
      assert.deepEqual(data.tiers, ['instant', 'medium', 'high']);
    },
  );
});

test('POST /v1/generate routes instant/medium/high via Gemini API, uses thinkingLevel, skips thought parts, and runs multi-hop fallbacks', async () => {
  const seenCalls = [];
  let forceHighMultiHop = false;
  let forceMedium429 = false;
  const fakeFetch = async (url, init) => {
    seenCalls.push({
      url,
      body: JSON.parse(init.body),
      apiKey: init.headers['x-goog-api-key'],
      hasSignal: Boolean(init.signal),
    });
    if (forceHighMultiHop) {
      if (url.includes('gemini-4-hydrogen')) {
        return new Response('overloaded', { status: 503 });
      }
      if (url.includes('gemini-4-helium')) {
        throw new Error('upstream_timeout_10000ms');
      }
      forceHighMultiHop = false;
    }
    if (forceMedium429 && url.includes('gemini-4-hydrogen')) {
      forceMedium429 = false;
      return new Response('quota exceeded', { status: 429 });
    }
    return new Response(
      JSON.stringify({
        candidates: [
          {
            content: {
              parts: [
                { thought: true, text: 'internal reasoning scratchpad' },
                { text: '{"reply":"selam"}' },
              ],
            },
          },
        ],
      }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    );
  };

  await withServer(
    {
      geminiApiKey: 'AIza-server-only',
      proxyAppToken: 'secret-app-token',
      fetchImpl: fakeFetch,
    },
    async (baseUrl) => {
      for (const tier of ['instant', 'medium', 'high']) {
        const resp = await fetch(`${baseUrl}/v1/generate`, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-nurai-app-token': 'secret-app-token',
            'x-nurai-device-id': 'dev-test-001',
          },
          body: JSON.stringify({
            tier,
            systemInstruction: 'sys',
            promptPayload: 'hello',
            maxOutputTokens: 256,
            temperature: 0.3,
          }),
        });
        assert.equal(resp.status, 200);
        const data = await resp.json();
        assert.equal(data.text, '{"reply":"selam"}');
        assert.equal(data.tier, tier);
        assert.equal(data.model, undefined);
      }

      // High: gemini-4-hydrogen (503) -> gemini-4-helium (timeout) -> gemini-3-flash-preview (200)
      forceHighMultiHop = true;
      const highFallbackResp = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'secret-app-token',
          'x-nurai-device-id': 'dev-test-002',
        },
        body: JSON.stringify({
          tier: 'high',
          systemInstruction: 'sys',
          promptPayload: 'hello',
          maxOutputTokens: 256,
        }),
      });
      assert.equal(highFallbackResp.status, 200);

      // Medium: gemini-4-hydrogen (429) -> gemini-3-flash-preview (low, 200)
      forceMedium429 = true;
      const medFallbackResp = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'secret-app-token',
          'x-nurai-device-id': 'dev-test-003',
        },
        body: JSON.stringify({
          tier: 'medium',
          systemInstruction: 'sys',
          promptPayload: 'hello',
          maxOutputTokens: 256,
        }),
      });
      assert.equal(medFallbackResp.status, 200);
    },
  );

  assert.equal(seenCalls.length, 8);
  assert.equal(seenCalls.every((c) => c.hasSignal), true);

  // instant -> gemini-3.5-flash-lite (no thinkingConfig)
  assert.match(seenCalls[0].url, /gemini-3\.5-flash-lite:generateContent$/);
  assert.equal(seenCalls[0].body.generationConfig.thinkingConfig, undefined);
  assert.equal(seenCalls[0].body.generationConfig.maxOutputTokens, 256);
  assert.equal(seenCalls[0].apiKey, 'AIza-server-only');

  // medium -> gemini-4-hydrogen (low, +512 headroom)
  assert.match(seenCalls[1].url, /gemini-4-hydrogen:generateContent$/);
  assert.equal(seenCalls[1].body.generationConfig.thinkingConfig.thinkingLevel, 'low');
  assert.equal(seenCalls[1].body.generationConfig.maxOutputTokens, 768);

  // high -> gemini-4-hydrogen (medium, +1536 headroom)
  assert.match(seenCalls[2].url, /gemini-4-hydrogen:generateContent$/);
  assert.equal(seenCalls[2].body.generationConfig.thinkingConfig.thinkingLevel, 'medium');
  assert.equal(seenCalls[2].body.generationConfig.maxOutputTokens, 1792);

  // high multi-hop: hydrogen -> helium -> 3-flash-preview (medium)
  assert.match(seenCalls[3].url, /gemini-4-hydrogen:generateContent$/);
  assert.match(seenCalls[4].url, /gemini-4-helium:generateContent$/);
  assert.equal(seenCalls[4].body.generationConfig.thinkingConfig.thinkingLevel, 'low');
  assert.match(seenCalls[5].url, /gemini-3-flash-preview:generateContent$/);
  assert.equal(seenCalls[5].body.generationConfig.thinkingConfig.thinkingLevel, 'medium');
  assert.equal(seenCalls[5].body.generationConfig.maxOutputTokens, 1280);

  // medium fallback: hydrogen (429) -> 3-flash-preview (low)
  assert.match(seenCalls[6].url, /gemini-4-hydrogen:generateContent$/);
  assert.match(seenCalls[7].url, /gemini-3-flash-preview:generateContent$/);
  assert.equal(seenCalls[7].body.generationConfig.thinkingConfig.thinkingLevel, 'low');
  assert.equal(seenCalls[7].body.generationConfig.maxOutputTokens, 768);
});

test('enforces app token auth (401), rate limits (429), body cap (413), and upstream errors (502)', async () => {
  let fakeStatus = 200;
  const fakeFetch = async () =>
    fakeStatus === 200
      ? new Response(
          JSON.stringify({
            candidates: [{ content: { parts: [{ text: '{"ok":true}' }] } }],
          }),
          { status: 200 },
        )
      : new Response('boom', { status: fakeStatus });

  await withServer(
    {
      geminiApiKey: 'AIza-server-only',
      proxyAppToken: 'valid-token',
      burstPerMinute: 2,
      dailyLimitPerClient: 3,
      fetchImpl: fakeFetch,
    },
    async (baseUrl) => {
      const unauth = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(unauth.status, 401);

      for (let i = 0; i < 2; i++) {
        const ok = await fetch(`${baseUrl}/v1/generate`, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-nurai-app-token': 'valid-token',
            'x-nurai-device-id': 'dev-limit-1',
          },
          body: JSON.stringify({ promptPayload: 'hi' }),
        });
        assert.equal(ok.status, 200);
      }

      const throttled = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'valid-token',
          'x-nurai-device-id': 'dev-limit-1',
        },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(throttled.status, 429);

      const huge = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'valid-token',
          'x-nurai-device-id': 'dev-huge-1',
        },
        body: JSON.stringify({ promptPayload: 'x'.repeat(70 * 1024) }),
      });
      assert.equal(huge.status, 413);

      fakeStatus = 500;
      const bad = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'valid-token',
          'x-nurai-device-id': 'dev-err-1',
        },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(bad.status, 502);
    },
  );
});
