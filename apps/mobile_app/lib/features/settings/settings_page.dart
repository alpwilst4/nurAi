// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// Unified calm Settings hub keeping technical controls (theme, typography, language,
/// Easy View, offline packs & local AI) out of primary reading and Q&A surfaces.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.settingsController,
    this.onOpenPackManager,
  });

  final ReadingSettingsController settingsController;
  final VoidCallback? onOpenPackManager;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ayarlar'),
      ),
      body: ValueListenableBuilder<ReadingSettings>(
        valueListenable: settingsController,
        builder: (context, settings, _) {
          return CalmContentFrame(
            maxWidth: 720,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              children: <Widget>[
                _SectionHeader(title: 'Görünüm ve Okuma'),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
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
                            segments: const <ButtonSegment<AppPaletteMode>>[
                              ButtonSegment<AppPaletteMode>(
                                value: AppPaletteMode.daylightPaper,
                                icon: Icon(Icons.wb_sunny_outlined, size: 18),
                                label: Text('Kâğıt'),
                              ),
                              ButtonSegment<AppPaletteMode>(
                                value: AppPaletteMode.night,
                                icon: Icon(Icons.dark_mode_outlined, size: 18),
                                label: Text('Gece'),
                              ),
                              ButtonSegment<AppPaletteMode>(
                                value: AppPaletteMode.highContrast,
                                icon: Icon(Icons.contrast, size: 18),
                                label: Text('Kontrast'),
                              ),
                            ],
                            selected: <AppPaletteMode>{settings.palette},
                            onSelectionChanged: (sel) {
                              if (sel.isNotEmpty) {
                                settingsController.setPalette(sel.first);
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
                          onChanged: settingsController.setFontScale,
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
                          onChanged: (_) => settingsController.toggleEasyView(),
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
                    padding: const EdgeInsets.all(16),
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
                          'Kitaplar bölümünden de dilediğiniz an tek dokunuşla değiştirebilirsiniz.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<String>(
                            key: const Key('settings_language_selector'),
                            segments: const <ButtonSegment<String>>[
                              ButtonSegment<String>(
                                value: 'tr',
                                label: Text('Türkçe'),
                              ),
                              ButtonSegment<String>(
                                value: 'ar',
                                label: Text('العربية'),
                              ),
                              ButtonSegment<String>(
                                value: 'en',
                                label: Text('English'),
                              ),
                            ],
                            selected: <String>{settings.selectedLangCode},
                            onSelectionChanged: (sel) {
                              if (sel.isNotEmpty) {
                                settingsController.setSelectedLangCode(sel.first);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                _SectionHeader(title: 'Çevrimdışı Kütüphane ve Yapay Zekâ'),
                const SizedBox(height: 8),
                Card(
                  child: Column(
                    children: <Widget>[
                      if (onOpenPackManager != null)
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
                          onTap: onOpenPackManager,
                        ),
                      const Divider(height: 1),
                      ListTile(
                        leading: Icon(
                          Icons.verified_user_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        title: const Text('Gizlilik ve Kaynak Güvencesi'),
                        subtitle: const Text(
                          'Sorularınız ve notlarınız cihazınızdan çıkmaz; tüm yanıtlar yalnızca doğrulanmış Risale-i Nur pasajlarına dayanır.',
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
