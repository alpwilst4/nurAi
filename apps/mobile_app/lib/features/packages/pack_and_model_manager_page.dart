// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../services/native_device_runtime_bridge.dart';
import '../../services/pack_and_model_manager.dart';
import '../../theme/app_theme.dart';
import '../../theme/responsive_layout.dart';

/// Dedicated Offline Pack & Local AI Model Manager screen (PDF Section 13 & 14).
class PackAndModelManagerPage extends StatefulWidget {
  const PackAndModelManagerPage({
    super.key,
    required this.manager,
  });

  final PackAndModelManager manager;

  @override
  State<PackAndModelManagerPage> createState() =>
      _PackAndModelManagerPageState();
}

class _PackAndModelManagerPageState extends State<PackAndModelManagerPage> {
  DeviceTelemetrySnapshot? _telemetry;
  NativeRuntimeCapabilities? _capabilities;
  List<InstalledModelSummary> _models = const <InstalledModelSummary>[];
  bool _wifiOnly = true;
  bool _checkingUpdate = false;
  bool _checkingModel = false;
  String? _statusMessage;
  String? _modelStatusMessage;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final models = widget.manager.listInstalledModels();
    final telemetry = await widget.manager.inspectDevice();
    if (!mounted) return;
    setState(() {
      _telemetry = telemetry;
      _models = models;
    });

    final capabilities = await widget.manager.inspectRuntimeCapabilities();
    if (!mounted) return;
    setState(() {
      _capabilities = capabilities;
    });
  }

  Future<void> _checkCorpusUpdate() async {
    setState(() {
      _checkingUpdate = true;
      _statusMessage = 'İmzalı manifest kontrol ediliyor...';
    });

    final res = await widget.manager.checkAndDownloadCorpusUpdate(
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _statusMessage = 'Parça indiriliyor ve doğrulanıyor: $done / $total';
        });
      },
    );

    if (!mounted) return;
    setState(() {
      _checkingUpdate = false;
      _statusMessage = res.fold(
        onSuccess: (msg) => msg,
        onFailure: (f) => 'Güncelleme hatası: ${f.message}',
      );
    });
  }

  Future<void> _checkModelUpdate() async {
    setState(() {
      _checkingModel = true;
      _modelStatusMessage = 'İmzalı AI model manifestosu doğrulanıyor...';
    });

    final res = await widget.manager.checkAndDownloadModelUpdate(
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _modelStatusMessage = 'Model parçası indiriliyor: $done / $total';
        });
      },
    );

    await _loadState();
    if (!mounted) return;
    setState(() {
      _checkingModel = false;
      _modelStatusMessage = res.fold(
        onSuccess: (msg) => msg,
        onFailure: (f) => 'Model indirme hatası: ${f.message}',
      );
    });
  }

  Future<void> _deleteModel(InstalledModelSummary model) async {
    await widget.manager.deleteInstalledModel(model.path);
    await _loadState();
    if (!mounted) return;
    setState(() {
      _statusMessage = 'Yerel model silindi: ${model.fileName}';
    });
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = AppResponsive.of(context);
    final pack = widget.manager.activePackSummary;
    final telemetry = _telemetry;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Paketler ve Cihaz İçi AI'),
      ),
      body: SafeArea(
        top: false,
        child: CalmContentFrame(
          maxWidth: 780,
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: layout.pagePadding.copyWith(
              bottom: layout.pagePadding.bottom +
                  MediaQuery.paddingOf(context).bottom +
                  16,
            ),
            children: <Widget>[
            Card(
              child: Padding(
                padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'AKTİF İMZALI KÜLLİYAT PAKETİ',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${pack.packId} (v${pack.manifestVersion} · ${pack.langCode.toUpperCase()})',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text('Boyut: ${_formatBytes(pack.fileSizeBytes)}'),
                  Text(
                    'Anlamsal Vektör Motoru: ${pack.embeddingRevisions.isEmpty ? 'FTS5 + Durum Grafiği' : pack.embeddingRevisions.join(', ')}',
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Büyük indirmeleri yalnızca Wi-Fi ile yap'),
                    value: _wifiOnly,
                    onChanged: (v) => setState(() => _wifiOnly = v),
                  ),
                  FilledButton.icon(
                    key: const Key('check_pack_update_button'),
                    onPressed: _checkingUpdate ? null : _checkCorpusUpdate,
                    icon: const Icon(Icons.system_update_alt),
                    label: Text(
                      _checkingUpdate
                          ? 'Kontrol Ediliyor...'
                          : 'İmzalı Paket Güncellemesini Denetle',
                    ),
                  ),
                  if (_statusMessage != null) ...<Widget>[
                    const SizedBox(height: 10),
                    Text(
                      _statusMessage!,
                      key: const Key('pack_manager_status_text'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'CİHAZ DONANIM PROFİLİ VE YEREL AI MODELİ',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (telemetry == null)
                    const LinearProgressIndicator()
                  else ...<Widget>[
                    Text(
                      'Toplam RAM: ${(telemetry.totalRamMb / 1024).toStringAsFixed(1)} GB '
                      '(Kullanılabilir: ${telemetry.availableRamMb} MB)',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text('Önerilen Çalışma Modu: ${telemetry.recommendedModelLabel}'),
                    Text(
                      'Termal Baskı: ${telemetry.isThermallyThrottled ? 'Yüksek (Kaynak Modu Zorunlu)' : 'Normal'} · '
                      'Pil: %${telemetry.batteryPercent}',
                    ),
                    if (_capabilities != null) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        'Yerel Motor Bağlantısı: ${_capabilities!.summaryLabel}',
                        key: const Key('runtime_capabilities_text'),
                      ),
                    ],
                  ],
                  const Divider(height: 24),
                  Text(
                    'Yüklü Yerel Model Dosyaları (.litertlm / .gguf)',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_models.isEmpty)
                    const Text(
                      'Henüz yerel AI ağırlık dosyası indirilmedi. Uygulama şu an %100 çevrimdışı '
                      'SHA-256 doğrulamalı Kaynak ve Editör Kartı Modunda güvenle çalışıyor.',
                    )
                  else
                    ..._models.map(
                      (m) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.memory),
                        title: Text(m.fileName),
                        subtitle: Text(
                          '${m.engineKind} · ${_formatBytes(m.sizeBytes)}',
                        ),
                        trailing: IconButton(
                          tooltip: 'Modeli Kaldır',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _deleteModel(m),
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    key: const Key('check_model_update_button'),
                    onPressed: _checkingModel ? null : _checkModelUpdate,
                    icon: const Icon(Icons.download_for_offline_outlined),
                    label: Text(
                      _checkingModel
                          ? 'Model Denetleniyor...'
                          : 'İmzalı AI Modelini Denetle / İndir (GGUF)',
                    ),
                  ),
                  if (_modelStatusMessage != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      _modelStatusMessage!,
                      key: const Key('model_manager_status_text'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: EdgeInsets.all(layout.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'SUNUCU VE GİZLİLİK DURUMU',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.manager.endpoints.isCloudProxyConfigured
                        ? 'Bulut AI Proxy: Etkin (Ücretsiz Kota Korumalı · İsteğe Bağlı)'
                        : 'Bulut AI Gönderimi: Kapalı (%100 Cihaz İçi)',
                  ),
                  Text(
                    'Manifest Sunucusu: ${widget.manager.endpoints.manifestBaseUri?.toString() ?? 'Kapalı (Salt Çevrimdışı)'}',
                  ),
                  Text(
                    'R2 Dosya CDN: ${widget.manager.endpoints.cdnBaseUri?.toString() ?? 'Kapalı (Salt Çevrimdışı)'}',
                  ),
                  Text(
                    'E2EE Kasa Eşleme: ${widget.manager.endpoints.e2eeSyncBaseUri?.toString() ?? 'Yalnızca Yerel Şifreli Yedek'}',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
      ),
    );
  }
}
