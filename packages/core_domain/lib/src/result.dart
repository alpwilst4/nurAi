/// Functional Result type eliminating unchecked exceptions across Clean Architecture boundaries.
sealed class Result<T, F> {
  const Result();

  bool get isSuccess => this is Success<T, F>;
  bool get isFailure => this is FailureResult<T, F>;

  R fold<R>({
    required R Function(T value) onSuccess,
    required R Function(F failure) onFailure,
  }) {
    return switch (this) {
      Success<T, F>(:final value) => onSuccess(value),
      FailureResult<T, F>(:final failure) => onFailure(failure),
    };
  }
}

final class Success<T, F> extends Result<T, F> {
  const Success(this.value);

  final T value;
}

final class FailureResult<T, F> extends Result<T, F> {
  const FailureResult(this.failure);

  final F failure;
}
