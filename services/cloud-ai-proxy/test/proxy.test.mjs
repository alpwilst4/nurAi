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

test('POST /v1/generate routes instant/medium/high via Gemini API, omits thinking on instant, skips thought parts, and falls back on high 429', async () => {
  const seenCalls = [];
  let forceHigh429 = false;
  const fakeFetch = async (url, init) => {
    seenCalls.push({
      url,
      body: JSON.parse(init.body),
      apiKey: init.headers['x-goog-api-key'],
    });
    if (forceHigh429 && url.includes('gemini-3-flash-preview')) {
      forceHigh429 = false;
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

      // High HTTP 429 triggers automatic fallback to gemini-3.5-flash-lite (thinkingBudget=1536)
      forceHigh429 = true;
      const fallbackResp = await fetch(`${baseUrl}/v1/generate`, {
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
      assert.equal(fallbackResp.status, 200);
    },
  );

  assert.equal(seenCalls.length, 5);
  assert.match(seenCalls[0].url, /gemini-3\.5-flash-lite:generateContent$/);
  assert.equal(seenCalls[0].body.generationConfig.thinkingConfig, undefined);
  assert.equal(seenCalls[0].body.generationConfig.maxOutputTokens, 256);
  assert.equal(seenCalls[0].apiKey, 'AIza-server-only');

  assert.match(seenCalls[1].url, /gemini-3\.5-flash-lite:generateContent$/);
  assert.equal(seenCalls[1].body.generationConfig.thinkingConfig.thinkingBudget, 512);
  assert.equal(seenCalls[1].body.generationConfig.maxOutputTokens, 768);

  assert.match(seenCalls[2].url, /gemini-3-flash-preview:generateContent$/);
  assert.equal(seenCalls[2].body.generationConfig.thinkingConfig.thinkingBudget, 512);
  assert.equal(seenCalls[2].body.generationConfig.maxOutputTokens, 768);

  assert.match(seenCalls[3].url, /gemini-3-flash-preview:generateContent$/);
  assert.match(seenCalls[4].url, /gemini-3\.5-flash-lite:generateContent$/);
  assert.equal(seenCalls[4].body.generationConfig.thinkingConfig.thinkingBudget, 1536);
  assert.equal(seenCalls[4].body.generationConfig.maxOutputTokens, 1792);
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
