# Clean Architecture, SOLID ve Melos Monorepo Mimarisi

## 1. Paket Bağımlılık Kuralları (Derleme Zamanı Koruması)

Her paket kendi `pubspec.yaml` dosyasına sahiptir ve yalnızca iç katmana doğru bağımlılık tanımlayabilir:

| Paket | Tür | İzin Verilen Bağımlılıklar | Yasak Bağımlılıklar |
|---|---|---|---|
| `core_domain` | Saf Dart | Yok | `flutter`, `sqlite3`, `drift`, `http`, `bloc` |
| `corpus_domain` | Saf Dart | `core_domain`, `crypto` | `flutter`, `sqlite3`, `drift`, `http` |
| `guidance_domain` | Saf Dart | `core_domain`, `corpus_domain` | `flutter`, `sqlite3`, LLM SDK'ları, `http` |
| `updater_domain` | Saf Dart | `core_domain` | `flutter`, `http`, dosya sistemi sürücüleri |
| `vault_domain` | Saf Dart | `core_domain` | `flutter`, `sqlite3`, `drift` |
| `audio_domain` | Saf Dart | `core_domain` | `flutter`, platform ses eklentileri |
| `corpus_data` | Data Adapter | `core_domain`, `corpus_domain`, SQLite sürücüsü | `guidance_data`, `feature_*`, `flutter` widget'ları |
| `guidance_data` | Data Adapter | `core_domain`, `corpus_domain`, `guidance_domain`, LLM köprüsü | `feature_*`, `vault_data` |
| `feature_guidance` | Presentation | `core_domain`, `corpus_domain`, `guidance_domain`, `bloc` | `*_data` somut sınıfları |

> **Mimari Uygunluk Testi (Fitness Test):** CI her çalışmada `packages/*_domain/lib/**.dart` dosyalarını tarayarak yasaklı import (`package:flutter`, `sqflite`, `drift`, `dio`, `http`, `flutter_gemma`, `llamadart`) bulunmadığını otomatik doğrular.

---

## 2. SOLID İlkelerinin Detaylı Eşlemesi

### Single Responsibility Principle (SRP)
Her kullanım senaryosu ve servis tek bir değişim nedenine sahiptir:
- `SafetyTriageUseCase`: Yalnızca kriz, sağlık/tedavi bırakma, kişisel fetva ve kapsam dışı denetim kuralları değiştiğinde değişir.
- `NarrativeThemeExtractorPort`: Yalnızca olay metninden tema çıkarım algoritması değiştiğinde değişir.
- `HybridSearchPort`: Yalnızca FTS5/BM25 + INT8 vektör + RRF birleştirme stratejisi değiştiğinde değişir.
- `CitationIntegrityVerifier`: Yalnızca SHA-256 ve UTF-8 pasaj bütünlük kuralları değiştiğinde değişir.
- `ClosedWorldEntailmentGate`: Yalnızca dış fikir/tavsiye/kimlik ihlali doğrulama kuralları değiştiğinde değişir.

### Open/Closed Principle (OCP)
- Yeni bir arama kaynağı (ör. `EmbeddingGemmaInt8SearchAdapter`) veya yeni bir yerel çıkarım arka ucu (`LiteRtLmEngineAdapter`, `LlamaCppGbnfEngineAdapter`, `AppleFoundationEngineAdapter`) mevcut `AnswerNarrativeUseCase` kodu değiştirilmeden yeni adaptör sınıfı olarak eklenir ve DI konteynerinde kaydedilir.
- Yeni bir güvenlik politikası kuralı `SafetyRule` listesine enjekte edilir; çekirdek triage akışı değiştirilmez.

### Liskov Substitution Principle (LSP)
- `GroundedResponderPort` iki farklı strateji tarafından uygulanır:
  - `EditorCardOnlyResponder` (3–4 GB RAM, düşük pil, aşırı ısı veya güvenlik düşümü)
  - `LocalLlmGroundedResponder` (6 GB+ RAM, model kurulu ve termal koşullar uygun)
- Her iki implementasyon da aynı önkoşulları kabul eder ve aynı sonkoşulları (en az 1 SHA-256 doğrulamalı `VerifiedCitation` veya açık `AbstentionAnswer`, sıfır uydurma kimlik, net katman etiketi) garanti eder. `GuidanceBloc` veya UI katmanı cihaz RAM'ine göre dallanma yapmaz.

### Interface Segregation Principle (ISP)
- İstemciler kullanmadıkları metodlara bağımlı bırakılmaz:
  - Okuyucu özelliği yalnız `CorpusReadPort` ve `LexiconLookupPort` görür.
  - Olay rehberi özelliği yalnız `HybridSearchPort`, `SituationGraphPort`, `GroundedResponderPort` görür.
  - Paket güncelleyici yalnız `PackageManifestPort`, `SignatureVerifierPort`, `AtomicSwapPort` görür.

### Dependency Inversion Principle (DIP)
- Tüm yüksek seviye iş politikaları (`guidance_domain`, `corpus_domain`) yalnızca soyut arayüzlere bağımlıdır.
- Tüm somut sürücüler (`corpus_data`, `guidance_data`) bu arayüzleri uygular ve uygulama kökündeki DI kompozisyon noktasında (`get_it`) birbirine bağlanır.

---

## 3. Cihaz Yetenek Yönlendirme Sözleşmesi (`DeviceCapabilityTier`)

| Profil | RAM / Durum | Aktif `GroundedResponderPort` | Arama Katmanı |
|---|---|---|---|
| `tier3GbLibraryOnly` | ≤ 3 GB veya termal/pil uyarısı | `EditorCardOnlyResponder` | FTS5 + Lügat + Durum Grafiği |
| `tier4GbSemanticOptional` | 4 GB | `EditorCardOnlyResponder` | FTS5 + İsteğe bağlı küçük INT8 vektör |
| `tier6GbCompactLlm` | 6 GB (hız testinden geçmiş) | `LocalLlmGroundedResponder` (E2B / 2B, 1024–2048 tok) | FTS5 + INT8 Vektör + Durum Grafiği |
| `tier8GbStandardLlm` | 8 GB | `LocalLlmGroundedResponder` (E2B / 2B, 2048 tok) | FTS5 + INT8 Vektör + Durum Grafiği |
| `tier12GbExtendedLlm` | ≥ 12 GB | `LocalLlmGroundedResponder` (2B veya kanıtlı fayda varsa 4B) | FTS5 + INT8 Vektör + Opsiyonel küçük reranker |

**Otomatik Sağlık Devresi (Circuit Breaker):** İkinci kez bellek kaynaklı çökme, düşük güç modu veya aşırı ısınma algılandığında cihaz profili otomatik olarak `tier3GbLibraryOnly` (`EditorCardOnlyResponder`) moduna düşer; okuyucu, arama, lügat ve kullanıcı notları kesintisiz çalışmaya devam eder.
