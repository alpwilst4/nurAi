// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:learning_domain/learning_domain.dart';

import '../../theme/responsive_layout.dart';

/// Shared modal bottom sheet allowing users to customize the 3 daily on-device
/// notification slots (morning / midday / evening streak warning).
Future<void> showLearningNotificationSheet({
  required BuildContext context,
  required NotificationScheduleSettings initialSettings,
  required ValueChanged<NotificationScheduleSettings> onSave,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _LearningNotificationSheetBody(
      initialSettings: initialSettings,
      onSave: onSave,
    ),
  );
}

class _LearningNotificationSheetBody extends StatefulWidget {
  const _LearningNotificationSheetBody({
    required this.initialSettings,
    required this.onSave,
  });

  final NotificationScheduleSettings initialSettings;
  final ValueChanged<NotificationScheduleSettings> onSave;

  @override
  State<_LearningNotificationSheetBody> createState() =>
      _LearningNotificationSheetBodyState();
}

class _LearningNotificationSheetBodyState
    extends State<_LearningNotificationSheetBody> {
  late NotificationScheduleSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings;
  }

  void _updateAndPersist(NotificationScheduleSettings next) {
    setState(() => _settings = next);
    widget.onSave(next);
  }

  Future<void> _pickTime(int index) async {
    final slot = _settings.slots[index];
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: slot.hour, minute: slot.minute),
    );
    if (picked == null || !mounted) return;
    final nextSlots = List<NotificationSlot>.from(_settings.slots);
    nextSlots[index] = slot.copyWith(hour: picked.hour, minute: picked.minute);
    _updateAndPersist(_settings.copyWith(slots: nextSlots));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: layout.modalMaxHeight(fraction: 0.85)),
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(
          layout.horizontalPadding,
          4,
          layout.horizontalPadding,
          24,
        ),
        children: <Widget>[
          Text(
            'Günlük Hatırlatma Bildirimleri',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Tüm bildirimler yalnızca bu cihazda zamanlanır (sunucusuz). Günlük 5 soruluk dersi bitirdiğinde o günün kalan hatırlatmaları otomatik iptal edilir.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: SwitchListTile(
              key: const Key('notif_master_switch'),
              title: const Text(
                'Günlük Öğrenme Hatırlatmaları',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                _settings.masterEnabled ? 'Etkin' : 'Kapalı',
              ),
              value: _settings.masterEnabled,
              onChanged: (value) => _updateAndPersist(
                _settings.copyWith(masterEnabled: value),
              ),
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _settings.slots.length; i++) ...<Widget>[
            Card(
              child: ListTile(
                enabled: _settings.masterEnabled,
                leading: Icon(
                  _iconForSlot(_settings.slots[i].slotId),
                  color: _settings.masterEnabled && _settings.slots[i].enabled
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outline,
                ),
                title: Text(
                  _settings.slots[i].labelTr,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(_settings.slots[i].titleTr),
                trailing: Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    TextButton(
                      key: Key('notif_time_btn_${_settings.slots[i].slotId}'),
                      onPressed: _settings.masterEnabled
                          ? () => _pickTime(i)
                          : null,
                      child: Text(
                        _settings.slots[i].formattedTime,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Switch(
                      key: Key('notif_slot_switch_${_settings.slots[i].slotId}'),
                      value: _settings.slots[i].enabled,
                      onChanged: _settings.masterEnabled
                          ? (val) {
                              final nextSlots =
                                  List<NotificationSlot>.from(_settings.slots);
                              nextSlots[i] =
                                  nextSlots[i].copyWith(enabled: val);
                              _updateAndPersist(
                                _settings.copyWith(slots: nextSlots),
                              );
                            }
                          : null,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 8),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Tamam'),
          ),
        ],
      ),
    );
  }

  static IconData _iconForSlot(String slotId) {
    return switch (slotId) {
      'morning' => Icons.wb_sunny_outlined,
      'midday' => Icons.light_mode_outlined,
      _ => Icons.local_fire_department_outlined,
    };
  }
}
