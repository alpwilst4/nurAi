# Mimari Karar Kayıtları (ADR-001 .. ADR-007)

Bu belge, 64 sayfalık fizibilite raporunun analizi ve tasarım görüşmesi sonrasında kilitlenen 7 temel mimari kararı kayıt altına alır.

---

## ADR-001: Serverless Edge Mikroservisler + İstemci İçi Modüler Clean Architecture

- **Durum:** Onaylandı
- **Bağlam:** Proje hem Clean Architecture, SOLID ve mikroservis sınırlarını korumalı hem de 1 milyon aylık aktif kullanıcıda (MAU) teknik altyapı maliyetini ~\$19–\$39/ay bandında tutmalıdır. 7/24 çalışan klasik konteyner/K8s mikroservis kümeleri boşta dahi \$150–\$500+/ay sabit gider üretir.
- **Karar:** Arka uç sorumlulukları boşta \$0 maliyetli bağımsız *bounded context* **Cloudflare Workers** (`catalog-manifest-worker`, `feedback-intake-worker`, Faz 2 `e2ee-sync-worker`), **Cloudflare R2** statik dağıtım ve çevrimdışı/talep üzerine çalışan **Batch Pipeline** servisleri (`corpus-packager`, Faz 1.5 `audio-pipeline`, `ai-eval-service`) olarak bölünür.
- **Sonuç:** Tam servis izolasyonu, bağımsız dağıtım ve arıza yalıtımı sağlanırken 1M MAU altyapı gideri ~\$38.74/ay seviyesinde kalır.
- **Geri Dönüş Koşulu:** Çok editörlü eşzamanlı canlı onay iş akışı veya kurumsal SLA zorunluluğu doğarsa yalnızca ilgili *bounded context* scale-to-zero Cloud Run servisine taşınabilir; istemci ve diğer servisler etkilenmez.

---

## ADR-002: Sıkı Kapalı-Dünya Köprüsü (Zero-Outside-Idea Containment)

- **Durum:** Onaylandı
- **Bağlam:** Kullanıcı başından geçen güncel bir olayı anlattığında (iş kaybı, kırgınlık, yas, vesvese) genel dil modelleri ön-eğitimlerindeki kişisel gelişim, psikoterapi veya haricî dinî yorum kalıplarını üretmeye meyillidir.
- **Karar:** İki aşamalı kapalı-dünya yanıt protokolü uygulanır:
  1. **Belirleyici Kanıt Çekirdeği:** Olaydan kapalı tema listesi (`situation_themes`) çıkarılır; SQLite'tan SHA-256 doğrulamalı birebir pasajlar ve editör onaylı köprü kartları getirilir. Model asla alıntı metni üretmez.
  2. **Kilitli Kısa Köprü (6 GB+ cihazlar):** Yerel LLM yalnızca GBNF/JSON şeması altında, izinli `passage_id` beyaz listesine atıf yapan kısa iddia cümleleri üretir. `ClosedWorldEntailmentGate` uydurma kimlik veya dış tavsiye/fetva/terapi sızıntısı yakalarsa ilgili cümleyi siler, gerekirse salt birebir pasaj + editör kartına düşer.

---

## ADR-003: %100 Cihaz İçi AI ve Liskov Kademeli Cihaz Uyumluluğu

- **Durum:** Onaylandı
- **Bağlam:** Kişisel yaşam olayları KVKK m.6 ve GDPR m.9 kapsamında özel nitelikli hassas veri niteliğindedir. Aynı zamanda 3–4 GB RAM'li eski telefonlar 2B–4B yerel dil modellerini çalıştıramaz.
- **Karar:** Bulut AI gönderimi **tamamen kapalıdır** (canlı AI sunucu maliyeti \$0/ay). Tüm cihazlar aynı `GroundedResponderPort` sözleşmesini (LSP) kullanır:
  - **3–4 GB RAM / düşük pil / aşırı ısı:** `EditorCardOnlyResponder` (yerel Durum-Kavram + FTS5 araması + editör onaylı köprü kartı + SHA-256 doğrulanmış birebir pasaj).
  - **6 GB+ RAM (testten geçmiş cihazlar):** `LocalLlmGroundedResponder` (Gemma 4 E2B / Qwen3.5-2B / üst seviyede 4B ile kilitli kısa köprü + birebir pasaj).

---

## ADR-004: Türkçe-İlk Çekirdek MVP + 1. Günden Çok Dilli/Sesli Şema + Paralel Telif İzolasyonu

- **Durum:** Onaylandı
- **Bağlam:** 26+ dil ve sesli külliyatın ilk sürümde birlikte çıkarılması lisans ve editör darboğazı oluşturur; ancak sonradan eklenecek özellikler için veritabanı ve port kırılımı istenmez.
- **Karar:**
  - **v1.0 MVP:** Türkçe izinli kanonik baskı, okuyucu, lügat, hibrit yerel arama ve olay-bazlı kapalı-dünya motoru.
  - **v1.5:** Sesli külliyat (`audio_tracks`, `audio_segments` tabloları ve `audio_domain` portları 1. günden hazır).
  - **v2.0:** Çok dilli hizalama (`passage_alignments` tablosu 1. günden hazır) ve isteğe bağlı E2EE eşleme.
  - **Telif İzolasyonu:** Resmî yazılı izinler tamamlanana kadar tüm mühendislik ve CI testleri yasal temiz sentetik test korpusu ile paralel ilerler.

---

## ADR-005: Çok Turlu Takip Sorularında Stateless Re-Grounding

- **Durum:** Onaylandı
- **Bağlam:** 2B–4B yerel modellerde klasik uzun sohbet geçmişi birkaç tur sonra bağlam taşmasına (2.048 token) ve modelin kendi önceki tahminlerine dayanarak külliyat dışı fikir üretmesine yol açar.
- **Karar:** Kullanıcı aynı oturumda kısa takip sorusu sorabilir; ancak sistem önceki AI yanıtlarını asla kanıt/kaynak olarak model bağlamına geri vermez. Her turda yalnızca kullanıcının kısa olay özeti + yeni sorusu üzerinden **sıfırdan güvenlik duvarı → sıfırdan SQLite pasaj araması → sıfırdan doğrulama kapısı** çalıştırılır.

---

## ADR-006: Melos + Dart Pub Workspace Çok Paketli Clean Architecture, Bloc ve GetIt

- **Durum:** Onaylandı
- **Bağlam:** Tek klasör yapısında zamanla UI kodunun doğrudan SQLite/FFI çağırması gibi mimari erozyonlar oluşur.
- **Karar:** Her *bounded context* ayrı Dart paketi olarak yapılandırılır (`packages/*_domain`, `packages/*_data`, `packages/feature_*`). `*_domain` paketleri `flutter` SDK'sına veya herhangi bir IO/DB/LLM paketine bağımlı olamaz. AI güvenlik ve doğrulama akışları `flutter_bloc` (Bloc/Cubit) ile deterministik durum makinesi, bağımlılık enjeksiyonu `get_it`/`injectable` ile yönetilir.

---

## ADR-007: Çift İzole Veritabanı ve Ed25519 İmzalı Atomik Güncelleme

- **Durum:** Onaylandı
- **Bağlam:** Külliyat veya editör kartları güncellendiğinde kullanıcının yer imleri, notları ve okuma geçmişi asla bozulmamalı veya silinmemelidir.
- **Karar:** Salt-okunur imzalı `corpus_pack.db` ile yerel yazılabilir `user_vault.db` fiziksel olarak iki ayrı SQLite dosyasıdır. Paket güncellemeleri çevrimdışı kök anahtara bağlı Ed25519 imzası + parça/tam SHA-256 doğrulaması + `PRAGMA integrity_check` sonrası geçici dosyadan atomik yeniden adlandırma (*blue-green swap*) ile uygulanır.
