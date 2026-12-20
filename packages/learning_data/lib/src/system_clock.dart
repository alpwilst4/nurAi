import 'package:learning_domain/learning_domain.dart';

/// Real device clock implementing [ClockPort].
final class SystemClock implements ClockPort {
  const SystemClock();

  @override
  DateTime nowLocal() => DateTime.now();

  @override
  DateTime nowUtc() => DateTime.now().toUtc();

  @override
  String formatLocalDate(DateTime local) {
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
