import type { PrivacySafeFeedbackReport } from '@nurai/shared-contracts';
import {
  SubmitFeedbackUseCase,
  type FeedbackSinkPort,
} from '../application/submit_feedback_use_case.ts';

interface R2PutBucketLike {
  put(key: string, value: string): Promise<void>;
}

export interface FeedbackWorkerEnv {
  readonly FEEDBACK_ARCHIVE_R2?: R2PutBucketLike;
}

class R2ZeroPiiFeedbackSink implements FeedbackSinkPort {
  readonly #bucket?: R2PutBucketLike;

  constructor(bucket?: R2PutBucketLike) {
    this.#bucket = bucket;
  }

  async recordAccepted(report: PrivacySafeFeedbackReport): Promise<void> {
    if (!this.#bucket) return;
    const now = new Date();
    const day = now.toISOString().slice(0, 10);
    const id = crypto.randomUUID();
    const key = `feedback/${day}/${report.issue_category}/${id}.json`;
    await this.#bucket.put(
      key,
      JSON.stringify({
        ...report,
        received_at_utc: now.toISOString(),
      }),
    );
  }
}

export default {
  async fetch(
    request: Request,
    env?: FeedbackWorkerEnv,
  ): Promise<Response> {
    const url = new URL(request.url);
    if (request.method === 'GET' && url.pathname === '/health') {
      return Response.json({ status: 'ok', service: 'feedback-intake-worker' });
    }

    if (request.method !== 'POST') {
      return Response.json({ error: 'method_not_allowed' }, { status: 405 });
    }

    if (url.pathname !== '/v1/feedback') {
      return Response.json({ error: 'not_found' }, { status: 404 });
    }

    let payload: unknown;
    try {
      payload = await request.json();
    } catch {
      return Response.json({ error: 'invalid_json' }, { status: 400 });
    }

    try {
      const useCase = new SubmitFeedbackUseCase(
        new R2ZeroPiiFeedbackSink(env?.FEEDBACK_ARCHIVE_R2),
      );
      const result = await useCase.execute(payload);
      return Response.json(result.body, { status: result.status });
    } catch (error) {
      console.error(
        JSON.stringify({
          message: 'feedback_intake_worker_error',
          path: url.pathname,
          error: error instanceof Error ? error.message : String(error),
        }),
      );
      return Response.json({ error: 'internal_error' }, { status: 500 });
    }
  },
};
