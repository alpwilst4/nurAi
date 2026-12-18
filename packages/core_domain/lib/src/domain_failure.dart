/// Sealed domain failure hierarchy shared across bounded contexts.
sealed class DomainFailure {
  const DomainFailure(this.message);

  final String message;
}

final class IntegrityVerificationFailure extends DomainFailure {
  const IntegrityVerificationFailure(super.message);
}

final class RightsNotGrantedFailure extends DomainFailure {
  const RightsNotGrantedFailure(super.message);
}

final class CorpusNotFoundFailure extends DomainFailure {
  const CorpusNotFoundFailure(super.message);
}

final class InferenceUnavailableFailure extends DomainFailure {
  const InferenceUnavailableFailure(super.message);
}

final class InvalidModelOutputFailure extends DomainFailure {
  const InvalidModelOutputFailure(super.message);
}

final class PackageSignatureFailure extends DomainFailure {
  const PackageSignatureFailure(super.message);
}
