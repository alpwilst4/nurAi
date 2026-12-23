import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import http from 'node:http';

const MAX_BODY_BYTES = 64 * 1024;
const ONE_MINUTE_MS = 60 * 1000;
const ONE_DAY_MS = 24 * 60 * 60 * 1000;

export const DEFAULT_TTS_MODEL = 'gemini-3.8-flash-tts';
export const DEFAULT_TTS_VOICE_NAME = 'tr-tr-storyteller-1';
export const DEFAULT_TTS_STYLE =
  'Dignified, solemn, deeply moving Turkish religious scholar and preacher (müderris / vaiz) delivering heartfelt spiritual counsel. Slow, measured cadence, rich low baritone gravitas, gentle emotional sincerity, and respectful stillness at pauses.';
export const MAX_TTS_TEXT_CHARS = 2200;
export const DEFAULT_TTS_MP3_BITRATE = '40k';
export const ALLOWED_TTS_MP3_BITRATES = Object.freeze(['32k', '40k', '48k', '64k', '96k']);
export const DEFAULT_TTS_RAM_CACHE_MB = 12;
export const MAX_TTS_CACHEABLE_BYTES = 2 * 1024 * 1024;

export function resolveTtsBitrate(rawBitrate) {
  const clean = String(rawBitrate ?? DEFAULT_TTS_MP3_BITRATE).trim().toLowerCase();
  return ALLOWED_TTS_MP3_BITRATES.includes(clean) ? clean : DEFAULT_TTS_MP3_BITRATE;
}

export function createInMemoryAudioCache({
  maxBytes = DEFAULT_TTS_RAM_CACHE_MB * 1024 * 1024,
  maxEntryBytes = MAX_TTS_CACHEABLE_BYTES,
  ttlMs = ONE_DAY_MS,
  nowFn = () => Date.now(),
} = {}) {
  const entries = new Map();
  let usedBytes = 0;
  let hits = 0;
  let misses = 0;

  function deleteKey(key) {
    const existing = entries.get(key);
    if (!existing) return;
    entries.delete(key);
    usedBytes = Math.max(0, usedBytes - existing.buffer.length);
  }

  function get(key) {
    if (maxBytes <= 0) {
      misses += 1;
      return null;
    }
    const existing = entries.get(key);
    if (!existing) {
      misses += 1;
      return null;
    }
    if (nowFn() >= existing.expiresAt) {
      deleteKey(key);
      misses += 1;
      return null;
    }
    // Refresh LRU recency
    entries.delete(key);
    entries.set(key, existing);
    hits += 1;
    return { buffer: existing.buffer, contentType: existing.contentType };
  }

  function set(key, buffer, contentType = 'audio/mpeg') {
    if (
      maxBytes <= 0 ||
      !Buffer.isBuffer(buffer) ||
      buffer.length === 0 ||
      buffer.length > maxEntryBytes ||
      buffer.length > maxBytes
    ) {
      return false;
    }
    deleteKey(key);
    while (usedBytes + buffer.length > maxBytes && entries.size > 0) {
      const oldestKey = entries.keys().next().value;
      deleteKey(oldestKey);
    }
    entries.set(key, {
      buffer,
      contentType,
      expiresAt: nowFn() + ttlMs,
    });
    usedBytes += buffer.length;
    return true;
  }

  function snapshot() {
    return {
      entries: entries.size,
      usedMb: Number((usedBytes / (1024 * 1024)).toFixed(3)),
      maxMb: Number((maxBytes / (1024 * 1024)).toFixed(2)),
      hits,
      misses,
    };
  }

  return { get, set, snapshot };
}

const OTTOMAN_TTS_ALIASES = Object.freeze([
  [/ye['’]s/gi, 'yeis'],
  [/Şuâlar/g, 'Şualar'],
  [/şuâlar/g, 'şualar'],
  [/Lâhika/g, 'Lahika'],
  [/lâhika/g, 'lahika'],
  [/İhlâs/g, 'İhlas'],
  [/ihlâs/g, 'ihlas'],
  [/kâinat/gi, (m) => (m[0] === 'K' ? 'Kainat' : 'kainat')],
  [/hakîkat/gi, (m) => (m[0] === 'H' ? 'Hakikat' : 'hakikat')],
  [/âlem/gi, (m) => (m[0] === 'Â' ? 'Alem' : 'alem')],
  [/duâ/gi, (m) => (m[0] === 'D' ? 'Dua' : 'dua')],
]);

const CITATION_ID_TAG_REGEX = /[ \t]*\[(?:TR|AR|EN|SYN)-[A-Z0-9-]+\]/g;

export function prepareTtsTranscript(rawText) {
  let text = String(rawText ?? '').replace(/\r\n/g, '\n');
  if (!text.trim()) return '';

  text = text.replace(CITATION_ID_TAG_REGEX, '');
  // Strip basic markdown formatting without eating paragraph newlines
  text = text
    .replace(/^[ \t]*#{1,6}[ \t]+/gm, '')
    .replace(/^[ \t]*[-*•][ \t]+/gm, '')
    .replace(/\*\*([^*]+)\*\*/g, '$1')
    .replace(/__([^_]+)__/g, '$1')
    .replace(/\*([^*]+)\*/g, '$1')
    .replace(/`([^`]+)`/g, '$1')
    .replace(/\*\*/g, '')
    .replace(/__/g, '');

  for (const [pattern, replacement] of OTTOMAN_TTS_ALIASES) {
    text = text.replace(pattern, replacement);
  }

  text = text
    .replace(/\n\s*\n+/g, ' <short pause> ')
    .replace(/\n+/g, ' ')
    .replace(/[ \t]{2,}/g, ' ')
    .replace(/(?:\s*<short pause>\s*)+/g, ' <short pause> ')
    .trim();

  if (text.startsWith('<short pause>')) {
    text = text.slice('<short pause>'.length).trim();
  }
  if (text.endsWith('<short pause>')) {
    text = text.slice(0, -'<short pause>'.length).trim();
  }
  return text;
}

export function isRiffWavBuffer(buf) {
  return (
    Buffer.isBuffer(buf) &&
    buf.length >= 12 &&
    buf[0] === 0x52 && // R
    buf[1] === 0x49 && // I
    buf[2] === 0x46 && // F
    buf[3] === 0x46 && // F
    buf[8] === 0x57 && // W
    buf[9] === 0x41 && // A
    buf[10] === 0x56 && // V
    buf[11] === 0x45 // E
  );
}

export function parseSampleRateFromMime(mimeType, fallback = 24000) {
  const match = String(mimeType ?? '').match(/rate=(\d+)/i);
  if (!match) return fallback;
  const rate = Number.parseInt(match[1], 10);
  if (!Number.isFinite(rate) || rate < 8000 || rate > 96000) return fallback;
  return rate;
}

export function wrapPcm16AsWavBuffer(pcmBuf, sampleRate = 24000, channels = 1) {
  const dataLen = pcmBuf.length;
  const header = Buffer.alloc(44);
  const byteRate = sampleRate * channels * 2;
  const blockAlign = channels * 2;

  header.write('RIFF', 0);
  header.writeUInt32LE(36 + dataLen, 4);
  header.write('WAVE', 8);
  header.write('fmt ', 12);
  header.writeUInt32LE(16, 16); // PCM chunk size
  header.writeUInt16LE(1, 20); // AudioFormat = PCM
  header.writeUInt16LE(channels, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(byteRate, 28);
  header.writeUInt16LE(blockAlign, 32);
  header.writeUInt16LE(16, 34); // BitsPerSample
  header.write('data', 36);
  header.writeUInt32LE(dataLen, 40);

  return Buffer.concat([header, pcmBuf]);
}

export async function transcodeAudioToMp3(
  rawBuffer,
  mimeType = 'audio/wav',
  { bitrate = DEFAULT_TTS_MP3_BITRATE, ffmpegBin = 'ffmpeg', timeoutMs = 15_000 } = {},
) {
  const effectiveBitrate = resolveTtsBitrate(bitrate);
  const inputIsWav = isRiffWavBuffer(rawBuffer);
  const sampleRate = parseSampleRateFromMime(mimeType, 24000);
  const wavFallback = () => ({
    buffer: inputIsWav
      ? rawBuffer
      : wrapPcm16AsWavBuffer(rawBuffer, sampleRate, 1),
    contentType: 'audio/wav',
  });

  const args = inputIsWav
    ? [
        '-hide_banner',
        '-loglevel',
        'error',
        '-f',
        'wav',
        '-i',
        'pipe:0',
        '-ac',
        '1',
        '-ar',
        '24000',
        '-b:a',
        effectiveBitrate,
        '-compression_level',
        '7',
        '-f',
        'mp3',
        'pipe:1',
      ]
    : [
        '-hide_banner',
        '-loglevel',
        'error',
        '-f',
        's16le',
        '-ar',
        String(sampleRate),
        '-ac',
        '1',
        '-i',
        'pipe:0',
        '-ac',
        '1',
        '-ar',
        '24000',
        '-b:a',
        effectiveBitrate,
        '-compression_level',
        '7',
        '-f',
        'mp3',
        'pipe:1',
      ];

  return new Promise((resolve) => {
    let settled = false;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(result);
    };

    let child;
    try {
      child = spawn(ffmpegBin, args, { stdio: ['pipe', 'pipe', 'pipe'] });
    } catch {
      finish(wavFallback());
      return;
    }

    const timer = setTimeout(() => {
      try {
        child.kill('SIGKILL');
      } catch {
        // Ignore kill failures
      }
      finish(wavFallback());
    }, timeoutMs);
    if (typeof timer.unref === 'function') timer.unref();

    const stdoutChunks = [];
    child.stdout.on('data', (chunk) => stdoutChunks.push(chunk));
    child.stderr.on('data', () => {
      // Drain stderr to avoid backpressure hangs
    });
    child.on('error', () => finish(wavFallback()));
    child.stdin.on('error', () => {
      // Ignore EPIPE when ffmpeg exits early
    });
    child.on('close', (code) => {
      if (code === 0 && stdoutChunks.length > 0) {
        finish({
          buffer: Buffer.concat(stdoutChunks),
          contentType: 'audio/mpeg',
        });
        return;
      }
      finish(wavFallback());
    });

    child.stdin.end(rawBuffer);
  });
}

export function createStreamingMp3Transcoder({
  inputIsWav = false,
  sampleRate = 24000,
  bitrate = DEFAULT_TTS_MP3_BITRATE,
  ffmpegBin = 'ffmpeg',
  onChunk,
} = {}) {
  const effectiveBitrate = resolveTtsBitrate(bitrate);
  const args = inputIsWav
    ? [
        '-hide_banner',
        '-loglevel',
        'error',
        '-f',
        'wav',
        '-i',
        'pipe:0',
        '-ac',
        '1',
        '-ar',
        '24000',
        '-b:a',
        effectiveBitrate,
        '-compression_level',
        '7',
        '-flush_packets',
        '1',
        '-f',
        'mp3',
        'pipe:1',
      ]
    : [
        '-hide_banner',
        '-loglevel',
        'error',
        '-f',
        's16le',
        '-ar',
        String(sampleRate),
        '-ac',
        '1',
        '-i',
        'pipe:0',
        '-ac',
        '1',
        '-ar',
        '24000',
        '-b:a',
        effectiveBitrate,
        '-compression_level',
        '7',
        '-flush_packets',
        '1',
        '-f',
        'mp3',
        'pipe:1',
      ];

  let child = null;
  let closed = false;
  let killed = false;
  let spawnedOk = false;
  let resolveDone;
  const donePromise = new Promise((resolve) => {
    resolveDone = resolve;
  });

  try {
    child = spawn(ffmpegBin, args, { stdio: ['pipe', 'pipe', 'pipe'] });
    spawnedOk = true;
  } catch {
    closed = true;
    resolveDone(false);
  }

  if (child) {
    child.stdout.on('data', (chunk) => {
      if (!killed && typeof onChunk === 'function') {
        onChunk(chunk);
      }
    });
    child.stderr.on('data', () => {
      // Drain stderr to prevent backpressure deadlocks
    });
    child.stdin.on('error', () => {
      // Ignore EPIPE on early kill/exit
    });
    child.on('error', () => {
      closed = true;
      resolveDone(false);
    });
    child.on('close', (code) => {
      closed = true;
      resolveDone(!killed && code === 0);
    });
  }

  return {
    write(chunk) {
      if (!spawnedOk || closed || killed || !child || !chunk || chunk.length === 0) {
        return false;
      }
      try {
        return child.stdin.write(chunk);
      } catch {
        return false;
      }
    },
    end() {
      if (!spawnedOk || !child) return donePromise;
      if (!closed && !killed) {
        try {
          child.stdin.end();
        } catch {
          // Ignore already-ended stdin
        }
      }
      return donePromise;
    },
    kill() {
      killed = true;
      if (!spawnedOk || !child || closed) return;
      try {
        child.kill('SIGKILL');
      } catch {
        // Ignore already-exited process
      }
    },
  };
}

const RETRYABLE_UPSTREAM_STATUSES = new Set([400, 403, 404, 429, 500, 502, 503, 504]);

export const TIER_CONFIG = Object.freeze({
  instant: Object.freeze({
    model: 'gemini-3.5-flash-lite',
    thinkingLevel: null,
    thinkingBudget: null,
    thinkingHeadroom: 0,
    timeoutMs: 6_000,
    fallbacks: Object.freeze([
      Object.freeze({
        model: 'gemini-3.1-flash-lite',
        thinkingLevel: null,
        thinkingBudget: 0,
        thinkingHeadroom: 0,
        timeoutMs: 6_000,
      }),
      Object.freeze({
        model: 'gemini-flash-lite-latest',
        thinkingLevel: null,
        thinkingBudget: null,
        thinkingHeadroom: 0,
        timeoutMs: 6_000,
      }),
    ]),
  }),
  medium: Object.freeze({
    model: 'gemini-3-flash-preview',
    thinkingLevel: 'minimal',
    thinkingBudget: null,
    thinkingHeadroom: 0,
    timeoutMs: 9_000,
    fallbacks: Object.freeze([
      Object.freeze({
        model: 'gemini-4-helium',
        thinkingLevel: 'minimal',
        thinkingBudget: null,
        thinkingHeadroom: 0,
        timeoutMs: 11_000,
      }),
      Object.freeze({
        model: 'gemini-3.5-flash-lite',
        thinkingLevel: null,
        thinkingBudget: 256,
        thinkingHeadroom: 256,
        timeoutMs: 8_000,
      }),
    ]),
  }),
  high: Object.freeze({
    model: 'gemini-4-helium',
    thinkingLevel: 'low',
    thinkingBudget: null,
    thinkingHeadroom: 768,
    timeoutMs: 14_000,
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
        timeoutMs: 9_000,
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
  messages = null,
} = {}) {
  const msg = {
    concurrent:
      messages?.concurrent ??
      'Bulut servisi şu an yoğun, lütfen birkaç saniye sonra tekrar dene.',
    rpm:
      messages?.rpm ??
      'Dakikalık ücretsiz bulut kotasına ulaşıldı. Lütfen bir dakika bekleyip tekrar dene.',
    dailyRequest:
      messages?.dailyRequest ??
      'Günlük ücretsiz bulut istek kotası doldu. Ücret oluşmaması için istekler durduruldu; Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
    dailyCpu:
      messages?.dailyCpu ??
      'Günlük ücretsiz bulut işlem kotası doldu. Ücret oluşmaması için istekler durduruldu; Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
    dailyEgress:
      messages?.dailyEgress ??
      'Günlük ücretsiz bulut veri kotası doldu. Ücret oluşmaması için istekler durduruldu; Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
  };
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
        message: msg.concurrent,
      };
    }
    if (minuteTimestamps.length >= maxPerMinute) {
      return {
        allowed: false,
        reason: 'global_rpm_limit',
        message: msg.rpm,
      };
    }
    if (dayRequests >= maxPerDay) {
      return {
        allowed: false,
        reason: 'global_daily_request_limit',
        message: msg.dailyRequest,
      };
    }
    if (dayActiveSeconds >= maxActiveSecondsPerDay) {
      return {
        allowed: false,
        reason: 'global_daily_cpu_limit',
        message: msg.dailyCpu,
      };
    }
    if (dayEgressBytes >= maxEgressBytesPerDay) {
      return {
        allowed: false,
        reason: 'global_daily_egress_limit',
        message: msg.dailyEgress,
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

function extractCandidateDelta(payload) {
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
  return textParts.join('');
}

function extractCandidateText(payload) {
  return extractCandidateDelta(payload).trim();
}

function extractInlineAudioPart(payload) {
  const candidates = payload?.candidates;
  if (!Array.isArray(candidates) || candidates.length === 0) return null;
  const parts = candidates[0]?.content?.parts;
  if (!Array.isArray(parts)) return null;
  for (const part of parts) {
    const inline = part?.inlineData ?? part?.inline_data;
    if (inline && typeof inline.data === 'string' && inline.data.length > 0) {
      return {
        data: inline.data,
        mimeType: String(inline.mimeType ?? inline.mime_type ?? 'audio/L16;rate=24000'),
      };
    }
  }
  return null;
}

export function createRateLimiter({
  burstPerMinute = 15,
  dailyLimitPerClient = 120,
  nowFn = () => Date.now(),
  messages = null,
} = {}) {
  const dailyMessage =
    messages?.daily ??
    'Günlük ücretsiz sohbet limitine ulaştın. İstersen Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.';
  const burstMessage =
    messages?.burst ??
    'Çok sık mesaj gönderildi. Lütfen birkaç saniye bekleyip tekrar dene.';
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
        message: dailyMessage,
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
        message: burstMessage,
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

function buildVertexUrl(projectId, location, model, { stream = false } = {}) {
  const host =
    location === 'global'
      ? 'aiplatform.googleapis.com'
      : `${location}-aiplatform.googleapis.com`;
  const suffix = stream ? ':streamGenerateContent?alt=sse' : ':generateContent';
  return (
    `https://${host}/v1/` +
    `projects/${encodeURIComponent(projectId)}/` +
    `locations/${encodeURIComponent(location)}/` +
    `publishers/google/models/${model}${suffix}`
  );
}

function buildGeminiApiUrl(model, { stream = false } = {}) {
  const suffix = stream ? ':streamGenerateContent?alt=sse' : ':generateContent';
  return `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}${suffix}`;
}

function buildGeminiApiTtsUrl(model, { stream = false } = {}) {
  const suffix = stream ? ':streamGenerateContent?alt=sse' : ':generateContent';
  return `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}${suffix}`;
}

function buildVertexTtsUrl(projectId, location, model, { stream = false } = {}) {
  const host =
    location === 'global'
      ? 'aiplatform.googleapis.com'
      : `${location}-aiplatform.googleapis.com`;
  const suffix = stream ? ':streamGenerateContent?alt=sse' : ':generateContent';
  return (
    `https://${host}/v1beta1/` +
    `projects/${encodeURIComponent(projectId)}/` +
    `locations/${encodeURIComponent(location)}/` +
    `publishers/google/models/${encodeURIComponent(model)}${suffix}`
  );
}

async function* iterateUpstreamSsePayloads(upstream, signal = null) {
  const contentType = String(upstream.headers?.get?.('content-type') ?? '').toLowerCase();
  if (!upstream.body || typeof upstream.body.getReader !== 'function') {
    const raw = await upstream.text();
    if (raw.includes('data:')) {
      for (const rawLine of raw.split(/\r?\n/)) {
        const trimmed = rawLine.trim();
        if (!trimmed.startsWith('data:')) continue;
        const payload = trimmed.slice(5).trim();
        if (!payload || payload === '[DONE]') continue;
        try {
          yield JSON.parse(payload);
        } catch {
          // Ignore malformed keepalive lines
        }
      }
      return;
    }
    const trimmed = raw.trim();
    if (trimmed) {
      try {
        yield JSON.parse(trimmed);
      } catch {
        // Ignore unparseable body
      }
    }
    return;
  }

  const reader = upstream.body.getReader();
  const decoder = new TextDecoder('utf-8');
  let buffer = '';
  let sawSsePrefix = contentType.includes('text/event-stream');
  const onAbort = () => {
    reader.cancel().catch(() => {});
  };
  if (signal) {
    if (signal.aborted) {
      onAbort();
    } else {
      signal.addEventListener('abort', onAbort, { once: true });
    }
  }

  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      if (value) {
        buffer += decoder.decode(value, { stream: true });
      }
      if (!sawSsePrefix && buffer.includes('data:')) {
        sawSsePrefix = true;
      }
      if (!sawSsePrefix) {
        continue;
      }
      let newlineIndex = buffer.indexOf('\n');
      while (newlineIndex !== -1) {
        const line = buffer.slice(0, newlineIndex).trim();
        buffer = buffer.slice(newlineIndex + 1);
        if (line.startsWith('data:')) {
          const payload = line.slice(5).trim();
          if (payload && payload !== '[DONE]') {
            try {
              yield JSON.parse(payload);
            } catch {
              // Ignore non-JSON keepalive data lines
            }
          }
        }
        newlineIndex = buffer.indexOf('\n');
      }
    }

    buffer += decoder.decode();
    const trailing = buffer.trim();
    if (!trailing) return;

    if (sawSsePrefix || trailing.includes('data:')) {
      for (const rawLine of trailing.split(/\r?\n/)) {
        const line = rawLine.trim();
        if (!line.startsWith('data:')) continue;
        const payload = line.slice(5).trim();
        if (!payload || payload === '[DONE]') continue;
        try {
          yield JSON.parse(payload);
        } catch {
          // Ignore trailing keepalive
        }
      }
    } else {
      try {
        const parsed = JSON.parse(trailing);
        if (Array.isArray(parsed)) {
          for (const item of parsed) {
            if (item && typeof item === 'object') yield item;
          }
        } else if (parsed && typeof parsed === 'object') {
          yield parsed;
        }
      } catch {
        // Ignore unparseable non-SSE body
      }
    }
  } finally {
    if (signal) {
      signal.removeEventListener('abort', onAbort);
    }
    try {
      await reader.cancel();
    } catch {
      // Ignore cancel errors on already closed streams
    }
  }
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
  ttsModel = process.env.TTS_MODEL ?? DEFAULT_TTS_MODEL,
  ttsVoiceName = process.env.TTS_VOICE_NAME ?? DEFAULT_TTS_VOICE_NAME,
  ttsStyle = process.env.TTS_STYLE ?? DEFAULT_TTS_STYLE,
  ttsUseVertex = String(process.env.TTS_USE_VERTEX ?? 'false').trim().toLowerCase() === 'true',
  ttsMp3Bitrate = resolveTtsBitrate(process.env.TTS_MP3_BITRATE),
  ttsRamCacheMb = Number(process.env.TTS_RAM_CACHE_MB ?? DEFAULT_TTS_RAM_CACHE_MB),
  ttsTimeoutMs = Number(process.env.TTS_TIMEOUT_MS ?? 35_000),
  ttsFirstChunkTimeoutMs = Number(process.env.TTS_FIRST_CHUNK_TIMEOUT_MS ?? 15_000),
  ttsHardStreamTimeoutMs = Number(process.env.TTS_HARD_STREAM_TIMEOUT_MS ?? 50_000),
  ttsBurstPerMinute = Number(process.env.TTS_BURST_PER_MINUTE ?? 4),
  ttsDailyLimitPerClient = Number(process.env.TTS_DAILY_LIMIT_PER_CLIENT ?? 25),
  ttsGlobalMaxPerMinute = Number(process.env.TTS_GLOBAL_MAX_REQUESTS_PER_MINUTE ?? 6),
  ttsGlobalMaxPerDay = Number(process.env.TTS_GLOBAL_MAX_REQUESTS_PER_DAY ?? 200),
  ttsGlobalMaxActiveSecondsPerDay = Number(process.env.TTS_GLOBAL_MAX_ACTIVE_SECONDS_PER_DAY ?? 3600),
  ttsGlobalMaxEgressMbPerDay = Number(process.env.TTS_GLOBAL_MAX_EGRESS_MB_PER_DAY ?? 60),
  ttsGlobalMaxConcurrent = Number(process.env.TTS_GLOBAL_MAX_CONCURRENT_REQUESTS ?? 3),
  transcodeAudio = transcodeAudioToMp3,
  createStreamingTranscoder = createStreamingMp3Transcoder,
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
  const ttsQuotaExhaustedMsg =
    "Günlük ücretsiz seslendirme kotası doldu. Ayarlar'dan kendi Gemini API anahtarını bağlayarak devam edebilirsin.";
  const checkTtsRateLimit = createRateLimiter({
    burstPerMinute: ttsBurstPerMinute,
    dailyLimitPerClient: ttsDailyLimitPerClient,
    nowFn,
    messages: {
      daily: ttsQuotaExhaustedMsg,
      burst: 'Çok sık seslendirme isteği gönderildi. Lütfen birkaç saniye bekleyip tekrar dene.',
    },
  });
  const ttsGlobalGuard = createGlobalQuotaGuard({
    maxPerMinute: ttsGlobalMaxPerMinute,
    maxPerDay: ttsGlobalMaxPerDay,
    maxActiveSecondsPerDay: ttsGlobalMaxActiveSecondsPerDay,
    maxEgressBytesPerDay: ttsGlobalMaxEgressMbPerDay * 1024 * 1024,
    maxConcurrent: ttsGlobalMaxConcurrent,
    nowFn,
    messages: {
      concurrent: 'Seslendirme servisi şu an yoğun, lütfen birkaç saniye sonra tekrar dene.',
      rpm: 'Dakikalık ücretsiz seslendirme kotasına ulaşıldı. Lütfen bir dakika bekleyip tekrar dene.',
      dailyRequest: ttsQuotaExhaustedMsg,
      dailyCpu: ttsQuotaExhaustedMsg,
      dailyEgress: ttsQuotaExhaustedMsg,
    },
  });
  const useGeminiApi = geminiApiKey.trim().length > 0;
  const cleanGeminiKey = geminiApiKey.trim();
  const useVertexForTts = ttsUseVertex || (!useGeminiApi && allowPaidVertex);
  const resolvedTtsBitrate = resolveTtsBitrate(ttsMp3Bitrate);
  const ttsRamCache = createInMemoryAudioCache({
    maxBytes: Math.max(0, Number.isFinite(ttsRamCacheMb) ? ttsRamCacheMb : DEFAULT_TTS_RAM_CACHE_MB) * 1024 * 1024,
    nowFn,
  });

  function computeTtsCacheKey(normalizedText) {
    return crypto
      .createHash('sha256')
      .update(
        JSON.stringify({
          model: ttsModel,
          voice: ttsVoiceName,
          style: ttsStyle,
          bitrate: resolvedTtsBitrate,
          text: normalizedText,
        }),
        'utf8',
      )
      .digest('hex');
  }

  function buildUpstreamRequestBody({
    targetCfg,
    systemInstruction,
    promptPayload,
    clampedBaseTokens,
    temperature,
    responseFormat = 'json',
  }) {
    const effectiveMaxTokens = Math.min(
      4096,
      clampedBaseTokens + targetCfg.thinkingHeadroom,
    );
    const generationConfig = {
      temperature,
      maxOutputTokens: effectiveMaxTokens,
      ...(responseFormat === 'text' ? {} : { responseMimeType: 'application/json' }),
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

    if (systemInstruction.length > 0) {
      if (useGeminiApi) {
        requestBody.system_instruction = {
          parts: [{ text: systemInstruction }],
        };
      } else {
        requestBody.systemInstruction = {
          parts: [{ text: systemInstruction }],
        };
      }
    }
    return requestBody;
  }

  async function fetchUpstream({
    targetCfg,
    systemInstruction,
    promptPayload,
    clampedBaseTokens,
    temperature,
    responseFormat = 'json',
    stream = false,
    signal,
  }) {
    const requestBody = buildUpstreamRequestBody({
      targetCfg,
      systemInstruction,
      promptPayload,
      clampedBaseTokens,
      temperature,
      responseFormat,
    });

    if (useGeminiApi) {
      return fetchImpl(buildGeminiApiUrl(targetCfg.model, { stream }), {
        method: 'POST',
        headers: {
          'x-goog-api-key': cleanGeminiKey,
          'content-type': 'application/json',
          ...(stream ? { accept: 'text/event-stream' } : {}),
        },
        body: JSON.stringify(requestBody),
        signal,
      });
    }

    const accessToken = await getAccessToken();
    return fetchImpl(buildVertexUrl(vertexProjectId, vertexLocation, targetCfg.model, { stream }), {
      method: 'POST',
      headers: {
        authorization: `Bearer ${accessToken}`,
        'content-type': 'application/json',
        ...(stream ? { accept: 'text/event-stream' } : {}),
      },
      body: JSON.stringify(requestBody),
      signal,
    });
  }

  async function callUpstream({
    targetCfg,
    systemInstruction,
    promptPayload,
    clampedBaseTokens,
    temperature,
    responseFormat = 'json',
  }) {
    const controller = new AbortController();
    const timeoutMs = Number(targetCfg.timeoutMs ?? 25_000);
    const timer = setTimeout(() => controller.abort(new Error(`upstream_timeout_${timeoutMs}ms`)), timeoutMs);
    if (typeof timer.unref === 'function') timer.unref();

    try {
      return await fetchUpstream({
        targetCfg,
        systemInstruction,
        promptPayload,
        clampedBaseTokens,
        temperature,
        responseFormat,
        stream: false,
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
        streaming: true,
        paidVertexBlocked: !allowPaidVertex,
        guards: globalGuard.snapshot(),
        tts: {
          enabled:
            useGeminiApi ||
            (ttsUseVertex && Boolean(vertexProjectId)) ||
            allowPaidVertex,
          provider: useVertexForTts ? 'vertex-ai' : 'gemini-api',
          voice: ttsVoiceName,
          streaming: true,
          bitrate: resolvedTtsBitrate,
          guards: ttsGlobalGuard.snapshot(),
          cache: ttsRamCache.snapshot(),
        },
      });
      return;
    }

    const isTtsStreamRoute = req.method === 'POST' && url.pathname === '/v1/tts/stream';
    const isTtsUnaryRoute = req.method === 'POST' && url.pathname === '/v1/tts';
    if (isTtsStreamRoute || isTtsUnaryRoute) {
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

      if (!useGeminiApi && !useVertexForTts) {
        sendJson(res, 503, {
          error: 'paid_vertex_blocked',
          message:
            'Ücretli Vertex AI güvenlik nedeniyle kapalıdır; yalnızca ücretsiz Gemini API kotası kullanılabilir.',
        });
        return;
      }

      if (useVertexForTts && !vertexProjectId) {
        sendJson(res, 500, {
          error: 'missing_backend_config',
          message: 'Seslendirme servisi henüz yapılandırılmadı.',
        });
        return;
      }

      const clientKey = extractClientKey(req);
      const ttsLimit = checkTtsRateLimit(clientKey);
      if (!ttsLimit.allowed) {
        sendJson(res, 429, {
          error: ttsLimit.reason,
          message: ttsLimit.message,
        });
        return;
      }

      const ttsLease = ttsGlobalGuard.begin();
      if (!ttsLease.allowed) {
        sendJson(res, 429, {
          error: ttsLease.reason,
          message: ttsLease.message,
        });
        return;
      }

      const ttsStartMs = nowFn();
      let ttsEgressBytes = 0;

      try {
        let body;
        try {
          body = await readJsonBody(req);
        } catch (err) {
          const status = err?.statusCode ?? 400;
          ttsEgressBytes = sendJson(res, status, {
            error: err?.message ?? 'invalid_request',
            message:
              status === 413
                ? 'İstek boyutu sınırı aşıldı.'
                : 'Geçersiz JSON isteği.',
          });
          return;
        }

        const rawText = typeof body.text === 'string' ? body.text.trim() : '';
        if (!rawText) {
          ttsEgressBytes = sendJson(res, 400, {
            error: 'missing_text',
            message: 'Seslendirilecek metin boş olamaz.',
          });
          return;
        }
        if (rawText.length > MAX_TTS_TEXT_CHARS) {
          ttsEgressBytes = sendJson(res, 400, {
            error: 'text_too_long',
            message: `Seslendirme metni en fazla ${MAX_TTS_TEXT_CHARS} karakter olabilir.`,
          });
          return;
        }

        const normalizedText = prepareTtsTranscript(rawText);
        if (!normalizedText) {
          ttsEgressBytes = sendJson(res, 400, {
            error: 'empty_transcript',
            message: 'Seslendirilecek geçerli metin bulunamadı.',
          });
          return;
        }

        const cacheKey = computeTtsCacheKey(normalizedText);
        const cached = ttsRamCache.get(cacheKey);
        if (cached) {
          ttsEgressBytes = cached.buffer.length;
          res.writeHead(200, {
            'content-type': cached.contentType,
            'content-length': cached.buffer.length,
            'cache-control': 'private, max-age=86400',
            'x-nurai-tts-cache': 'hit',
            'x-nurai-tts-voice': ttsVoiceName,
          });
          res.end(cached.buffer);
          return;
        }

        const ttsPayload = {
          contents: [
            {
              role: 'user',
              parts: [
                {
                  text: normalizedText,
                  speechMetadata: { style: ttsStyle },
                },
              ],
            },
          ],
          generationConfig: {
            responseModalities: ['AUDIO'],
            speechConfig: {
              voiceConfig: {
                prebuiltVoiceConfig: { voiceName: ttsVoiceName },
              },
            },
          },
        };

        if (isTtsStreamRoute) {
          let clientClosed = false;
          let headersSent = false;
          let activeTranscoder = null;
          const controller = new AbortController();

          const onClientClose = () => {
            if (!res.writableEnded) {
              clientClosed = true;
              controller.abort(new Error('client_disconnected'));
              activeTranscoder?.kill();
            }
          };
          res.on('close', onClientClose);

          const firstChunkTimer = setTimeout(() => {
            controller.abort(new Error(`tts_first_chunk_timeout_${ttsFirstChunkTimeoutMs}ms`));
            activeTranscoder?.kill();
          }, ttsFirstChunkTimeoutMs);
          const hardStreamTimer = setTimeout(() => {
            controller.abort(new Error(`tts_stream_deadline_${ttsHardStreamTimeoutMs}ms`));
            activeTranscoder?.kill();
          }, ttsHardStreamTimeoutMs);
          if (typeof firstChunkTimer.unref === 'function') firstChunkTimer.unref();
          if (typeof hardStreamTimer.unref === 'function') hardStreamTimer.unref();

          try {
            let upstream;
            if (useVertexForTts) {
              const accessToken = await getAccessToken();
              upstream = await fetchImpl(
                buildVertexTtsUrl(vertexProjectId, vertexLocation, ttsModel, { stream: true }),
                {
                  method: 'POST',
                  headers: {
                    authorization: `Bearer ${accessToken}`,
                    'content-type': 'application/json',
                    accept: 'text/event-stream',
                  },
                  body: JSON.stringify(ttsPayload),
                  signal: controller.signal,
                },
              );
            } else {
              upstream = await fetchImpl(
                buildGeminiApiTtsUrl(ttsModel, { stream: true }),
                {
                  method: 'POST',
                  headers: {
                    'x-goog-api-key': cleanGeminiKey,
                    'content-type': 'application/json',
                    accept: 'text/event-stream',
                  },
                  body: JSON.stringify(ttsPayload),
                  signal: controller.signal,
                },
              );
            }

            if (clientClosed) return;

            if (!upstream.ok) {
              const errText = await upstream.text().catch(() => '');
              ttsEgressBytes = sendJson(res, upstream.status === 429 ? 429 : 502, {
                error: 'tts_upstream_error',
                status: upstream.status,
                message:
                  upstream.status === 429
                    ? ttsQuotaExhaustedMsg
                    : `Seslendirme üretilemedi (HTTP ${upstream.status}).`,
                detail: errText.slice(0, 240),
              });
              return;
            }

            const cacheChunks = [];
            let cacheableBytes = 0;
            let cacheOverflow = false;

            for await (const chunkPayload of iterateUpstreamSsePayloads(upstream, controller.signal)) {
              if (clientClosed) return;
              const audioPart = extractInlineAudioPart(chunkPayload);
              if (!audioPart) continue;
              const rawChunk = Buffer.from(audioPart.data, 'base64');
              if (rawChunk.length === 0) continue;

              if (!activeTranscoder) {
                const inputIsWav = isRiffWavBuffer(rawChunk);
                const sampleRate = parseSampleRateFromMime(audioPart.mimeType, 24000);
                activeTranscoder = createStreamingTranscoder({
                  inputIsWav,
                  sampleRate,
                  bitrate: resolvedTtsBitrate,
                  onChunk: (mp3Chunk) => {
                    if (clientClosed || res.writableEnded || !mp3Chunk || mp3Chunk.length === 0) {
                      return;
                    }
                    if (!headersSent) {
                      clearTimeout(firstChunkTimer);
                      req.socket?.setNoDelay?.(true);
                      res.socket?.setNoDelay?.(true);
                      res.writeHead(200, {
                        'content-type': 'audio/mpeg',
                        'content-encoding': 'identity',
                        'cache-control': 'no-store',
                        'x-accel-buffering': 'no',
                        'x-nurai-tts-cache': 'miss',
                        'x-nurai-tts-voice': ttsVoiceName,
                      });
                      if (typeof res.flushHeaders === 'function') {
                        res.flushHeaders();
                      }
                      headersSent = true;
                    }
                    ttsEgressBytes += mp3Chunk.length;
                    res.write(mp3Chunk);
                    if (!cacheOverflow) {
                      cacheableBytes += mp3Chunk.length;
                      if (cacheableBytes <= MAX_TTS_CACHEABLE_BYTES) {
                        cacheChunks.push(mp3Chunk);
                      } else {
                        cacheOverflow = true;
                        cacheChunks.length = 0;
                      }
                    }
                  },
                });
              }

              activeTranscoder.write(rawChunk);
            }

            if (activeTranscoder) {
              if (clientClosed) {
                activeTranscoder.kill();
                return;
              }
              const ok = await activeTranscoder.end();
              if (headersSent) {
                if (!clientClosed && !res.writableEnded) {
                  res.end();
                }
                if (ok && !clientClosed && !cacheOverflow && cacheChunks.length > 0) {
                  ttsRamCache.set(cacheKey, Buffer.concat(cacheChunks), 'audio/mpeg');
                }
                return;
              }
              if (!clientClosed) {
                ttsEgressBytes = sendJson(res, 502, {
                  error: ok ? 'tts_empty_audio' : 'tts_transcoder_unavailable',
                  message: ok
                    ? 'Seslendirme servisi boş ses döndürdü.'
                    : 'Seslendirme dönüştürücüsü şu an kullanılamıyor.',
                });
              }
              return;
            }

            if (!clientClosed) {
              ttsEgressBytes = sendJson(res, 502, {
                error: 'tts_empty_audio',
                message: 'Seslendirme servisi boş ses döndürdü.',
              });
            }
            return;
          } catch (err) {
            if (clientClosed) return;
            if (headersSent) {
              activeTranscoder?.kill();
              if (!res.writableEnded) {
                res.end();
              }
              return;
            }
            ttsEgressBytes = sendJson(res, 502, {
              error: 'tts_proxy_failure',
              message: 'Seslendirme servisine şu an ulaşılamıyor.',
              detail: String(err?.message ?? '').slice(0, 160),
            });
            return;
          } finally {
            clearTimeout(firstChunkTimer);
            clearTimeout(hardStreamTimer);
            res.off('close', onClientClose);
            if (clientClosed) {
              activeTranscoder?.kill();
            }
          }
        }

        const controller = new AbortController();
        const timer = setTimeout(
          () => controller.abort(new Error(`tts_timeout_${ttsTimeoutMs}ms`)),
          ttsTimeoutMs,
        );
        if (typeof timer.unref === 'function') timer.unref();

        let upstream;
        try {
          if (useVertexForTts) {
            const accessToken = await getAccessToken();
            upstream = await fetchImpl(
              buildVertexTtsUrl(vertexProjectId, vertexLocation, ttsModel),
              {
                method: 'POST',
                headers: {
                  authorization: `Bearer ${accessToken}`,
                  'content-type': 'application/json',
                },
                body: JSON.stringify(ttsPayload),
                signal: controller.signal,
              },
            );
          } else {
            upstream = await fetchImpl(buildGeminiApiTtsUrl(ttsModel), {
              method: 'POST',
              headers: {
                'x-goog-api-key': cleanGeminiKey,
                'content-type': 'application/json',
              },
              body: JSON.stringify(ttsPayload),
              signal: controller.signal,
            });
          }
        } catch (err) {
          ttsEgressBytes = sendJson(res, 502, {
            error: 'tts_proxy_failure',
            message: 'Seslendirme servisine şu an ulaşılamıyor.',
            detail: String(err?.message ?? '').slice(0, 160),
          });
          return;
        } finally {
          clearTimeout(timer);
        }

        if (!upstream.ok) {
          const errText = await upstream.text().catch(() => '');
          ttsEgressBytes = sendJson(res, upstream.status === 429 ? 429 : 502, {
            error: 'tts_upstream_error',
            status: upstream.status,
            message:
              upstream.status === 429
                ? ttsQuotaExhaustedMsg
                : `Seslendirme üretilemedi (HTTP ${upstream.status}).`,
            detail: errText.slice(0, 240),
          });
          return;
        }

        const data = await upstream.json();
        const audioPart = extractInlineAudioPart(data);
        if (!audioPart) {
          ttsEgressBytes = sendJson(res, 502, {
            error: 'tts_empty_audio',
            message: 'Seslendirme servisi boş ses döndürdü.',
          });
          return;
        }

        const rawAudioBuffer = Buffer.from(audioPart.data, 'base64');
        if (rawAudioBuffer.length === 0) {
          ttsEgressBytes = sendJson(res, 502, {
            error: 'tts_empty_audio',
            message: 'Seslendirme verisi boş döndü.',
          });
          return;
        }

        const transcoded = await transcodeAudio(
          rawAudioBuffer,
          audioPart.mimeType,
          { bitrate: resolvedTtsBitrate },
        );
        const outBuffer = transcoded.buffer;
        ttsRamCache.set(cacheKey, outBuffer, transcoded.contentType);
        ttsEgressBytes = outBuffer.length;
        res.writeHead(200, {
          'content-type': transcoded.contentType,
          'content-length': outBuffer.length,
          'cache-control': 'private, max-age=86400',
          'x-nurai-tts-cache': 'miss',
          'x-nurai-tts-voice': ttsVoiceName,
        });
        res.end(outBuffer);
        return;
      } finally {
        ttsLease.finish({
          activeSeconds: Math.max(0, (nowFn() - ttsStartMs) / 1000),
          egressBytes: ttsEgressBytes,
        });
      }
    }

    const isStreamRoute = req.method === 'POST' && url.pathname === '/v1/stream';
    const isGenerateRoute = req.method === 'POST' && url.pathname === '/v1/generate';
    if (!isStreamRoute && !isGenerateRoute) {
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

      const responseFormat =
        String(body.responseFormat ?? 'json').trim().toLowerCase() === 'text'
          ? 'text'
          : 'json';

      const candidates = [tierCfg, ...(tierCfg.fallbacks ?? [])];
      let lastStatus = null;
      let lastErrText = '';
      let lastError = null;
      let sawEmptyOutput = false;

      if (isStreamRoute) {
        let clientClosed = false;
        let activeAbortController = null;
        const onClientClose = () => {
          if (!res.writableEnded) {
            clientClosed = true;
            activeAbortController?.abort(new Error('client_disconnected'));
          }
        };
        res.on('close', onClientClose);

        const writeSseEvent = (eventPayload) => {
          if (clientClosed || res.writableEnded) return false;
          const frame = `data: ${JSON.stringify(eventPayload)}\n\n`;
          responseBytes += Buffer.byteLength(frame);
          res.write(frame);
          return true;
        };

        try {
          for (let i = 0; i < candidates.length; i++) {
            if (clientClosed) return;
            const targetCfg = candidates[i];
            const hasMore = i < candidates.length - 1;
            const controller = new AbortController();
            activeAbortController = controller;
            const firstTokenTimeoutMs = Number(targetCfg.timeoutMs ?? 25_000);
            const hardStreamTimeoutMs = Math.min(48_000, firstTokenTimeoutMs + 25_000);
            const firstTokenTimer = setTimeout(
              () => controller.abort(new Error(`upstream_timeout_${firstTokenTimeoutMs}ms`)),
              firstTokenTimeoutMs,
            );
            const hardStreamTimer = setTimeout(
              () => controller.abort(new Error(`upstream_stream_deadline_${hardStreamTimeoutMs}ms`)),
              hardStreamTimeoutMs,
            );
            if (typeof firstTokenTimer.unref === 'function') firstTokenTimer.unref();
            if (typeof hardStreamTimer.unref === 'function') hardStreamTimer.unref();

            let headersSent = false;
            try {
              const upstream = await fetchUpstream({
                targetCfg,
                systemInstruction,
                promptPayload,
                clampedBaseTokens,
                temperature,
                responseFormat,
                stream: true,
                signal: controller.signal,
              });

              if (!upstream.ok) {
                lastStatus = upstream.status;
                lastErrText = await upstream.text().catch(() => '');
                if (RETRYABLE_UPSTREAM_STATUSES.has(upstream.status) && hasMore) {
                  continue;
                }
                break;
              }

              for await (const chunkPayload of iterateUpstreamSsePayloads(upstream, controller.signal)) {
                if (clientClosed) return;
                const delta = extractCandidateDelta(chunkPayload);
                if (!delta) continue;
                if (!headersSent) {
                  clearTimeout(firstTokenTimer);
                  req.socket?.setNoDelay?.(true);
                  res.socket?.setNoDelay?.(true);
                  res.writeHead(200, {
                    'content-type': 'text/event-stream; charset=utf-8',
                    'content-encoding': 'identity',
                    'cache-control': 'no-cache, no-store',
                    'x-accel-buffering': 'no',
                    connection: 'keep-alive',
                  });
                  if (typeof res.flushHeaders === 'function') {
                    res.flushHeaders();
                  }
                  headersSent = true;
                }
                writeSseEvent({ delta });
              }

              if (headersSent) {
                if (!clientClosed && !res.writableEnded) {
                  const doneFrame = `data: ${JSON.stringify({ done: true, tier })}\n\n`;
                  responseBytes += Buffer.byteLength(doneFrame);
                  res.end(doneFrame);
                }
                return;
              }

              sawEmptyOutput = true;
              if (!hasMore) {
                break;
              }
            } catch (err) {
              if (clientClosed) return;
              if (headersSent) {
                if (!res.writableEnded) {
                  const errFrame = `data: ${JSON.stringify({
                    error: 'stream_interrupted',
                    message: 'Bulut akışı kesildi.',
                  })}\n\n`;
                  responseBytes += Buffer.byteLength(errFrame);
                  res.end(errFrame);
                }
                return;
              }
              lastError = err;
              if (!hasMore) {
                break;
              }
            } finally {
              clearTimeout(firstTokenTimer);
              clearTimeout(hardStreamTimer);
              if (activeAbortController === controller) {
                activeAbortController = null;
              }
            }
          }
        } finally {
          res.off('close', onClientClose);
        }
      } else {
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
              responseFormat,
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
