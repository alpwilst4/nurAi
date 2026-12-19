import 'dart:convert';

import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../services/edge_worker_http_clients.dart';
import '../../theme/responsive_layout.dart';

/// Opt-in Zero-PII Citation / Edition Error Report dialog (PDF Section 10).
/// Displays the exact minimal JSON payload before user confirmation and blocks
/// emails, phone numbers, TCKN, or URLs client-side before any network send.
Future<void> showZeroPiiFeedbackDialog({
  required BuildContext context,
  required Passage passage,
  ZeroPiiFeedbackClientPort? feedbackClient,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _ZeroPiiFeedbackDialogContent(
      passage: passage,
      messenger: ScaffoldMessenger.of(context),
      feedbackClient: feedbackClient,
    ),
  );
}

class _ZeroPiiFeedbackDialogContent extends StatefulWidget {
  const _ZeroPiiFeedbackDialogContent({
    required this.passage,
    required this.messenger,
    this.feedbackClient,
  });

  final Passage passage;
  final ScaffoldMessengerState messenger;
  final ZeroPiiFeedbackClientPort? feedbackClient;

  @override
  State<_ZeroPiiFeedbackDialogContent> createState() =>
      _ZeroPiiFeedbackDialogContentState();
}

class _ZeroPiiFeedbackDialogContentState
    extends State<_ZeroPiiFeedbackDialogContent> {
  final TextEditingController _noteController = TextEditingController();
  String _selectedCategory = 'typo_ocr';
  String? _piiError;

  static final RegExp _emailRegex =
      RegExp(r'[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}', caseSensitive: false);
  static final RegExp _phoneRegex = RegExp(r'(?:\+?\d[\d\s-]{8,14}\d)');
  static final RegExp _tcknRegex = RegExp(r'\b[1-9]\d{10}\b');
  static final RegExp _urlRegex =
      RegExp(r'https?://\S+', caseSensitive: false);

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  String? _validateNote(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Kısa teknik not girin (en fazla 240 karakter).';
    }
    if (trimmed.length > 240) return 'Not 240 karakteri geçemez.';
    if (_emailRegex.hasMatch(trimmed) ||
        _phoneRegex.hasMatch(trimmed) ||
        _tcknRegex.hasMatch(trimmed) ||
        _urlRegex.hasMatch(trimmed)) {
      return 'Kişisel veri (e-posta, telefon, TCKN veya bağlantı) içerdiği için engellendi.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final previewPayload = const JsonEncoder.withIndent('  ').convert(
      <String, String>{
        'edition_id': widget.passage.editionId,
        'passage_id': widget.passage.id.value,
        'issue_category': _selectedCategory,
        'short_technical_note': _noteController.text.trim(),
      },
    );

    return KeyboardDismissScope(
      child: AlertDialog(
        title: const Text('Hata Bildir (Kişisel Verisiz · Önizleme)'),
        content: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'Yalnızca aşağıdaki asgari teknik bilgiler cihazınızda kaydedilir/onayınızla iletilir. '
                'Kişisel notlarınız, anlattığınız olay ve kimliğiniz kesinlikle eklenmez.',
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _selectedCategory,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Hata Türü'),
                items: const <DropdownMenuItem<String>>[
                  DropdownMenuItem(
                    value: 'typo_ocr',
                    child: Text('Dizgi / OCR Hatası'),
                  ),
                  DropdownMenuItem(
                    value: 'citation_mismatch',
                    child: Text('Kaynak / Sayfa Uyuşmazlığı'),
                  ),
                  DropdownMenuItem(
                    value: 'lexicon_error',
                    child: Text('Lügat Hatası'),
                  ),
                  DropdownMenuItem(
                    value: 'translation_mismatch',
                    child: Text('Tercüme / Hizalama Farkı'),
                  ),
                  DropdownMenuItem(
                    value: 'bridge_card_issue',
                    child: Text('Konu Kartı Düzeltmesi'),
                  ),
                ],
                onChanged: (v) {
                  AppResponsive.dismissKeyboard();
                  if (v != null) setState(() => _selectedCategory = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('feedback_note_input'),
                controller: _noteController,
                autofocus: false,
                maxLength: 240,
                minLines: 2,
                maxLines: 3,
                onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                onChanged: (_) => setState(() => _piiError = null),
                decoration: InputDecoration(
                  labelText: 'Kısa Teknik Açıklama',
                  hintText: 'Ör. Sayfa numarası 12 yerine 13 olmalı.',
                  errorText: _piiError,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Gönderilecek Veri Önizlemesi:',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  previewPayload,
                  key: const Key('feedback_json_preview'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              AppResponsive.dismissKeyboard();
              Navigator.of(context).pop();
            },
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            key: const Key('feedback_confirm_button'),
            onPressed: () async {
              AppResponsive.dismissKeyboard();
              final err = _validateNote(_noteController.text);
            if (err != null) {
              setState(() => _piiError = err);
              return;
            }
            final note = _noteController.text.trim();
            final client = widget.feedbackClient;
            var confirmationMessage =
                'Kişisel verisiz hata kaydı onaylandı (${widget.passage.id.value}).';
            if (client != null) {
              final res = await client.submitFeedback(
                editionId: widget.passage.editionId,
                passageId: widget.passage.id.value,
                issueCategory: _selectedCategory,
                shortTechnicalNote: note,
                appVersion: '1.0.0+1',
              );
              confirmationMessage = res.fold(
                onSuccess: (ok) => ok.message,
                onFailure: (f) => f.message,
              );
            }
            if (!context.mounted) return;
            Navigator.of(context).pop();
            widget.messenger.showSnackBar(
              SnackBar(content: Text(confirmationMessage)),
            );
          },
          child: const Text('Önizledim, Onayla'),
        ),
      ],
      ),
    );
  }
}
