# Risale-i Nur AI — Monorepo ve Mimari Altyapı

> **Kaynak Gösteren, %100 Cihaz İçi, Sıfır Dış Fikirli Dijital Kütüphane ve Olay-Bazlı Risale-i Nur Rehberi**

Bu depo; **Clean Architecture**, **SOLID prensipleri** ve **Serverless Edge Mikroservisler** üzerine kurulmuş, milyon kullanıcıda dahi ultra-ekonomik (~ \$19–\$39/ay) sürdürülebilirliği hedefleyen Risale-i Nur AI projesinin dokümantasyonunu, veritabanı şemalarını, Flutter/Dart çok paketli monorepo iskeletini ve Cloudflare Workers + paketleyici mikroservislerini içerir.

## Temel Mimari İlkeler

1. **%100 Cihaz İçi AI ve Sıfır Bulut AI Maliyeti:** Kullanıcıların başından geçen kişisel olaylar ve sorular asla sunucuya gönderilmez. Canlı AI sunucu gideri **\$0/ay** olarak sabitlenir; KVKK m.6 / GDPR m.9 özel nitelikli veri riski kökten önlenir.
2. **Sıkı Kapalı-Dünya (Zero-Outside-Idea):** Dil modeli asla alıntı metni üretmez; yalnızca SQLite'tan SHA-256 doğrulamalı pasaj kimliklerine (`passage_id`) atıf yapan GBNF/JSON kilitli kısa bir köprü kurar. Haricî fikir, terapi, fetva veya uydurma kimlik tespit edilirse iddia silinir ve otomatik olarak salt birebir Risale pasajına + editör onaylı köprü kartına düşülür.
3. **Derleme Zamanı Clean Architecture & SOLID:** Dart Pub Workspace / Melos ile saf Dart `*_domain` paketleri `package:flutter`, SQLite veya HTTP istemcilerini derleme zamanında import edemez.
4. **Serverless Edge Mikroservisler:** Boşta \$0 maliyetli bağımsız *bounded context* servisleri (`catalog-manifest-worker`, `feedback-intake-worker`, `corpus-packager`) + Cloudflare R2 statik dağıtımı.
5. **Telif İzolasyonu:** Depodaki tüm test verisi ve örnek paketler yasal temiz **sentetik test fikstürleridir**. Gerçek baskılar yalnızca `rights_matrix` izni yazılı olarak doğrulandıktan sonra paketleyici hattına alınır.

## Dizin Haritası

```text
nurai/
├── Risale-Nur-Fizibilite.pdf             # Orijinal 64 sayfalık teknik fizibilite raporu
├── Risale-Nur-Arastirma.html             # Güncellenmiş interaktif rapor (68 bölüm + Edge maliyet hesabı)
├── docs/
│   ├── architecture/
│   │   ├── 01-adr-decisions.md           # Kilitlenen 7 mimari karar (ADR-001 .. ADR-007)
│   │   ├── 02-clean-arch-solid-blueprint.md
│   │   ├── 03-serverless-microservices.md
│   │   └── 04-closed-world-narrative-ai.md
│   ├── database/
│   │   ├── corpus_pack.sql               # Salt-okunur imzalı külliyat + FTS5 + durum grafiği + ses/dil DDL
│   │   └── user_vault.sql                # İzole yerel kişisel kasa (not, yer imi, okuma konumu)
│   ├── evaluation/
│   │   └── narrative-benchmark-r49-r64.md # Olay-bazlı ve dış-fikir sızıntısı test seti
│   └── roadmap/
│       └── execution-and-legal-playbook.md # Paralel telif + mühendislik + AI deney yol haritası
├── pubspec.yaml                          # Dart 3.14 Pub Workspace
├── melos.yaml                            # Melos çok paketli görev orkestrasyonu
├── analysis_options.yaml                 # Katı Dart statik analiz kuralları
├── apps/
│   └── mobile_app/                       # Flutter v1.0-v2.0 mobil uygulama (WCAG 2.2 AA, Okuyucu, Lügat, Olay/Sor, Mini-Oynatıcı, Karşılaştırmalı RTL, E2EE Yedek)
├── packages/                             # Mobil Clean Architecture paketleri + ortak kontratlar
│   ├── core_domain/
│   ├── corpus_domain/
│   ├── corpus_data/                      # SQLite FTS5 + INT8 3'lü RRF + Çok Dilli Hizalama
│   ├── guidance_domain/                  # Kriz/Fetva Güvenlik Duvarı + Kapalı-Dünya Kapısı + Stateless Re-Grounding
│   ├── guidance_data/                    # Dinamik GBNF + LiteRT-LM / llama.cpp Köprüleri + Devre Kesici
│   ├── updater_domain/
│   ├── updater_data/                     # Ed25519 + Anti-Downgrade + Atomik Mavi-Yeşil SQLite Değişimi
│   ├── vault_domain/
│   ├── vault_data/                       # İzole user_vault.db + AES-256-GCM Kurtarma Kodu Şifreleme
│   ├── audio_domain/
│   ├── audio_data/                       # Cümle-Senkronlu Oynatıcı (0.75-2x, -15s, Uyku, R45 Koruması)
│   ├── feature_guidance/                 # Bloc tabanlı "Olay Anlat / Sor" durum makinesi
│   ├── app_composition/                  # GetIt DI kompozisyon kökü
│   └── shared-contracts/                 # TypeScript / JSON Schema mikroservis kontratları
├── ml/                                   # Google AI Ultra Colab QLoRA/RAFT reçeteleri, sızıntısız veri ayırıcı & mobil benchmark protokolü
├── pnpm-workspace.yaml                   # TypeScript Serverless Mikroservis çalışma alanı
└── services/                             # 6 Bağımsız Serverless Edge & Batch Mikroservisi
    ├── catalog-manifest-worker/          # Cloudflare Worker: imzalı manifesto & revocation
    ├── feedback-intake-worker/           # Cloudflare Worker: opt-in Zero-PII hata bildirimi
    ├── e2ee-sync-worker/                 # Cloudflare Worker: kör AES-GCM kasa eşleme (409 çakışma korumalı)
    ├── corpus-packager/                  # Offline Batch CLI: SQLite + FTS5 + INT8 + Ses + Hizalama + Ed25519
    ├── ai-eval-service/                  # Offline Eval CLI: R01-R64 test seti, Recall/nDCG & yayın kapıları
    └── audio-pipeline/                   # Offline Batch CLI: R45 ayet kilidi, telaffuz sözlüğü, önbellek & 48 kbps M4A planlayıcı
```

## Hızlı Doğrulama Komutları

```bash
# 1. Tüm Dart & Flutter Clean Architecture statik analiz ve testleri
flutter pub get
flutter analyze
(cd apps/mobile_app && flutter test)

# 2. TypeScript Serverless Edge Mikroservisler ve Paketleyici testleri (18/18)
pnpm -r test
pnpm run build-synthetic-pack

# 3. Python Colab QLoRA/RAFT & Mobil Benchmark protokolü testleri (3/3)
python3 -m unittest discover -s ml/tests -v
```
