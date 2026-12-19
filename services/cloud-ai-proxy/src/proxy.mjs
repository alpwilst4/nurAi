import crypto from 'node:crypto';
import http from 'node:http';

const MAX_BODY_BYTES = 64 * 1024;
const ONE_MINUTE_MS = 60 * 1000;
const ONE_DAY_MS = 24 * 60 * 60 * 1000;

export const TIER_CONFIG = Object.freeze({
  instant: Object.freeze({
    model: 'gemini-3.5-flash-lite',
    thinkingBudget: null,
    thinkingHeadroom: 0,
    fallback: null,
  }),
  medium: Object.freeze({
    model: 'gemini-3.5-flash-lite',
    thinkingBudget: 512,
    thinkingHeadroom: 512,
    fallback: null,
  }),
  high: Object.freeze({
    model: 'gemini-3-flash-preview',
    thinkingBudget: 512,
    thinkingHeadroom: 512,
    fallback: Object.freeze({
      model: 'gemini-3.5-flash-lite',
      thinkingBudget: 1536,
      thinkingHeadroom: 1536,
    }),
  }),
});

export function resolveTier(rawTier) {
  const key = String(rawTier ?? 'medium').trim().toLowerCase();
  if (key === 'instant' || key === 'medium' || key === 'high') {
    return key;
  }
  return 'medium';
}

function sendJson(res, statusCode, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(statusCode, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(body),
    'cache-control': 'no-store',
  });
  res.end(body);
}

function constantTimeEquals(expected, actual) {
  if (typeof expected !== 'string' || typeof actual !== 'string') return false;
  const a = Buffer.from(expected, 'utf8');
  const b = Buffer.from(actual, 'utf8');
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

function extractClientKey(req) {
  const deviceId = String(req.headers['x-nurai-device-id'] ?? '').trim();
  if (deviceId.length >= 4 && deviceId.length <= 128) {
    return `dev:${deviceId}`;
  }
  const forwarded = String(req.headers['x-forwarded-for'] ?? '').trim();
  if (forwarded.length > 0) {
    const firstIp = forwarded.split(',')[0].trim();
    if (firstIp.length > 0) return `ip:${firstIp}`;
  }
  const remote = req.socket?.remoteAddress ?? 'unknown';
  return `ip:${remote}`;
}

async function readJsonBody(req, maxBytes = MAX_BODY_BYTES) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let aborted = false;
    req.on('data', (chunk) => {
      if (aborted) return;
      total += chunk.length;
      if (total > maxBytes) {
        aborted = true;
        const err = new Error('body_too_large');
        err.statusCode = 413;
        reject(err);
        req.resume();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (aborted) return;
      try {
        const raw = Buffer.concat(chunks).toString('utf8').trim();
        if (!raw) {
          resolve({});
          return;
        }
        resolve(JSON.parse(raw));
      } catch {
        const err = new Error('invalid_json');
        err.statusCode = 400;
        reject(err);
      }
    });
    req.on('error', (err) => {
      if (!aborted) reject(err);
    });
  });
}

function createMetadataTokenProvider(fetchImpl = fetch) {
  let cachedToken = null;
  let expiresAtMs = 0;

  return async () => {
    const now = Date.now();
    if (cachedToken && now < expiresAtMs - 60_000) {
      return cachedToken;
    }
    const resp = await fetchImpl(
      'http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token',
      {
        headers: { 'Metadata-Flavor': 'Google' },
      },
    );
    if (!resp.ok) {
      throw new Error(`metadata_token_http_${resp.status}`);
    }
    const data = await resp.json();
    if (!data?.access_token) {
      throw new Error('metadata_token_missing');
    }
    const ttlSeconds = Number(data.expires_in ?? 300);
    cachedToken = String(data.access_token);
    expiresAtMs = now + Math.max(60, ttlSeconds) * 1000;
    return cachedToken;
  };
}

function extractCandidateText(payload) {
  const candidates = payload?.candidates;
  if (!Array.isArray(candidates) || candidates.length === 0) return '';
  const parts = candidates[0]?.content?.parts;
  if (!Array.isArray(parts)) return '';
  const textParts = [];
  for (const part of parts) {
    if (!part || part.thought === true) continue;
    if (typeof part.text === 'string' && part.text.length > 0) {
      textParts.push(part.text);
    }
  }
  return textParts.join('').trim();
}

export function createRateLimiter({
  burstPerMinute = 15,
  dailyLimitPerClient = 120,
  nowFn = () => Date.now(),
} = {}) {
  const buckets = new Map();

  return function check(clientKey) {
    const now = nowFn();
    let entry = buckets.get(clientKey);
    if (!entry) {
      entry = { timestamps: [] };
      buckets.set(clientKey, entry);
    }
    const dayCutoff = now - ONE_DAY_MS;
    const minCutoff = now - ONE_MINUTE_MS;
    entry.timestamps = entry.timestamps.filter((t) => t > dayCutoff);

    if (entry.timestamps.length >= dailyLimitPerClient) {
      return {
        allowed: false,
        reason: 'daily_limit',
        message:
          'Günlük ücretsiz sohbet limitine ulaştın. İstersen Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
      };
    }

    let recentCount = 0;
    for (let i = entry.timestamps.length - 1; i >= 0; i--) {
      if (entry.timestamps[i] > minCutoff) recentCount++;
      else break;
    }
    if (recentCount >= burstPerMinute) {
      return {
        allowed: false,
        reason: 'burst_limit',
        message: 'Çok sık mesaj gönderildi. Lütfen birkaç saniye bekleyip tekrar dene.',
      };
    }

    entry.timestamps.push(now);

    if (buckets.size > 5000) {
      for (const [key, val] of buckets.entries()) {
        if (val.timestamps.length === 0 || val.timestamps[val.timestamps.length - 1] <= dayCutoff) {
          buckets.delete(key);
        }
      }
    }

    return { allowed: true };
  };
}

function buildVertexUrl(projectId, location, model) {
  const host =
    location === 'global'
      ? 'aiplatform.googleapis.com'
      : `${location}-aiplatform.googleapis.com`;
  return (
    `https://${host}/v1/` +
    `projects/${encodeURIComponent(projectId)}/` +
    `locations/${encodeURIComponent(location)}/` +
    `publishers/google/models/${model}:generateContent`
  );
}

function buildGeminiApiUrl(model) {
  return `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent`;
}

export function createProxyServer({
  geminiApiKey = process.env.GEMINI_API_KEY ?? '',
  vertexProjectId = process.env.VERTEX_PROJECT_ID ?? '',
  vertexLocation = process.env.VERTEX_LOCATION ?? 'global',
  proxyAppToken = process.env.PROXY_APP_TOKEN ?? '',
  burstPerMinute = Number(process.env.BURST_PER_MINUTE ?? 15),
  dailyLimitPerClient = Number(process.env.DAILY_LIMIT_PER_CLIENT ?? 120),
  fetchImpl = fetch,
  getAccessToken = createMetadataTokenProvider(fetchImpl),
  nowFn = () => Date.now(),
} = {}) {
  const checkRateLimit = createRateLimiter({
    burstPerMinute,
    dailyLimitPerClient,
    nowFn,
  });
  const useGeminiApi = geminiApiKey.trim().length > 0;
  const cleanGeminiKey = geminiApiKey.trim();

  async function callUpstream({
    targetCfg,
    systemInstruction,
    promptPayload,
    clampedBaseTokens,
    temperature,
  }) {
    const effectiveMaxTokens = Math.min(
      4096,
      clampedBaseTokens + targetCfg.thinkingHeadroom,
    );
    const generationConfig = {
      temperature,
      maxOutputTokens: effectiveMaxTokens,
      responseMimeType: 'application/json',
    };
    if (targetCfg.thinkingBudget != null) {
      generationConfig.thinkingConfig = {
        thinkingBudget: targetCfg.thinkingBudget,
      };
    }

    const requestBody = {
      contents: [
        {
          role: 'user',
          parts: [{ text: promptPayload }],
        },
      ],
      generationConfig,
    };

    if (useGeminiApi) {
      if (systemInstruction.length > 0) {
        requestBody.system_instruction = {
          parts: [{ text: systemInstruction }],
        };
      }
      return fetchImpl(buildGeminiApiUrl(targetCfg.model), {
        method: 'POST',
        headers: {
          'x-goog-api-key': cleanGeminiKey,
          'content-type': 'application/json',
        },
        body: JSON.stringify(requestBody),
      });
    }

    if (systemInstruction.length > 0) {
      requestBody.systemInstruction = {
        parts: [{ text: systemInstruction }],
      };
    }
    const accessToken = await getAccessToken();
    return fetchImpl(buildVertexUrl(vertexProjectId, vertexLocation, targetCfg.model), {
      method: 'POST',
      headers: {
        authorization: `Bearer ${accessToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(requestBody),
    });
  }

  return http.createServer(async (req, res) => {
    const url = new URL(req.url ?? '/', 'http://localhost');

    if (req.method === 'GET' && url.pathname === '/health') {
      sendJson(res, 200, {
        ok: true,
        service: 'nurai-ai-proxy',
        provider: useGeminiApi ? 'gemini-api' : 'vertex-ai',
        region: vertexLocation,
        tiers: ['instant', 'medium', 'high'],
      });
      return;
    }

    if (req.method !== 'POST' || url.pathname !== '/v1/generate') {
      sendJson(res, 404, { error: 'not_found' });
      return;
    }

    if (proxyAppToken.length > 0) {
      const provided = String(req.headers['x-nurai-app-token'] ?? '').trim();
      if (!constantTimeEquals(proxyAppToken, provided)) {
        sendJson(res, 401, {
          error: 'unauthorized',
          message: 'Uygulama doğrulaması başarısız.',
        });
        return;
      }
    }

    if (!useGeminiApi && !vertexProjectId) {
      sendJson(res, 500, {
        error: 'missing_backend_config',
        message: 'Bulut servisi henüz yapılandırılmadı.',
      });
      return;
    }

    const clientKey = extractClientKey(req);
    const limitResult = checkRateLimit(clientKey);
    if (!limitResult.allowed) {
      sendJson(res, 429, {
        error: limitResult.reason,
        message: limitResult.message,
      });
      return;
    }

    let body;
    try {
      body = await readJsonBody(req);
    } catch (err) {
      const status = err?.statusCode ?? 400;
      sendJson(res, status, {
        error: err?.message ?? 'invalid_request',
        message:
          status === 413
            ? 'İstek boyutu sınırı aşıldı.'
            : 'Geçersiz JSON isteği.',
      });
      return;
    }

    const systemInstruction = String(body.systemInstruction ?? '').trim();
    const promptPayload = String(body.promptPayload ?? '').trim();
    if (!promptPayload) {
      sendJson(res, 400, {
        error: 'missing_prompt',
        message: 'Boş mesaj gönderilemez.',
      });
      return;
    }

    const tier = resolveTier(body.tier);
    const tierCfg = TIER_CONFIG[tier];
    const requestedTokens = Number(body.maxOutputTokens ?? 512);
    const clampedBaseTokens = Number.isFinite(requestedTokens)
      ? Math.max(64, Math.min(2048, Math.round(requestedTokens)))
      : 512;

    const requestedTemp = Number(body.temperature ?? 0.45);
    const temperature = Number.isFinite(requestedTemp)
      ? Math.max(0.0, Math.min(1.0, requestedTemp))
      : 0.45;

    try {
      let upstream = await callUpstream({
        targetCfg: tierCfg,
        systemInstruction,
        promptPayload,
        clampedBaseTokens,
        temperature,
      });

      if (
        !upstream.ok &&
        tierCfg.fallback &&
        (upstream.status === 429 || upstream.status === 503)
      ) {
        upstream = await callUpstream({
          targetCfg: tierCfg.fallback,
          systemInstruction,
          promptPayload,
          clampedBaseTokens,
          temperature,
        });
      }

      if (!upstream.ok) {
        const errText = await upstream.text().catch(() => '');
        sendJson(res, upstream.status === 429 ? 429 : 502, {
          error: 'upstream_error',
          status: upstream.status,
          message:
            upstream.status === 429
              ? 'Bulut servisi şu an yoğun, lütfen birkaç saniye sonra tekrar dene.'
              : `Bulut yanıt üretemedi (HTTP ${upstream.status}).`,
          detail: errText.slice(0, 240),
        });
        return;
      }

      const data = await upstream.json();
      const text = extractCandidateText(data);
      if (!text) {
        sendJson(res, 502, {
          error: 'empty_output',
          message: 'Bulut servisi boş yanıt döndürdü.',
        });
        return;
      }

      sendJson(res, 200, { text, tier });
    } catch (err) {
      sendJson(res, 502, {
        error: 'proxy_failure',
        message: 'Bulut servisine şu an ulaşılamıyor.',
        detail: String(err?.message ?? '').slice(0, 160),
      });
    }
  });
}
