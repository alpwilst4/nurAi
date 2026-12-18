# Serverless Edge Mikroservis Topolojisi ve Dağıtım Güvenliği

## 1. Bounded Context Bazlı Mikroservis Sınırları

Her mikroservis kendi veri sahipliğine, kendi sözleşmesine (`packages/shared-contracts`) ve bağımsız dağıtım döngüsüne sahiptir. Hiçbir servis canlı AI çıkarımı yapmaz ve kullanıcı olay metni kabul etmez.

| Servis | Çalışma Ortamı | Sorumluluk | Veri Deposu | Arıza İzolasyonu |
|---|---|---|---|---|
| `catalog-manifest-worker` | Cloudflare Worker | İmzalı sürüm manifestosu, kanal (`stable`/`canary`), dil paketi kataloğu ve acil geri çekme (revocation) listesi. | R2 + Edge Cache | Çökerse kurulu mobil uygulamalar çevrimdışı çalışmayı sürdürür. |
| `content-distribution-edge` | Cloudflare R2 + Custom Domain | 100–250 MB değişmez imzalı paket parçalarının (`Range`/`ETag`) doğrudan CDN üzerinden dağıtımı. | R2 Standard + B2 Yedek | Tek Worker darboğazına girmeden doğrudan edge önbellekten sunulur. |
| `feedback-intake-worker` | Cloudflare Worker | Kullanıcı önizlemeli, katı Zero-PII doğrulamalı alıntı/baskı/hizalama hata bildirimi kabulü. | D1 / Queue | Çökerse yalnızca hata bildirimi geçici olarak cihaz kuyruğunda bekler. |
| `corpus-packager` | Offline CLI / Cloud Run Job | Lisans/hak matrisi kontrolü, normalizasyon, SQLite+FTS5+INT8 derleme, SHA-256 + Ed25519 imzalama ve R2 yayını. | Yerel / R2 | Çevrimdışı üretim hattıdır; canlı kullanıcı trafiğinden tamamen izoledir. |
| `audio-pipeline` *(Faz 1.5)* | Offline Batch Job | Ayet/dua/Osmanlıca etiketleme, insan kaydı veya TTS sentezi, ASR denetimi, 48 kb/sn M4A parçalama. | R2 + Kayıpsız Arşiv | Canlı sistemden bağımsız tek seferlik üretim hattı. |
| `e2ee-sync-worker` *(Faz 2.0)* | Cloudflare Worker | İsteğe bağlı istemci taraflı şifreli kişisel kasa yedekleme (kör blob deposu). | R2 | Sunucu anahtarı bilmez; kapalı olsa bile yerel `user_vault.db` tam çalışır. |

---

## 2. Kriptografik Paket Güvenliği ve Atomik Değişim Protokolü

1. **Çevrimdışı Kök Anahtar + Sürüm Anahtarı (TUF İlkesi):**
   - Kök özel anahtar internete bağlı hiçbir sunucuda veya Git deposunda bulunmaz.
   - Mobil istemci gömülü genel anahtar (`Ed25519` public key) ile önce `manifest.json` imzasını doğrular.
2. **Sürüm, Süre ve Geri Alma Koruması:**
   - `manifest.expires_at_utc` geçmişse veya `manifest.manifest_version` cihazdaki sürümden eskiyse (downgrade saldırısı) güncelleme reddedilir.
   - `revoked_pack_ids` ve `revoked_card_ids` listeleriyle hatalı bir kart veya yetkisiz bir baskı tek bir küçük manifest güncellemesiyle devre dışı bırakılır.
3. **Parçalı İndirme ve Atomik Mavi-Yeşil Değişim:**
   - 100–250 MB parçalar `HTTP Range` + `ETag` ile kesintiden devam ederek geçici klasöre (`staging/`) indirilir.
   - Her parçanın SHA-256 özeti ve birleştirilen `corpus_pack.db` dosyasının tam SHA-256 özeti doğrulanır.
   - Geçici SQLite dosyasında `PRAGMA integrity_check;` ve `PRAGMA foreign_key_check;` geçmeden etkin dosya değiştirilmez.
   - Eski izinli dosya ancak yeni dosya doğrulandıktan sonra atomik olarak yer değiştirir (`atomic rename`); `user_vault.db` dosyasına hiçbir aşamada dokunulmaz.

---

## 3. Zero-PII Geri Bildirim Sözleşmesi (`feedback-intake-worker`)

`POST /v1/feedback` yalnızca şu katı alanları kabul eder; bunun dışındaki her alan (veya e-posta/telefon/TCKN/uzun serbest sohbet metni içeren her değer) HTTP `400 Bad Request` ile reddedilir:

```json
{
  "pack_version": "2026.12.1-tr",
  "edition_id": "SYN-ED-001",
  "passage_id": "SYN-SOZ-001-P001",
  "issue_category": "citation_mismatch | typo_ocr | lexicon_error | bridge_card_issue | translation_mismatch",
  "app_version": "1.0.0",
  "device_tier": "tier6GbCompactLlm",
  "short_technical_note": "En fazla 240 karakter, PII icermeyen teknik aciklama"
}
```

---

## 4. Ekonomik Bütçe Özeti (1 Milyon Aylık Aktif Kullanıcı)

| Bileşen | 100 Bin MAU | 1 Milyon MAU | 10 Milyon MAU |
|---|---|---|---|
| Sabit giderler (Apple \$99/yıl + Domain \$15/yıl + Workers Paid \$5/ay) | \$14.50 | \$14.50 | \$14.50 |
| R2 Standard Depolama (250 GB − 10 GB ücretsiz × \$0.0185) | \$4.44 | \$4.44 | \$4.44 |
| R2 Class B GET Okumaları (ses/metin/model, %0 cache ihtiyatlı) | \$0.00 | \$19.80 | \$227.52 |
| Edge Workers Aşımı (`catalog` + `feedback`, kişi başı 4 istek/ay, 10M dahil) | \$0.00 | \$0.00 | \$9.00 |
| Canlı Bulut AI Sunucusu | **\$0.00** | **\$0.00** | **\$0.00** |
| **Toplam Teknik Altyapı / Ay** | **\$18.94** | **\$38.74** | **\$255.46** |
