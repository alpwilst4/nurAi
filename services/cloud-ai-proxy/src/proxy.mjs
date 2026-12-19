import crypto from 'node:crypto';
import http from 'node:http';

const MAX_BODY_BYTES = 64 * 1024;
const ONE_MINUTE_MS = 60 * 1000;
const ONE_DAY_MS = 24 * 60 * 60 * 1000;

const RETRYABLE_UPSTREAM_STATUSES = new Set([400, 403, 404, 429, 500, 502, 503, 504]);

export const TIER_CONFIG = Object.freeze({
  instant: Object.freeze({
    model: 'gemini-3.5-flash-lite',
    thinkingLevel: null,
    thinkingBudget: null,
    thinkingHeadroom: 0,
    timeoutMs: 10_000,
    fallbacks: Object.freeze([
      Object.freeze({
        model: 'gemini-3.1-flash-lite',
        thinkingLevel: null,
        thinkingBudget: null,
        thinkingHeadroom: 0,
        timeoutMs: 12_000,
      }),
    ]),
  }),
  medium: Object.freeze({
    model: 'gemini-4-hydrogen',
    thinkingLevel: 'low',
    thinkingBudget: null,
    thinkingHeadroom: 512,
    timeoutMs: 10_000,
    fallbacks: Object.freeze([
      Object.freeze({
        model: 'gemini-3-flash-preview',
        thinkingLevel: 'low',
        thinkingBudget: null,
        thinkingHeadroom: 512,
        timeoutMs: 10_000,
      }),
      Object.freeze({
        model: 'gemini-3.5-flash-lite',
        thinkingLevel: null,
        thinkingBudget: 512,
        thinkingHeadroom: 512,
        timeoutMs: 15_000,
      }),
    ]),
  }),
  high: Object.freeze({
    model: 'gemini-4-hydrogen',
    thinkingLevel: 'medium',
    thinkingBudget: null,
    thinkingHeadroom: 1536,
    timeoutMs: 14_000,
    fallbacks: Object.freeze([
      Object.freeze({
        model: 'gemini-4-helium',
        thinkingLevel: 'low',
        thinkingBudget: null,
        thinkingHeadroom: 1024,
        timeoutMs: 10_000,
      }),
      Object.freeze({
        model: 'gemini-3-flash-preview',
        thinkingLevel: 'medium',
        thinkingBudget: null,
        thinkingHeadroom: 1024,
        timeoutMs: 12_000,
      }),
      Object.freeze({
        model: 'gemini-3.5-flash-lite',
        thinkingLevel: null,
        thinkingBudget: 1536,
        thinkingHeadroom: 1536,
        timeoutMs: 15_000,
      }),
    ]),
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
  const byteLength = Buffer.byteLength(body);
  res.writeHead(statusCode, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': byteLength,
    'cache-control': 'no-store',
  });
  res.end(body);
  return byteLength;
}

export function createGlobalQuotaGuard({
  maxPerMinute = 10,
  maxPerDay = 350,
  maxActiveSecondsPerDay = 3600,
  maxEgressBytesPerDay = 10 * 1024 * 1024,
  maxConcurrent = 4,
  nowFn = () => Date.now(),
} = {}) {
  let activeDayUtc = '';
  let dayRequests = 0;
  let dayActiveSeconds = 0;
  let dayEgressBytes = 0;
  let activeConcurrent = 0;
  let minuteTimestamps = [];

  function syncWindow(now) {
    const dayKey = new Date(now).toISOString().slice(0, 10);
    if (dayKey !== activeDayUtc) {
      activeDayUtc = dayKey;
      dayRequests = 0;
      dayActiveSeconds = 0;
      dayEgressBytes = 0;
    }
    const minCutoff = now - ONE_MINUTE_MS;
    minuteTimestamps = minuteTimestamps.filter((t) => t > minCutoff);
  }

  function begin() {
    const now = nowFn();
    syncWindow(now);

    if (activeConcurrent >= maxConcurrent) {
      return {
        allowed: false,
        reason: 'global_concurrency_limit',
        message: 'Bulut servisi şu an yoğun, lütfen birkaç saniye sonra tekrar dene.',
      };
    }
    if (minuteTimestamps.length >= maxPerMinute) {
      return {
        allowed: false,
        reason: 'global_rpm_limit',
        message: 'Dakikalık ücretsiz bulut kotasına ulaşıldı. Lütfen bir dakika bekleyip tekrar dene.',
      };
    }
    if (dayRequests >= maxPerDay) {
      return {
        allowed: false,
        reason: 'global_daily_request_limit',
        message:
          'Günlük ücretsiz bulut istek kotası doldu. Ücret oluşmaması için istekler durduruldu; Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
      };
    }
    if (dayActiveSeconds >= maxActiveSecondsPerDay) {
      return {
        allowed: false,
        reason: 'global_daily_cpu_limit',
        message:
          'Günlük ücretsiz bulut işlem kotası doldu. Ücret oluşmaması için istekler durduruldu; Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
      };
    }
    if (dayEgressBytes >= maxEgressBytesPerDay) {
      return {
        allowed: false,
        reason: 'global_daily_egress_limit',
        message:
          'Günlük ücretsiz bulut veri kotası doldu. Ücret oluşmaması için istekler durduruldu; Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
      };
    }

    activeConcurrent += 1;
    dayRequests += 1;
    minuteTimestamps.push(now);
    const leaseDayUtc = activeDayUtc;
    let finished = false;

    return {
      allowed: true,
      finish({ activeSeconds = 0, egressBytes = 0 } = {}) {
        if (finished) return;
        finished = true;
        activeConcurrent = Math.max(0, activeConcurrent - 1);
        const endNow = nowFn();
        syncWindow(endNow);
        if (activeDayUtc === leaseDayUtc) {
          if (Number.isFinite(activeSeconds) && activeSeconds > 0) {
            dayActiveSeconds += activeSeconds;
          }
          if (Number.isFinite(egressBytes) && egressBytes > 0) {
            dayEgressBytes += egressBytes;
          }
        }
      },
    };
  }

  function snapshot() {
    syncWindow(nowFn());
    return {
      dayUtc: activeDayUtc,
      activeConcurrent,
      maxConcurrent,
      minuteRequests: minuteTimestamps.length,
      maxPerMinute,
      dailyRequests: dayRequests,
      maxPerDay,
      dailyActiveSeconds: Number(dayActiveSeconds.toFixed(2)),
      maxActiveSecondsPerDay,
      dailyEgressMb: Number((dayEgressBytes / (1024 * 1024)).toFixed(3)),
      maxEgressMbPerDay: Number((maxEgressBytesPerDay / (1024 * 1024)).toFixed(2)),
    };
  }

  return { begin, snapshot };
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
  burstPerMinute = Number(process.env.BURST_PER_MINUTE ?? 8),
  dailyLimitPerClient = Number(process.env.DAILY_LIMIT_PER_CLIENT ?? 60),
  allowPaidVertex = String(process.env.ALLOW_PAID_VERTEX ?? 'false').trim().toLowerCase() === 'true',
  globalMaxPerMinute = Number(process.env.GLOBAL_MAX_REQUESTS_PER_MINUTE ?? 10),
  globalMaxPerDay = Number(process.env.GLOBAL_MAX_REQUESTS_PER_DAY ?? 350),
  globalMaxActiveSecondsPerDay = Number(process.env.GLOBAL_MAX_ACTIVE_SECONDS_PER_DAY ?? 3600),
  globalMaxEgressMbPerDay = Number(process.env.GLOBAL_MAX_EGRESS_MB_PER_DAY ?? 10),
  globalMaxConcurrent = Number(process.env.GLOBAL_MAX_CONCURRENT_REQUESTS ?? 4),
  fetchImpl = fetch,
  getAccessToken = createMetadataTokenProvider(fetchImpl),
  nowFn = () => Date.now(),
} = {}) {
  const checkRateLimit = createRateLimiter({
    burstPerMinute,
    dailyLimitPerClient,
    nowFn,
  });
  const globalGuard = createGlobalQuotaGuard({
    maxPerMinute: globalMaxPerMinute,
    maxPerDay: globalMaxPerDay,
    maxActiveSecondsPerDay: globalMaxActiveSecondsPerDay,
    maxEgressBytesPerDay: globalMaxEgressMbPerDay * 1024 * 1024,
    maxConcurrent: globalMaxConcurrent,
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
    if (targetCfg.thinkingLevel) {
      generationConfig.thinkingConfig = {
        thinkingLevel: targetCfg.thinkingLevel,
      };
    } else if (targetCfg.thinkingBudget != null) {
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

    const controller = new AbortController();
    const timeoutMs = Number(targetCfg.timeoutMs ?? 25_000);
    const timer = setTimeout(() => controller.abort(new Error(`upstream_timeout_${timeoutMs}ms`)), timeoutMs);
    if (typeof timer.unref === 'function') timer.unref();

    try {
      if (useGeminiApi) {
        if (systemInstruction.length > 0) {
          requestBody.system_instruction = {
            parts: [{ text: systemInstruction }],
          };
        }
        return await fetchImpl(buildGeminiApiUrl(targetCfg.model), {
          method: 'POST',
          headers: {
            'x-goog-api-key': cleanGeminiKey,
            'content-type': 'application/json',
          },
          body: JSON.stringify(requestBody),
          signal: controller.signal,
        });
      }

      if (systemInstruction.length > 0) {
        requestBody.systemInstruction = {
          parts: [{ text: systemInstruction }],
        };
      }
      const accessToken = await getAccessToken();
      return await fetchImpl(buildVertexUrl(vertexProjectId, vertexLocation, targetCfg.model), {
        method: 'POST',
        headers: {
          authorization: `Bearer ${accessToken}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify(requestBody),
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timer);
    }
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
        paidVertexBlocked: !allowPaidVertex,
        guards: globalGuard.snapshot(),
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

    if (!useGeminiApi && !allowPaidVertex) {
      sendJson(res, 503, {
        error: 'paid_vertex_blocked',
        message:
          'Ücretli Vertex AI güvenlik nedeniyle kapalıdır; yalnızca ücretsiz Gemini API kotası kullanılabilir.',
      });
      return;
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

    const globalLease = globalGuard.begin();
    if (!globalLease.allowed) {
      sendJson(res, 429, {
        error: globalLease.reason,
        message: globalLease.message,
      });
      return;
    }

    const reqStartMs = nowFn();
    let responseBytes = 0;

    try {
      let body;
      try {
        body = await readJsonBody(req);
      } catch (err) {
        const status = err?.statusCode ?? 400;
        responseBytes = sendJson(res, status, {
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
        responseBytes = sendJson(res, 400, {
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

      const candidates = [tierCfg, ...(tierCfg.fallbacks ?? [])];
      let lastStatus = null;
      let lastErrText = '';
      let lastError = null;
      let sawEmptyOutput = false;

      for (let i = 0; i < candidates.length; i++) {
        const targetCfg = candidates[i];
        const hasMore = i < candidates.length - 1;
        try {
          const upstream = await callUpstream({
            targetCfg,
            systemInstruction,
            promptPayload,
            clampedBaseTokens,
            temperature,
          });

          if (!upstream.ok) {
            lastStatus = upstream.status;
            lastErrText = await upstream.text().catch(() => '');
            if (RETRYABLE_UPSTREAM_STATUSES.has(upstream.status) && hasMore) {
              continue;
            }
            break;
          }

          const data = await upstream.json();
          const text = extractCandidateText(data);
          if (text) {
            responseBytes = sendJson(res, 200, { text, tier });
            return;
          }
          sawEmptyOutput = true;
          if (!hasMore) {
            break;
          }
        } catch (err) {
          lastError = err;
          if (!hasMore) {
            break;
          }
        }
      }

      if (lastStatus !== null) {
        responseBytes = sendJson(res, lastStatus === 429 ? 429 : 502, {
          error: 'upstream_error',
          status: lastStatus,
          message:
            lastStatus === 429
              ? 'Bulut servisi şu an yoğun, lütfen birkaç saniye sonra tekrar dene.'
              : `Bulut yanıt üretemedi (HTTP ${lastStatus}).`,
          detail: lastErrText.slice(0, 240),
        });
        return;
      }

      if (sawEmptyOutput) {
        responseBytes = sendJson(res, 502, {
          error: 'empty_output',
          message: 'Bulut servisi boş yanıt döndürdü.',
        });
        return;
      }

      responseBytes = sendJson(res, 502, {
        error: 'proxy_failure',
        message: 'Bulut servisine şu an ulaşılamıyor.',
        detail: String(lastError?.message ?? '').slice(0, 160),
      });
    } finally {
      globalLease.finish({
        activeSeconds: Math.max(0, (nowFn() - reqStartMs) / 1000),
        egressBytes: responseBytes,
      });
    }
  });
}
