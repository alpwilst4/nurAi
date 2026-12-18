# Paralel Uygulama, Telif ve Mühendislik Yol Haritası ("Şimdi Ne Yapmam Lazım?")

Bu yol haritası, yayınevi izin süreçlerinin mühendislik hızını kilitlememesi için **4 paralel hat** halinde tasarlanmıştır.

---

## Hat A — Hukuk, Telif ve Hak Zinciri (1. Haftadan Başla)

1. **Diyanet İşleri Başkanlığı (Yayın & Hukuk Birimleri):** 2014/7007 karar eki kapsamı ve tahkikli dijital nüsha kullanım koşullarının yazılı teyidi.
2. **Hizmet Vakfı / Envar Neşriyat / Hayrat Vakfı:** Belirli bir kanonik Türkçe baskı için [Risale-Nur-Fizibilite.pdf](file:///Users/alp/Projects/nurai/Risale-Nur-Fizibilite.pdf) Bölüm 16.1'deki eylem-ayrımlı yazılı izin şablonunun iletilmesi (görüntüleme, çevrimdışı kopya, FTS5 dizin, vektör, alıntılı açıklama, yerel model eğitimi, ses ayrı bayraklar).
3. **RNK Neşriyat (Faz 1.5 Sesli Külliyat İçin Erken Temas):** Abdullah Köseoğlu MP3 arşivi için kamuya açık ücretsiz uygulama dağıtım izni başvurusu.
4. **Hukukçu İncelemesi:** FSEK m.52 yazılı mali hak devri/lisans şekil şartı + KVKK m.6 / GDPR m.9 (%100 cihaz içi işlemeyle veri aktarımı olmamasının aydınlatma metnine işlenmesi) + mağaza çocuk güvenliği beyanı.

> **Kural:** Yazılı belge `rights_matrix` tablosuna işlenmeden hiçbir gerçek metin üretim paketine alınmaz.

---

## Hat B — Yazılım Mühendisliği (Hemen Başlanabilir — Sentetik Test Korpusuyla)

### Faz 0 — Mimari Çekirdek ve Kontratlar *(Bu Planla Tamamlanıyor)*
- [x] Melos + Dart 3.14 Pub Workspace Clean Architecture paket sınırları
- [x] `SafetyTriageUseCase`, `ClosedWorldEntailmentGate`, `AnswerNarrativeUseCase`, `GuidanceBloc`
- [x] SQLite `corpus_pack.sql` + `user_vault.sql` DDL
- [x] `catalog-manifest-worker`, `feedback-intake-worker`, `corpus-packager` (SQLite + FTS5 + Ed25519)

### Faz 1 — v1.0 Türkçe Çekirdek Uygulama (Hafta 1–6)
- [ ] `apps/mobile_app` Flutter kabuğu: Ana ekran (ilk açılışta kitap), Okuyucu, Lügat alt sayfası, "Olay Anlat / Sor" ekranı, Kaydedilenler.
- [ ] `corpus_data`: `sqlite3` / `drift` FFI sürücüsüyle `corpus_pack.db` ve `user_vault.db` gerçek cihaz bağlantısı.
- [ ] `updater_data`: R2 custom domain üzerinden 100–250 MB Range/ETag indirme + Ed25519 doğrulama + atomik mavi-yeşil değişim.
- [ ] WCAG 2.2 AA erişilebilirlik (VoiceOver/TalkBack, %200 metin ölçeği, "Kolay Görünüm" 56–64 dp hedefler).

### Faz 2 — Cihaz İçi AI Entegrasyonu ve Donanım Testleri (Hafta 7–10)
- [ ] `LocalInferenceEnginePort` için iki somut sürücü prototipi: **LiteRT-LM** (`Gemma 4 E2B`) ve **llama.cpp + GBNF** (`Qwen3.5-2B`).
- [ ] Gerçek cihaz testi (3 GB, 4 GB, 6 GB, 8 GB, 12 GB Android & iOS): sıcak P95 ilk görünür metin ≤ 4 sn, ≥ 6 token/sn, 20 dakikada hız kaybı ≤ %30, 100 geçişte 0 OOM kapanması.
- [ ] Embedding karşılaştırması (`multilingual-e5-small` vs `EmbeddingGemma 1/2`) — 200 sorguda sözlük+FTS tabanına karşı nDCG@10 ≥ +0.05 kazanımı yoksa vektör paketi eklenmez.

### Faz 3 — v1.5 Sesli Külliyat (Hafta 11–14)
- [ ] İzinli insan kayıtlarının (RNK/Hizmet) `audio_tracks` + `audio_segments` cümle zaman damgalarıyla paketlenmesi; eksiklerde ElevenLabs v4 Turbo / Chatterbox kör dinleme testi.
- [ ] Android Media3 + iOS arka plan oynatma, uyku zamanlayıcısı, 0.75–2x hız, okuma-dinleme cümle senkronu.

### Faz 4 — v2.0 Çok Dillilik & İsteğe Bağlı E2EE Yedekleme (Hafta 15+)
- [ ] Yazılı izni tamamlanan ilk iki çeviri dili (Arapça ve İngilizce) için `passage_alignments` çift uzman onayı.
- [ ] `e2ee-sync-worker` ile kullanıcı kontrollü kör şifreli kasa eşleme.

---

## Hat C — Editör ve Durum-Kavram Ontolojisi (Hafta 2–8, Paralel)

1. 12 ana yaşam kategorisinde **60–100 temel yaşam durumu** (`situation_themes`) tanımlanması.
2. Her durum için en az 2 alan uzmanı onayıyla 3–5 kanonik pasaj bağlantısı (`situation_passage_links`) ve 1 adet dış tavsiyesiz uzman köprü kartı (`verified_bridge_cards`) yazılması.
3. Kriz, sağlık ve fetva güvenlik duvarı metinlerinin yetkili uzmanlarla kesinleştirilmesi.
4. 64 soruluk geliştirme setinin (R01–R64) cevap anahtarının oluşturulması ve 1.200 soruluk kilitli testin (eğitimden tamamen ayrık) hazırlanması.

---

## Hat D — Google AI Ultra / Colab & M2 Max Model Deneyleri (İzinli Veri Hazır Olduğunda)

1. **A Kolu (Eğitimsiz Taban):** Önce ham `Gemma 4 E2B` ve `Qwen3.5-2B` ile GBNF şema kilidi altında R01–R64 ve 400 soruluk ön eleme ölçülür.
2. **Koşullu QLoRA / RAFT (B–E Kolları):** Yalnızca eğitimsiz taban destekli doğrulukta yetersiz kalırsa, mevcut **Google AI Ultra Colab** kotası (1.000 birim/ay) ile 2.000–5.000 uzman onaylı örnek üzerinde QLoRA + zor negatifli RAFT eğitilir.
3. **Kabul Kuralı:** Destekli doğru yanıt oranında **≥ +3 puan artış** ve kritik/dış-fikir hatasında **0 artış** yoksa adaptör dağıtılmaz; en küçük başarılı taban model korunur.
