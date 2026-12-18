import type { PrivacySafeFeedbackReport } from '@nurai/shared-contracts';
import { validateZeroPiiFeedback } from '../domain/zero_pii_validator.ts';

export interface FeedbackSinkPort {
  recordAccepted(report: PrivacySafeFeedbackReport): Promise<void>;
}

export interface FeedbackHttpResult {
  readonly status: number;
  readonly body: Record<string, unknown>;
}

export class SubmitFeedbackUseCase {
  readonly #sink: FeedbackSinkPort;

  constructor(sink: FeedbackSinkPort) {
    this.#sink = sink;
  }

  async execute(rawBody: unknown): Promise<FeedbackHttpResult> {
    const validation = validateZeroPiiFeedback(rawBody);
    if (!validation.ok) {
      return {
        status: 400,
        body: { error: validation.reason },
      };
    }

    await this.#sink.recordAccepted(validation.report);
    return {
      status: 202,
      body: { accepted: true, passage_id: validation.report.passage_id },
    };
  }
}
