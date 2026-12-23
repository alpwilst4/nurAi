import assert from 'node:assert/strict';
import test from 'node:test';

import {
  DEFAULT_TTS_MODEL,
  DEFAULT_TTS_MP3_BITRATE,
  DEFAULT_TTS_STYLE,
  DEFAULT_TTS_VOICE_NAME,
  MAX_TTS_TEXT_CHARS,
  createInMemoryAudioCache,
  createProxyServer,
  createStreamingMp3Transcoder,
  prepareTtsTranscript,
  transcodeAudioToMp3,
  wrapPcm16AsWavBuffer,
} from '../src/proxy.mjs';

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
      assert.equal(data.streaming, true);
      assert.equal(data.paidVertexBlocked, true);
      assert.equal(data.guards.maxPerDay, 350);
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
      if (url.includes('gemini-4-helium')) {
        return new Response('overloaded', { status: 503 });
      }
      if (url.includes('gemini-3-flash-preview')) {
        throw new Error('upstream_timeout_10000ms');
      }
      forceHighMultiHop = false;
    }
    if (forceMedium429 && url.includes('gemini-3-flash-preview')) {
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

      // High: gemini-4-helium (503) -> gemini-3-flash-preview (timeout) -> gemini-3.5-flash-lite (200)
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

      // Medium: gemini-3-flash-preview (429) -> gemini-4-helium (minimal, 200)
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
  assert.equal(seenCalls[0].body.generationConfig.responseMimeType, 'application/json');
  assert.equal(seenCalls[0].apiKey, 'AIza-server-only');

  // medium -> gemini-3-flash-preview (thinkingLevel minimal, +0 headroom)
  assert.match(seenCalls[1].url, /gemini-3-flash-preview:generateContent$/);
  assert.equal(seenCalls[1].body.generationConfig.thinkingConfig.thinkingLevel, 'minimal');
  assert.equal(seenCalls[1].body.generationConfig.maxOutputTokens, 256);

  // high -> gemini-4-helium (thinkingLevel low, +768 headroom)
  assert.match(seenCalls[2].url, /gemini-4-helium:generateContent$/);
  assert.equal(seenCalls[2].body.generationConfig.thinkingConfig.thinkingLevel, 'low');
  assert.equal(seenCalls[2].body.generationConfig.maxOutputTokens, 1024);

  // high multi-hop: 4-helium (503) -> 3-flash-preview (timeout) -> 3.5-flash-lite (thinkingBudget 512, 200)
  assert.match(seenCalls[3].url, /gemini-4-helium:generateContent$/);
  assert.match(seenCalls[4].url, /gemini-3-flash-preview:generateContent$/);
  assert.equal(seenCalls[4].body.generationConfig.thinkingConfig.thinkingLevel, 'low');
  assert.match(seenCalls[5].url, /gemini-3\.5-flash-lite:generateContent$/);
  assert.equal(seenCalls[5].body.generationConfig.thinkingConfig.thinkingBudget, 512);
  assert.equal(seenCalls[5].body.generationConfig.maxOutputTokens, 768);

  // medium fallback: 3-flash-preview (429) -> 4-helium (thinkingLevel minimal)
  assert.match(seenCalls[6].url, /gemini-3-flash-preview:generateContent$/);
  assert.match(seenCalls[7].url, /gemini-4-helium:generateContent$/);
  assert.equal(seenCalls[7].body.generationConfig.thinkingConfig.thinkingLevel, 'minimal');
  assert.equal(seenCalls[7].body.generationConfig.maxOutputTokens, 256);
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

test('hard-blocks paid Vertex AI fallback by default without calling upstream', async () => {
  let upstreamCalls = 0;
  const fakeFetch = async () => {
    upstreamCalls++;
    return new Response('{}', { status: 200 });
  };

  await withServer(
    {
      geminiApiKey: '',
      vertexProjectId: 'reconditum-hq',
      allowPaidVertex: false,
      fetchImpl: fakeFetch,
    },
    async (baseUrl) => {
      const resp = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(resp.status, 503);
      const data = await resp.json();
      assert.equal(data.error, 'paid_vertex_blocked');
      assert.equal(upstreamCalls, 0);
    },
  );
});

test('enforces global daily requests, CPU-seconds, egress bytes, and concurrency caps', async () => {
  const okFetch = async () =>
    new Response(
      JSON.stringify({
        candidates: [{ content: { parts: [{ text: '{"ok":true}' }] } }],
      }),
      { status: 200 },
    );

  // 1. Global daily request cap across distinct devices
  let reqCalls = 0;
  await withServer(
    {
      geminiApiKey: 'AIza-server-only',
      globalMaxPerDay: 2,
      fetchImpl: async () => {
        reqCalls++;
        return okFetch();
      },
    },
    async (baseUrl) => {
      for (const dev of ['dev-a', 'dev-b']) {
        const ok = await fetch(`${baseUrl}/v1/generate`, {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-nurai-device-id': dev },
          body: JSON.stringify({ promptPayload: 'hi' }),
        });
        assert.equal(ok.status, 200);
      }
      const blocked = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-c' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(blocked.status, 429);
      assert.equal((await blocked.json()).error, 'global_daily_request_limit');
      assert.equal(reqCalls, 2);
    },
  );

  // 2. Global daily active CPU-seconds cap
  let fakeNow = Date.parse('2026-12-19T12:00:00.000Z');
  await withServer(
    {
      geminiApiKey: 'AIza-server-only',
      globalMaxActiveSecondsPerDay: 1,
      nowFn: () => fakeNow,
      fetchImpl: async () => {
        fakeNow += 1500;
        return okFetch();
      },
    },
    async (baseUrl) => {
      const first = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'cpu-1' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(first.status, 200);

      const second = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'cpu-2' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(second.status, 429);
      assert.equal((await second.json()).error, 'global_daily_cpu_limit');
    },
  );

  // 3. Global daily egress cap
  await withServer(
    {
      geminiApiKey: 'AIza-server-only',
      globalMaxEgressMbPerDay: 0.00001,
      fetchImpl: okFetch,
    },
    async (baseUrl) => {
      const first = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'eg-1' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(first.status, 200);

      const second = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'eg-2' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(second.status, 429);
      assert.equal((await second.json()).error, 'global_daily_egress_limit');
    },
  );

  // 4. Global concurrency cap
  let releaseFirst;
  let markFirstStarted;
  const firstStarted = new Promise((r) => {
    markFirstStarted = r;
  });
  const firstGate = new Promise((r) => {
    releaseFirst = r;
  });
  let inFlightCalls = 0;
  await withServer(
    {
      geminiApiKey: 'AIza-server-only',
      globalMaxConcurrent: 1,
      fetchImpl: async () => {
        inFlightCalls++;
        if (inFlightCalls === 1) {
          markFirstStarted();
          await firstGate;
        }
        return okFetch();
      },
    },
    async (baseUrl) => {
      const p1 = fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'cc-1' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      await firstStarted;

      const blocked = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'cc-2' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(blocked.status, 429);
      assert.equal((await blocked.json()).error, 'global_concurrency_limit');

      releaseFirst();
      const r1 = await p1;
      assert.equal(r1.status, 200);

      const after = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'cc-3' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(after.status, 200);
    },
  );
});

function makeSseResponse(chunks) {
  const encoder = new TextEncoder();
  const stream = new ReadableStream({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(encoder.encode(chunk));
      }
      controller.close();
    },
  });
  return new Response(stream, {
    status: 200,
    headers: { 'content-type': 'text/event-stream; charset=utf-8' },
  });
}

function parseSseFrames(rawText) {
  const events = [];
  for (const line of rawText.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed.startsWith('data:')) continue;
    const payload = trimmed.slice(5).trim();
    if (!payload) continue;
    events.push(JSON.parse(payload));
  }
  return events;
}

test('POST /v1/stream streams SSE deltas, omits responseMimeType for text format, skips thought chunks, and runs fallback before headers', async () => {
  const seenUrls = [];
  const seenBodies = [];
  let attempt = 0;

  const fakeFetch = async (url, init) => {
    seenUrls.push(url);
    seenBodies.push(JSON.parse(init.body));
    attempt++;
    // Call 1: primary high model returns 503 -> fallback #1 returns thought-only 200 -> fallback #2 streams real JSON
    if (attempt === 1) {
      return new Response('overloaded', { status: 503 });
    }
    if (attempt === 2) {
      return makeSseResponse([
        `data: ${JSON.stringify({
          candidates: [{ content: { parts: [{ thought: true, text: 'scratchpad only' }] } }],
        })}\n\n`,
      ]);
    }
    return makeSseResponse([
      `data: ${JSON.stringify({
        candidates: [{ content: { parts: [{ thought: true, text: 'hidden thinking' }] } }],
      })}\n\n`,
      `data: ${JSON.stringify({
        candidates: [{ content: { parts: [{ text: '{"reply":"Merha' }] } }],
      })}\n\n`,
      // Split across UTF-8 chunk boundary + leading space
      `data: ${JSON.stringify({
        candidates: [{ content: { parts: [{ text: 'ba güzel ' }] } }],
      })}\n\n`,
      `data: ${JSON.stringify({
        candidates: [{ content: { parts: [{ text: 'dostum","abstain":false}' }] } }],
      })}\n\n`,
    ]);
  };

  await withServer(
    {
      geminiApiKey: 'AIza-stream-test',
      proxyAppToken: 'stream-token',
      fetchImpl: fakeFetch,
    },
    async (baseUrl) => {
      const resp = await fetch(`${baseUrl}/v1/stream`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'stream-token',
          'x-nurai-device-id': 'dev-stream-1',
        },
        body: JSON.stringify({
          tier: 'high',
          responseFormat: 'text',
          systemInstruction: 'sys',
          promptPayload: 'hello',
          maxOutputTokens: 256,
        }),
      });
      assert.equal(resp.status, 200);
      assert.match(resp.headers.get('content-type') ?? '', /text\/event-stream/);
      assert.equal(resp.headers.get('content-encoding'), 'identity');
      const raw = await resp.text();
      const events = parseSseFrames(raw);
      const deltas = events.filter((e) => typeof e.delta === 'string').map((e) => e.delta);
      assert.deepEqual(deltas, [
        '{"reply":"Merha',
        'ba güzel ',
        'dostum","abstain":false}',
      ]);
      assert.equal(deltas.join(''), '{"reply":"Merhaba güzel dostum","abstain":false}');
      assert.deepEqual(events[events.length - 1], { done: true, tier: 'high' });

      const health = await (await fetch(`${baseUrl}/health`)).json();
      assert.equal(health.guards.activeConcurrent, 0);
      assert.equal(health.guards.dailyRequests, 1);
      assert.ok(health.guards.dailyEgressMb >= 0);
    },
  );

  assert.equal(seenUrls.length, 3);
  assert.match(seenUrls[0], /gemini-4-helium:streamGenerateContent\?alt=sse$/);
  assert.match(seenUrls[1], /gemini-3-flash-preview:streamGenerateContent\?alt=sse$/);
  assert.match(seenUrls[2], /gemini-3\.5-flash-lite:streamGenerateContent\?alt=sse$/);
  assert.equal(seenBodies[0].generationConfig.responseMimeType, undefined);
  assert.equal(seenBodies[2].generationConfig.responseMimeType, undefined);
});

test('POST /v1/stream enforces auth, paid_vertex_blocked, and releases concurrency lease on client abort', async () => {
  let upstreamAborted = false;
  let notifyStarted;
  const started = new Promise((r) => {
    notifyStarted = r;
  });

  const fakeFetch = async (_url, init) => {
    const stream = new ReadableStream({
      start(controller) {
        const encoder = new TextEncoder();
        controller.enqueue(
          encoder.encode(
            `data: ${JSON.stringify({
              candidates: [{ content: { parts: [{ text: '{"reply":"ilk' }] } }],
            })}\n\n`,
          ),
        );
        notifyStarted();
        init.signal?.addEventListener('abort', () => {
          upstreamAborted = true;
          try {
            controller.error(new Error('aborted'));
          } catch {
            // already closed
          }
        });
      },
    });
    return new Response(stream, {
      status: 200,
      headers: { 'content-type': 'text/event-stream' },
    });
  };

  await withServer(
    {
      geminiApiKey: '',
      vertexProjectId: 'reconditum-hq',
      allowPaidVertex: false,
      fetchImpl: fakeFetch,
    },
    async (baseUrl) => {
      const blocked = await fetch(`${baseUrl}/v1/stream`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(blocked.status, 503);
      assert.equal((await blocked.json()).error, 'paid_vertex_blocked');
    },
  );

  await withServer(
    {
      geminiApiKey: 'AIza-abort-test',
      proxyAppToken: 'tok',
      globalMaxConcurrent: 1,
      fetchImpl: fakeFetch,
    },
    async (baseUrl) => {
      const unauth = await fetch(`${baseUrl}/v1/stream`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(unauth.status, 401);

      const abortController = new AbortController();
      const streamResp = await fetch(`${baseUrl}/v1/stream`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'tok',
          'x-nurai-device-id': 'dev-abort-1',
        },
        body: JSON.stringify({ tier: 'instant', promptPayload: 'hi' }),
        signal: abortController.signal,
      });
      assert.equal(streamResp.status, 200);
      await started;
      const reader = streamResp.body.getReader();
      const firstChunk = await reader.read();
      assert.equal(firstChunk.done, false);
      abortController.abort();
      await reader.cancel().catch(() => {});

      // Wait briefly for socket close + lease cleanup
      for (let i = 0; i < 20; i++) {
        const h = await (await fetch(`${baseUrl}/health`)).json();
        if (h.guards.activeConcurrent === 0 && upstreamAborted) break;
        await new Promise((r) => setTimeout(r, 25));
      }
      const health = await (await fetch(`${baseUrl}/health`)).json();
      assert.equal(health.guards.activeConcurrent, 0);
      assert.equal(upstreamAborted, true);
    },
  );
});

test('prepareTtsTranscript strips citation tags and markdown, applies Ottoman aliases, and pauses between paragraphs', () => {
  const input =
    "## **Kardeşim** [TR-SOZ-001-P001], ye's içinde kalma!\n\n" +
    '- *Şuâlar*, *Lâhika* ve **İhlâs** risaleleri kâinat hakîkatini ve duâ âlemini anlatır [SYN-01].\n\n';
  const out = prepareTtsTranscript(input);
  assert.equal(out.includes('TR-SOZ-001-P001'), false);
  assert.equal(out.includes('SYN-01'), false);
  assert.equal(out.includes('**'), false);
  assert.equal(out.includes('##'), false);
  assert.equal(out.includes('yeis'), true);
  assert.equal(out.includes('Şualar'), true);
  assert.equal(out.includes('Lahika'), true);
  assert.equal(out.includes('İhlas'), true);
  assert.equal(out.includes('kainat'), true);
  assert.equal(out.includes('hakikatini'), true);
  assert.equal(out.includes('dua'), true);
  assert.equal(out.includes('alemini'), true);
  assert.equal(out.includes('<short pause>'), true);
  assert.equal(out.endsWith('<short pause>'), false);
});

test('POST /v1/tts validates auth/body, calls Gemini v1beta with winning #06 voice and style, and returns audio/mpeg', async () => {
  const seen = [];
  const fakeWav = wrapPcm16AsWavBuffer(Buffer.alloc(4800, 0), 24000, 1);
  const fakeFetch = async (url, init) => {
    seen.push({ url, headers: init.headers, body: JSON.parse(init.body) });
    return new Response(
      JSON.stringify({
        candidates: [
          {
            content: {
              parts: [
                {
                  inlineData: {
                    mimeType: 'audio/wav',
                    data: fakeWav.toString('base64'),
                  },
                },
              ],
            },
          },
        ],
      }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    );
  };
  const fakeTranscode = async (buf, mimeType) => {
    assert.equal(mimeType, 'audio/wav');
    assert.equal(buf.length, fakeWav.length);
    return { buffer: Buffer.from('ID3fake-mp3-bytes'), contentType: 'audio/mpeg' };
  };

  await withServer(
    {
      geminiApiKey: 'AIza-tts-key',
      proxyAppToken: 'tts-secret',
      fetchImpl: fakeFetch,
      transcodeAudio: fakeTranscode,
    },
    async (baseUrl) => {
      const health = await (await fetch(`${baseUrl}/health`)).json();
      assert.equal(health.tts.enabled, true);
      assert.equal(health.tts.provider, 'gemini-api');
      assert.equal(health.tts.voice, DEFAULT_TTS_VOICE_NAME);

      const unauth = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ text: 'Merhaba kardeşim.' }),
      });
      assert.equal(unauth.status, 401);

      const emptyResp = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'tts-secret',
        },
        body: JSON.stringify({ text: '   ' }),
      });
      assert.equal(emptyResp.status, 400);

      const tooLongResp = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'tts-secret',
        },
        body: JSON.stringify({ text: 'a'.repeat(MAX_TTS_TEXT_CHARS + 1) }),
      });
      assert.equal(tooLongResp.status, 400);

      const okResp = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'tts-secret',
          'x-nurai-device-id': 'dev-tts-1',
        },
        body: JSON.stringify({
          text: "**Kardeşim** [TR-SOZ-001-P001], ye's içinde kalma.\n\nTevekkül et.",
        }),
      });
      assert.equal(okResp.status, 200);
      assert.equal(okResp.headers.get('content-type'), 'audio/mpeg');
      assert.equal(okResp.headers.get('x-nurai-tts-voice'), 'tr-tr-storyteller-1');
      assert.equal(Buffer.from(await okResp.arrayBuffer()).toString('utf8'), 'ID3fake-mp3-bytes');

      assert.equal(seen.length, 1);
      assert.equal(
        seen[0].url,
        `https://generativelanguage.googleapis.com/v1beta/models/${DEFAULT_TTS_MODEL}:generateContent`,
      );
      assert.equal(seen[0].headers['x-goog-api-key'], 'AIza-tts-key');
      const part = seen[0].body.contents[0].parts[0];
      assert.equal(part.text, 'Kardeşim, yeis içinde kalma. <short pause> Tevekkül et.');
      assert.equal(part.speechMetadata.style, DEFAULT_TTS_STYLE);
      assert.deepEqual(seen[0].body.generationConfig.responseModalities, ['AUDIO']);
      assert.equal(
        seen[0].body.generationConfig.speechConfig.voiceConfig.prebuiltVoiceConfig.voiceName,
        'tr-tr-storyteller-1',
      );
    },
  );
});

test('POST /v1/tts supports Vertex v1beta1 via ttsUseVertex even when allowPaidVertex is false', async () => {
  const seen = [];
  const fakeFetch = async (url, init) => {
    seen.push({ url, auth: init.headers.authorization });
    return new Response(
      JSON.stringify({
        candidates: [
          {
            content: {
              parts: [
                {
                  inlineData: {
                    mimeType: 'audio/L16;rate=24000',
                    data: Buffer.alloc(1200, 0).toString('base64'),
                  },
                },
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
      geminiApiKey: '',
      vertexProjectId: 'reconditum-hq',
      vertexLocation: 'global',
      allowPaidVertex: false,
      ttsUseVertex: true,
      fetchImpl: fakeFetch,
      getAccessToken: async () => 'vertex-bearer-tok',
      transcodeAudio: async () => ({
        buffer: Buffer.from('mp3-ok'),
        contentType: 'audio/mpeg',
      }),
    },
    async (baseUrl) => {
      const resp = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ text: 'Selamünaleyküm kardeşim.' }),
      });
      assert.equal(resp.status, 200);
      assert.equal(seen[0].auth, 'Bearer vertex-bearer-tok');
      assert.equal(
        seen[0].url,
        `https://aiplatform.googleapis.com/v1beta1/projects/reconditum-hq/locations/global/publishers/google/models/${DEFAULT_TTS_MODEL}:generateContent`,
      );

      // Chat route remains blocked by paidVertexBlocked
      const chatBlocked = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ promptPayload: 'hi' }),
      });
      assert.equal(chatBlocked.status, 503);
    },
  );
});

test('POST /v1/tts enforces isolated quota limits and maps upstream errors cleanly', async () => {
  let mode = 'ok';
  const fakeFetch = async (url) => {
    if (url.includes(DEFAULT_TTS_MODEL)) {
      if (mode === '429') return new Response('rate limit', { status: 429 });
      if (mode === '500') return new Response('boom', { status: 500 });
      if (mode === 'empty') {
        return new Response(
          JSON.stringify({ candidates: [{ content: { parts: [{ text: 'oops' }] } }] }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        );
      }
      return new Response(
        JSON.stringify({
          candidates: [
            {
              content: {
                parts: [
                  {
                    inlineData: {
                      mimeType: 'audio/wav',
                      data: wrapPcm16AsWavBuffer(Buffer.alloc(400, 0)).toString('base64'),
                    },
                  },
                ],
              },
            },
          ],
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      );
    }
    return new Response(
      JSON.stringify({
        candidates: [{ content: { parts: [{ text: 'chat-ok' }] } }],
      }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    );
  };

  await withServer(
    {
      geminiApiKey: 'AIza-quota-test',
      ttsBurstPerMinute: 4,
      ttsDailyLimitPerClient: 10,
      ttsGlobalMaxPerDay: 4,
      fetchImpl: fakeFetch,
      transcodeAudio: async (buf) => ({ buffer: buf, contentType: 'audio/mpeg' }),
    },
    async (baseUrl) => {
      mode = '429';
      const r429 = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-q1' },
        body: JSON.stringify({ text: 'Deneme' }),
      });
      assert.equal(r429.status, 429);

      mode = '500';
      const r500 = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-q1' },
        body: JSON.stringify({ text: 'Deneme' }),
      });
      assert.equal(r500.status, 502);

      mode = 'empty';
      const rEmpty = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-q1' },
        body: JSON.stringify({ text: 'Deneme' }),
      });
      assert.equal(rEmpty.status, 502);

      mode = 'ok';
      const rOk = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-q1' },
        body: JSON.stringify({ text: 'Deneme' }),
      });
      assert.equal(rOk.status, 200);

      // 5th TTS request hits isolated global TTS daily cap (4)
      const rCapped = await fetch(`${baseUrl}/v1/tts`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-q2' },
        body: JSON.stringify({ text: 'Deneme' }),
      });
      assert.equal(rCapped.status, 429);
      const cappedBody = await rCapped.json();
      assert.equal(cappedBody.error, 'global_daily_request_limit');
      assert.equal(cappedBody.message.includes('Gemini'), true);

      // Chat /v1/generate remains completely unaffected
      const chatOk = await fetch(`${baseUrl}/v1/generate`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-device-id': 'dev-q2' },
        body: JSON.stringify({ promptPayload: 'Selam' }),
      });
      assert.equal(chatOk.status, 200);
    },
  );
});

test('transcodeAudioToMp3 converts a valid WAV buffer to MP3 when ffmpeg is available', async () => {
  // 0.25s silence at 24 kHz mono 16-bit PCM
  const pcm = Buffer.alloc(24000 * 2 * 0.25, 0);
  const wav = wrapPcm16AsWavBuffer(pcm, 24000, 1);
  const out = await transcodeAudioToMp3(wav, 'audio/wav');
  assert.equal(out.buffer.length > 0, true);
  assert.equal(out.contentType === 'audio/mpeg' || out.contentType === 'audio/wav', true);
  if (out.contentType === 'audio/mpeg') {
    const isId3OrFrameSync =
      out.buffer.subarray(0, 3).toString('ascii') === 'ID3' ||
      (out.buffer[0] === 0xff && (out.buffer[1] & 0xe0) === 0xe0);
    assert.equal(isId3OrFrameSync, true);
  }
});

test('createInMemoryAudioCache enforces LRU eviction and TTL expiry', () => {
  let now = 1_000_000;
  const cache = createInMemoryAudioCache({
    maxBytes: 10,
    maxEntryBytes: 10,
    ttlMs: 1_000,
    nowFn: () => now,
  });

  assert.equal(cache.set('k1', Buffer.from('12345')), true);
  assert.equal(cache.set('k2', Buffer.from('67890')), true);
  // Touch k1 so k2 becomes least-recently-used
  assert.equal(cache.get('k1')?.buffer.toString(), '12345');
  assert.equal(cache.set('k3', Buffer.from('abcde')), true);
  assert.equal(cache.get('k2'), null);
  assert.equal(cache.get('k1')?.buffer.toString(), '12345');
  assert.equal(cache.get('k3')?.buffer.toString(), 'abcde');

  // Advance beyond TTL
  now += 2_000;
  assert.equal(cache.get('k1'), null);
  assert.equal(cache.snapshot().entries, 1);
});

test('POST /v1/tts/stream pipes SSE PCM chunks to live 40k MP3 and serves 2nd identical request from RAM cache', async () => {
  let upstreamCalls = 0;
  let seenUrl = '';
  let seenTranscoderOpts = null;
  const pcmHalfSec = Buffer.alloc(24000 * 2 * 0.5, 0);
  const chunkA = pcmHalfSec.subarray(0, pcmHalfSec.length / 2);
  const chunkB = pcmHalfSec.subarray(pcmHalfSec.length / 2);

  const fakeFetch = async (url) => {
    upstreamCalls += 1;
    seenUrl = url;
    const sseBody = new ReadableStream({
      start(controller) {
        const encoder = new TextEncoder();
        const frame = (buf) =>
          `data: ${JSON.stringify({
            candidates: [
              {
                content: {
                  parts: [
                    {
                      inlineData: {
                        mimeType: 'audio/l16; rate=24000; channels=1',
                        data: buf.toString('base64'),
                      },
                    },
                  ],
                },
              },
            ],
          })}\n\n`;
        controller.enqueue(encoder.encode(frame(chunkA)));
        controller.enqueue(encoder.encode(frame(chunkB)));
        controller.enqueue(encoder.encode('data: [DONE]\n\n'));
        controller.close();
      },
    });
    return new Response(sseBody, {
      status: 200,
      headers: { 'content-type': 'text/event-stream' },
    });
  };

  // Use a deterministic streaming transcoder in CI (works whether or not ffmpeg is on PATH)
  const deterministicTranscoder = (opts) => {
    seenTranscoderOpts = opts;
    return {
      write(chunk) {
        opts.onChunk(Buffer.concat([Buffer.from('ID3'), chunk.subarray(0, 12)]));
        return true;
      },
      async end() {
        return true;
      },
      kill() {},
    };
  };

  await withServer(
    {
      geminiApiKey: 'AIza-stream-tts',
      proxyAppToken: 'stream-tok',
      fetchImpl: fakeFetch,
      createStreamingTranscoder: deterministicTranscoder,
    },
    async (baseUrl) => {
      const h0 = await (await fetch(`${baseUrl}/health`)).json();
      assert.equal(h0.tts.streaming, true);
      assert.equal(h0.tts.bitrate, DEFAULT_TTS_MP3_BITRATE);

      const r1 = await fetch(`${baseUrl}/v1/tts/stream`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'stream-tok',
          'x-nurai-device-id': 'dev-stream-1',
        },
        body: JSON.stringify({ text: 'Kardeşim, tevekkül kalbe sekinet verir.' }),
      });
      assert.equal(r1.status, 200);
      assert.equal(r1.headers.get('content-type'), 'audio/mpeg');
      assert.equal(r1.headers.get('x-nurai-tts-cache'), 'miss');
      assert.equal(r1.headers.get('x-nurai-tts-voice'), DEFAULT_TTS_VOICE_NAME);
      const bytes1 = Buffer.from(await r1.arrayBuffer());
      assert.equal(bytes1.length, 30);
      assert.equal(seenTranscoderOpts?.bitrate, DEFAULT_TTS_MP3_BITRATE);
      assert.equal(seenTranscoderOpts?.sampleRate, 24000);
      assert.equal(seenTranscoderOpts?.inputIsWav, false);
      assert.equal(
        seenUrl,
        `https://generativelanguage.googleapis.com/v1beta/models/${DEFAULT_TTS_MODEL}:streamGenerateContent?alt=sse`,
      );
      assert.equal(upstreamCalls, 1);

      // 2nd identical request hits server RAM cache with 0 additional upstream calls
      const r2 = await fetch(`${baseUrl}/v1/tts/stream`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'stream-tok',
          'x-nurai-device-id': 'dev-stream-2',
        },
        body: JSON.stringify({ text: 'Kardeşim, tevekkül kalbe sekinet verir.' }),
      });
      assert.equal(r2.status, 200);
      assert.equal(r2.headers.get('x-nurai-tts-cache'), 'hit');
      const bytes2 = Buffer.from(await r2.arrayBuffer());
      assert.deepEqual(bytes2, bytes1);
      assert.equal(upstreamCalls, 1);

      const h1 = await (await fetch(`${baseUrl}/health`)).json();
      assert.equal(h1.tts.cache.hits, 1);
      assert.equal(h1.tts.cache.entries, 1);
    },
  );

  // Verify missing ffmpeg binary yields HTTP 502 JSON instead of an empty 200 OK stream.
  await withServer(
    {
      geminiApiKey: 'AIza-stream-tts',
      proxyAppToken: 'stream-tok',
      fetchImpl: fakeFetch,
      createStreamingTranscoder: (opts) =>
        createStreamingMp3Transcoder({ ...opts, ffmpegBin: 'nonexistent-ffmpeg-binary-test' }),
    },
    async (baseUrl) => {
      const rFail = await fetch(`${baseUrl}/v1/tts/stream`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'stream-tok',
          'x-nurai-device-id': 'dev-stream-fail',
        },
        body: JSON.stringify({ text: 'Eksik ffmpeg testi.' }),
      });
      assert.equal(rFail.status, 502);
      const errJson = await rFail.json();
      assert.equal(errJson.error, 'tts_transcoder_unavailable');
    },
  );
});

test('createStreamingMp3Transcoder emits live 40k MP3 chunks when ffmpeg is available', async () => {
  const chunks = [];
  const transcoder = createStreamingMp3Transcoder({
    inputIsWav: false,
    sampleRate: 24000,
    bitrate: DEFAULT_TTS_MP3_BITRATE,
    onChunk: (c) => chunks.push(c),
  });
  transcoder.write(Buffer.alloc(24000 * 2 * 0.25, 0));
  const ok = await transcoder.end();
  if (ok) {
    const out = Buffer.concat(chunks);
    assert.equal(out.length > 0, true);
    const isId3OrFrameSync =
      out.subarray(0, 3).toString('ascii') === 'ID3' || (out[0] === 0xff && (out[1] & 0xe0) === 0xe0);
    assert.equal(isId3OrFrameSync, true);
  }
});

test('POST /v1/tts/stream aborts upstream, kills transcoder, skips RAM cache on early client disconnect, and maps pre-header errors', async () => {
  let upstreamAborted = false;
  let transcoderKilled = false;
  let startedResolve;
  const started = new Promise((r) => {
    startedResolve = r;
  });
  let mode = 'stream';

  const fakeFetch = async (_url, init) => {
    if (mode === '429') return new Response('rate limited', { status: 429 });
    if (mode === '500') return new Response('server error', { status: 500 });
    const stream = new ReadableStream({
      start(controller) {
        const encoder = new TextEncoder();
        const firstFrame = `data: ${JSON.stringify({
          candidates: [
            {
              content: {
                parts: [
                  {
                    inlineData: {
                      mimeType: 'audio/l16; rate=24000; channels=1',
                      data: Buffer.alloc(4800, 1).toString('base64'),
                    },
                  },
                ],
              },
            },
          ],
        })}\n\n`;
        controller.enqueue(encoder.encode(firstFrame));
        startedResolve();
        init.signal?.addEventListener('abort', () => {
          upstreamAborted = true;
          try {
            controller.error(new Error('aborted'));
          } catch {
            // already closed
          }
        });
      },
    });
    return new Response(stream, {
      status: 200,
      headers: { 'content-type': 'text/event-stream' },
    });
  };

  const fakeCreateStreamingTranscoder = ({ onChunk }) => ({
    write(chunk) {
      onChunk(Buffer.concat([Buffer.from('ID3'), chunk.subarray(0, 16)]));
      return true;
    },
    async end() {
      return !transcoderKilled;
    },
    kill() {
      transcoderKilled = true;
    },
  });

  await withServer(
    {
      geminiApiKey: 'AIza-abort-tts',
      proxyAppToken: 'abort-tok',
      ttsGlobalMaxConcurrent: 1,
      fetchImpl: fakeFetch,
      createStreamingTranscoder: fakeCreateStreamingTranscoder,
    },
    async (baseUrl) => {
      mode = '429';
      const r429 = await fetch(`${baseUrl}/v1/tts/stream`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-app-token': 'abort-tok' },
        body: JSON.stringify({ text: 'Hata testi 429' }),
      });
      assert.equal(r429.status, 429);

      mode = '500';
      const r500 = await fetch(`${baseUrl}/v1/tts/stream`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-nurai-app-token': 'abort-tok' },
        body: JSON.stringify({ text: 'Hata testi 500' }),
      });
      assert.equal(r500.status, 502);

      mode = 'stream';
      const ac = new AbortController();
      const resp = await fetch(`${baseUrl}/v1/tts/stream`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-nurai-app-token': 'abort-tok',
          'x-nurai-device-id': 'dev-abort-tts',
        },
        body: JSON.stringify({ text: 'Erken iptal testi.' }),
        signal: ac.signal,
      });
      assert.equal(resp.status, 200);
      await started;
      const reader = resp.body.getReader();
      const first = await reader.read();
      assert.equal(first.done, false);
      ac.abort();
      await reader.cancel().catch(() => {});

      for (let i = 0; i < 25; i++) {
        const h = await (await fetch(`${baseUrl}/health`)).json();
        if (h.tts.guards.activeConcurrent === 0 && upstreamAborted && transcoderKilled) break;
        await new Promise((r) => setTimeout(r, 25));
      }
      const health = await (await fetch(`${baseUrl}/health`)).json();
      assert.equal(health.tts.guards.activeConcurrent, 0);
      assert.equal(upstreamAborted, true);
      assert.equal(transcoderKilled, true);
      assert.equal(health.tts.cache.entries, 0);
    },
  );
});
