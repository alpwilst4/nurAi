// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../services/ai_provider_config.dart';
import '../../services/chatgpt_oauth_service.dart';
import '../../services/switchable_inference_engine.dart';
import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';

/// Unified calm Settings hub keeping appearance, language, AI chat provider
/// (Local On-Device / Sign in with ChatGPT OAuth / Optional BYOK), and offline packs tidy.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settingsController,
    this.aiProviderController,
    this.chatGptOAuthService,
    this.switchableEngine,
    this.onOpenPackManager,
  });

  final ReadingSettingsController settingsController;
  final AiProviderController? aiProviderController;
  final ChatGptOAuthService? chatGptOAuthService;
  final SwitchableInferenceEngine? switchableEngine;
  final VoidCallback? onOpenPackManager;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _oauthClientIdController =
      TextEditingController();
  final TextEditingController _byokKeyController = TextEditingController();
  final TextEditingController _byokModelController = TextEditingController();
  final Object _byokTapRegionGroupId = Object();
  final Object _oauthTapRegionGroupId = Object();

  bool _signingInChatGpt = false;
  bool _testingConnection = false;
  String? _providerStatusMessage;
  bool _providerStatusIsError = false;

  @override
  void initState() {
    super.initState();
    _syncControllersFromProvider();
  }

  void _syncControllersFromProvider() {
    final cfg = widget.aiProviderController?.value;
    if (cfg == null) return;
    _oauthClientIdController.text = cfg.openAiOAuthClientId;
    _byokKeyController.text = cfg.byokApiKey;
    _byokModelController.text = cfg.effectiveByokModel;
  }

  @override
  void dispose() {
    _oauthClientIdController.dispose();
    _byokKeyController.dispose();
    _byokModelController.dispose();
    super.dispose();
  }

  Future<void> _signInWithChatGpt() async {
    AppResponsive.dismissKeyboard();
    final provider = widget.aiProviderController;
    final oauth = widget.chatGptOAuthService;
    if (provider == null || oauth == null) return;

    final customClientId = _oauthClientIdController.text.trim();
    if (customClientId.isNotEmpty) {
      await provider.setOpenAiOAuthClientId(customClientId);
    }
    final hostId = await provider.ensureExtAgentHostId();
    final savedClientId = customClientId.isNotEmpty
        ? customClientId
        : provider.value.effectiveChatGptClientId;

    setState(() {
      _signingInChatGpt = true;
      _providerStatusMessage =
          'ChatGPT oturum penceresi açıldı. Tarayıcıda onay verdiğinde otomatik bağlanacak...';
      _providerStatusIsError = false;
    });

    final res = await oauth.signInInteractive(
      extAgentHostId: hostId,
      savedClientId: savedClientId,
    );
    if (!mounted) return;
    await res.fold(
      onSuccess: (session) async {
        await provider.saveChatGptSession(
          accessToken: session.accessToken,
          refreshToken: session.refreshToken,
          issuedClientId: session.issuedClientId,
          expiresAtUtc: session.expiresAtUtc,
          accountLabel: session.accountLabel,
          model: session.defaultModelSlug.isNotEmpty
              ? session.defaultModelSlug
              : null,
          switchToChatGpt: true,
        );
        if (!mounted) return;
        setState(() {
          _signingInChatGpt = false;
          _providerStatusMessage = session.defaultModelSlug.isNotEmpty
              ? 'ChatGPT hesabı bağlandı (model: ${session.defaultModelSlug})! Sohbet sekmesinde hemen kullanabilirsin.'
              : 'ChatGPT hesabı başarıyla bağlandı! Sohbet sekmesinde hemen kullanabilirsin.';
          _providerStatusIsError = false;
        });
      },
      onFailure: (failure) async {
        if (failure.message.contains('invalid_client')) {
          await provider.clearIssuedChatGptClientId();
        }
        if (!mounted) return;
        setState(() {
          _signingInChatGpt = false;
          _providerStatusMessage = failure.message;
          _providerStatusIsError = true;
        });
      },
    );
  }

  Future<void> _saveByok() async {
    AppResponsive.dismissKeyboard();
    final provider = widget.aiProviderController;
    if (provider == null) return;
    final key = _byokKeyController.text.trim();
    if (key.isEmpty) {
      setState(() {
        _providerStatusMessage = 'Lütfen geçerli bir API anahtarı gir.';
        _providerStatusIsError = true;
      });
      return;
    }
    await provider.saveByokConfig(
      vendor: provider.value.byokVendor,
      apiKey: key,
      model: _byokModelController.text.trim(),
      switchToByok: true,
    );
    if (!mounted) return;
    setState(() {
      _providerStatusMessage =
          '${AiProviderSettings.vendorDisplayName(provider.value.byokVendor)} anahtarı yalnızca bu cihaza kaydedildi.';
      _providerStatusIsError = false;
    });
  }

  Future<void> _testActiveConnection() async {
    AppResponsive.dismissKeyboard();
    final engine = widget.switchableEngine;
    if (engine == null) return;
    setState(() {
      _testingConnection = true;
      _providerStatusMessage = 'Bağlantı test ediliyor...';
      _providerStatusIsError = false;
    });
    final res = await engine.testActiveConnection();
    if (!mounted) return;
    res.fold(
      onSuccess: (msg) => setState(() {
        _testingConnection = false;
        _providerStatusMessage = msg;
        _providerStatusIsError = false;
      }),
      onFailure: (f) => setState(() {
        _testingConnection = false;
        _providerStatusMessage = f.message;
        _providerStatusIsError = true;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ayarlar'),
      ),
      body: ValueListenableBuilder<ReadingSettings>(
        valueListenable: widget.settingsController,
        builder: (context, settings, _) {
          return CalmContentFrame(
            maxWidth: 740,
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.fromLTRB(
                layout.horizontalPadding,
                12,
                layout.horizontalPadding,
                36,
              ),
              children: <Widget>[
                _SectionHeader(title: 'Görünüm ve Okuma'),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(layout.cardPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Renk Teması',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<AppPaletteMode>(
                            key: const Key('settings_palette_selector'),
                            showSelectedIcon: !layout.isExtraCompact,
                            segments: <ButtonSegment<AppPaletteMode>>[
                              ButtonSegment<AppPaletteMode>(
                                value: AppPaletteMode.daylightPaper,
                                icon: layout.isExtraCompact
                                    ? null
                                    : const Icon(
                                        Icons.wb_sunny_outlined,
                                        size: 18,
                                      ),
                                label: const Text(
                                  'Kâğıt',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              ButtonSegment<AppPaletteMode>(
                                value: AppPaletteMode.night,
                                icon: layout.isExtraCompact
                                    ? null
                                    : const Icon(
                                        Icons.dark_mode_outlined,
                                        size: 18,
                                      ),
                                label: const Text(
                                  'Gece',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              ButtonSegment<AppPaletteMode>(
                                value: AppPaletteMode.highContrast,
                                icon: layout.isExtraCompact
                                    ? null
                                    : const Icon(Icons.contrast, size: 18),
                                label: const Text(
                                  'Kontrast',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            selected: <AppPaletteMode>{settings.palette},
                            onSelectionChanged: (sel) {
                              if (sel.isNotEmpty) {
                                widget.settingsController.setPalette(sel.first);
                              }
                            },
                          ),
                        ),
                        const Divider(height: 28),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            Text(
                              'Yazı Boyutu',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${(settings.fontScale * 100).round()}%',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        Slider(
                          key: const Key('settings_font_slider'),
                          value: settings.fontScale,
                          min: 0.9,
                          max: 1.7,
                          divisions: 8,
                          onChanged: widget.settingsController.setFontScale,
                        ),
                        const Divider(height: 16),
                        SwitchListTile(
                          key: const Key('easy_view_toggle'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Kolay Görünüm'),
                          subtitle: const Text(
                            'Daha büyük yazılar ve geniş dokunma alanları',
                          ),
                          value: settings.easyView,
                          onChanged: (_) =>
                              widget.settingsController.toggleEasyView(),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                _SectionHeader(title: 'Kütüphane Dili'),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(layout.cardPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Kitaplar ve Arama Dili',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Kitaplar bölümünden de dilediğin an tek dokunuşla değiştirebilirsin.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<String>(
                            key: const Key('settings_language_selector'),
                            showSelectedIcon: !layout.isExtraCompact,
                            segments: const <ButtonSegment<String>>[
                              ButtonSegment<String>(
                                value: 'tr',
                                label: Text(
                                  'Türkçe',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              ButtonSegment<String>(
                                value: 'ar',
                                label: Text(
                                  'العربية',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              ButtonSegment<String>(
                                value: 'en',
                                label: Text(
                                  'English',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            selected: <String>{settings.selectedLangCode},
                            onSelectionChanged: (sel) {
                              if (sel.isNotEmpty) {
                                widget.settingsController
                                    .setSelectedLangCode(sel.first);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Modular AI Chat Provider Section
                if (widget.aiProviderController != null) ...<Widget>[
                  const SizedBox(height: 22),
                  _SectionHeader(title: 'Sohbet Motoru (AI)'),
                  const SizedBox(height: 8),
                  ValueListenableBuilder<AiProviderSettings>(
                    valueListenable: widget.aiProviderController!,
                    builder: (context, aiCfg, _) {
                      return _buildAiProviderCard(context, theme, aiCfg);
                    },
                  ),
                ],

                const SizedBox(height: 22),
                _SectionHeader(title: 'Çevrimdışı Kütüphane ve Yapay Zekâ'),
                const SizedBox(height: 8),
                Card(
                  child: Column(
                    children: <Widget>[
                      if (widget.onOpenPackManager != null)
                        ListTile(
                          key: const Key('home_pack_manager_button'),
                          leading: Icon(
                            Icons.download_for_offline_outlined,
                            color: theme.colorScheme.primary,
                          ),
                          title: const Text('Paketler ve Cihaz İçi AI'),
                          subtitle: const Text(
                            'Yüklü külliyat paketi, yerel model ve güncellemeler',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: widget.onOpenPackManager,
                        ),
                      const Divider(height: 1),
                      ListTile(
                        leading: Icon(
                          Icons.verified_user_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        title: const Text('Gizlilik ve Kaynak Güvencesi'),
                        subtitle: const Text(
                          'Külliyat araması, SHA-256 doğrulama ve güvenlik duvarı her zaman cihazda çalışır; yer imlerin ve notların asla dışarı gönderilmez.',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildAiProviderCard(
    BuildContext context,
    ThemeData theme,
    AiProviderSettings aiCfg,
  ) {
    final provider = widget.aiProviderController!;
    final layout = AppResponsive.of(context);
    return Card(
      child: Padding(
        padding: EdgeInsets.all(layout.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Sohbet yanıtlarını hangi motor üretsin?',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Hangi motoru seçersen seç, tüm yanıtlar yalnızca doğrulanmış Risale-i Nur pasajlarına dayandırılır.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<AiProviderMode>(
                key: const Key('settings_ai_mode_selector'),
                showSelectedIcon: !layout.isExtraCompact,
                segments: const <ButtonSegment<AiProviderMode>>[
                  ButtonSegment<AiProviderMode>(
                    value: AiProviderMode.localOnDevice,
                    label: Text(
                      'Cihaz İçi',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment<AiProviderMode>(
                    value: AiProviderMode.chatGptOAuth,
                    label: Text(
                      'ChatGPT',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment<AiProviderMode>(
                    value: AiProviderMode.byokApiKey,
                    label: Text(
                      'Anahtarım',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: <AiProviderMode>{aiCfg.mode},
                onSelectionChanged: (sel) {
                  if (sel.isNotEmpty) {
                    AppResponsive.dismissKeyboard();
                    setState(() => _providerStatusMessage = null);
                    provider.setMode(sel.first);
                  }
                },
              ),
            ),
            const SizedBox(height: 14),
            if (aiCfg.mode == AiProviderMode.localOnDevice) ...<Widget>[
              Text(
                'Tamamen çevrimdışı, ücretsiz ve gizli yerel model kullanılır (Gemma 3 / Qwen GGUF). Soruların cihazdan çıkmaz.',
                style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
              ),
            ] else if (aiCfg.mode == AiProviderMode.chatGptOAuth) ...<Widget>[
              Text(
                'Resmî "Sign in with ChatGPT" (OAuth 2.0 + PKCE) akışıyla ChatGPT Plus/Pro/Go kotanı bağlayabilirsin. Şifre veya tarayıcı çerezi asla istenmez; oturum belirteci yalnızca bu cihazda saklanır.',
                style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
              ),
              const SizedBox(height: 10),
              if (aiCfg.isChatGptConnected) ...<Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            aiCfg.chatGptAccountLabel.isNotEmpty
                                ? 'Bağlı hesap: ${aiCfg.chatGptAccountLabel}'
                                : 'ChatGPT hesabı bağlı',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    TextButton(
                      onPressed: () async {
                        await provider.disconnectChatGpt();
                        if (!mounted) return;
                        setState(() {
                          _providerStatusMessage = 'ChatGPT bağlantısı kesildi.';
                          _providerStatusIsError = false;
                        });
                      },
                      child: const Text('Bağlantıyı Kes'),
                    ),
                  ],
                ),
              ] else ...<Widget>[
                TapRegion(
                  groupId: _oauthTapRegionGroupId,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          FilledButton.icon(
                            key: const Key('settings_chatgpt_signin_button'),
                            onPressed:
                                _signingInChatGpt ? null : _signInWithChatGpt,
                            icon: const Icon(
                              Icons.open_in_browser_rounded,
                              size: 18,
                            ),
                            label: Text(
                              _signingInChatGpt
                                  ? 'ChatGPT penceresi bekleniyor...'
                                  : 'ChatGPT Penceresini Aç ve Bağlan',
                            ),
                          ),
                          if (_signingInChatGpt)
                            TextButton(
                              onPressed: () => widget.chatGptOAuthService
                                  ?.cancelPendingSignIn(),
                              child: const Text('Vazgeç'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding:
                            const EdgeInsets.only(top: 6, bottom: 4),
                        shape: const Border(),
                        title: Text(
                          'Gelişmiş: Özel OAuth Client ID (isteğe bağlı)',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                        children: <Widget>[
                          TextField(
                            key: const Key('settings_openai_client_id_input'),
                            controller: _oauthClientIdController,
                            groupId: _oauthTapRegionGroupId,
                            autofocus: false,
                            textInputAction: TextInputAction.done,
                            onTapOutside: (_) =>
                                AppResponsive.dismissKeyboard(),
                            onSubmitted: (_) => AppResponsive.dismissKeyboard(),
                            decoration: const InputDecoration(
                              labelText: 'Özel OpenAI OAuth Client ID',
                              hintText: 'Boş bırakılırsa otomatik kayıt kullanılır',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ] else ...<Widget>[
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<ByokVendor>(
                  key: const Key('settings_byok_vendor_selector'),
                  showSelectedIcon: !layout.isExtraCompact,
                  segments: const <ButtonSegment<ByokVendor>>[
                    ButtonSegment<ByokVendor>(
                      value: ByokVendor.gemini,
                      label: Text(
                        'Gemini',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ButtonSegment<ByokVendor>(
                      value: ByokVendor.openAi,
                      label: Text(
                        'OpenAI',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ButtonSegment<ByokVendor>(
                      value: ByokVendor.claude,
                      label: Text(
                        'Claude',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  selected: <ByokVendor>{aiCfg.byokVendor},
                  onSelectionChanged: (sel) {
                    if (sel.isEmpty) return;
                    AppResponsive.dismissKeyboard();
                    final next = sel.first;
                    provider.saveByokConfig(
                      vendor: next,
                      apiKey: _byokKeyController.text.trim(),
                      model: AiProviderSettings.defaultModelFor(next),
                      switchToByok: true,
                    );
                    _byokModelController.text =
                        AiProviderSettings.defaultModelFor(next);
                  },
                ),
              ),
              const SizedBox(height: 10),
              Text(
                switch (aiCfg.byokVendor) {
                  ByokVendor.gemini =>
                    'Google AI Studio üzerinden ücretsiz kişisel Gemini API anahtarı alıp hemen bağlayabilirsin.',
                  ByokVendor.openAi =>
                    'OpenAI Platform API anahtarını cihazdaki yerel kasaya ekleyebilirsin.',
                  ByokVendor.claude =>
                    'Not: Anthropic kuralları gereği Claude tüketici aboneliği değil, yalnızca resmî Console API anahtarı desteklenir.',
                },
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 10),
              TapRegion(
                groupId: _byokTapRegionGroupId,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    TextField(
                      key: const Key('settings_byok_key_input'),
                      controller: _byokKeyController,
                      groupId: _byokTapRegionGroupId,
                      autofocus: false,
                      obscureText: true,
                      textInputAction: TextInputAction.next,
                      onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                      decoration: InputDecoration(
                        labelText:
                            '${AiProviderSettings.vendorDisplayName(aiCfg.byokVendor)} API Anahtarı',
                        hintText: 'Yalnızca bu cihazda saklanır',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('settings_byok_model_input'),
                      controller: _byokModelController,
                      groupId: _byokTapRegionGroupId,
                      autofocus: false,
                      textInputAction: TextInputAction.done,
                      onTapOutside: (_) => AppResponsive.dismissKeyboard(),
                      onSubmitted: (_) => _saveByok(),
                      decoration: const InputDecoration(
                        labelText: 'Model Adı',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton(
                          key: const Key('settings_byok_save_button'),
                          onPressed: _saveByok,
                          child: const Text('Kaydet'),
                        ),
                        if (aiCfg.isByokConfigured)
                          OutlinedButton(
                            onPressed: () async {
                              AppResponsive.dismissKeyboard();
                              await provider.clearByokKey();
                              _byokKeyController.clear();
                              if (!mounted) return;
                              setState(() {
                                _providerStatusMessage =
                                    'API anahtarı silindi.';
                                _providerStatusIsError = false;
                              });
                            },
                            child: const Text('Anahtarı Sil'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
            if (widget.switchableEngine != null) ...<Widget>[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('settings_test_ai_button'),
                onPressed: _testingConnection ? null : _testActiveConnection,
                icon: const Icon(Icons.bolt_rounded, size: 18),
                label: Text(
                  _testingConnection ? 'Test ediliyor...' : 'Bağlantıyı Test Et',
                ),
              ),
            ],
            if (_providerStatusMessage != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                _providerStatusMessage!,
                key: const Key('settings_ai_status_text'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _providerStatusIsError
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.9,
        ),
      ),
    );
  }
}
