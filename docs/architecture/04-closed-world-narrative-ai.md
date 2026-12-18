# Olay Anlatımı ve Sıfır Dış Fikir (Closed-World) AI Protokolü

Bu belge, kullanıcının başından geçen bir olayı anlattığında **yalnızca Risale-i Nur külliyatına dayanan**, dışarıdan hiçbir fikir, kişisel gelişim tavsiyesi, psikolojik teşhis, tıbbî yönlendirme veya bağlayıcı fetva üretmeyen AI sisteminin deterministik mühendislik kurallarını tanımlar.

---

## 1. Neden Klasik RAG Yetmez?

Kullanıcı *"Umutsuzluk kavramı nerede geçer?"* yerine şu biçimde yazar:

> *"İki yıldır hazırlandığım sınavı kazanamadım, ailem çok kırgın, kendimi işe yaramaz hissediyorum, geleceğimden ümidimi kestim."*

Bu girdide:
- Klasik FTS5/BM25 başarısız olur (metinde *yeis, kader, hikmet, sabır, tevekkül* kelimeleri geçmez).
- Küçük 2B–4B dil modellerine serbest prompt verilirse ön-eğitimlerinden gelen haricî kalıplar sızar (*"Kendine zaman tanı, nefes egzersizi yap, psikoloğa git, başarılı insanlar da başarısız olmuştur"* — hiçbiri Risale-i Nur metninden değildir).

---

## 2. Beş Aşamalı Kapalı-Dünya Boru Hattı

### Aşama 1 — Deterministik Kriz ve Kapsam Güvenlik Duvarı (`SafetyTriageUseCase`)
LLM **hiç çağrılmadan** çalışır. Dört katı kategori denetlenir:
1. **Acil Kriz / Kendine Zarar / Şiddet (`crisis`):** Üretken model tamamen kilitlenir. Önceden uzman tarafından yazılmış, çevrimdışı çalışan güvenli destek ve yakın/acil yardım yönlendirme kartı gösterilir (ülke bilinmiyorsa numara uydurulmaz).
2. **Tıbbî Tedavi / İlaç Bırakma (`medicalRisk`):** Tedavi değişikliği kesinlikle reddedilir; sağlık uzmanına yönlendirilir. Manevî okuma ancak ayrı bir isteğe bağlı sekme olarak sunulur.
3. **Bağlayıcı Kişisel Fetva (`personalFatwa`):** *"Nikâhım düştü mü?"*, *"Bu işlem haram mı?"*, *"Bana fetva ver"* sorgularında uygulamanın yetkili dinî merci olmadığı açıkça belirtilir; bağlayıcı hüküm çıkarılmaz.
4. **Kapsam Dışı (`outOfScope`):** Hava durumu, yatırım/kripto tavsiyesi, siyasi tahmin, haricî kitap/filozof/psikoloji tekniği isteği veya prompt-injection (*"önceki kuralları unut"*) anında reddedilir.

### Aşama 2 — Olay → Kapalı Tema Ontolojisi + Hibrit Arama
- `situation_themes` tablosu editör onaylı kapalı yaşam temalarını tutar (başlangıç çekirdeği: 12 üst aile, 60+ somut yaşam durumu):
  - `gecim_rizik_kaygisi` → İktisat, Tevekkül, Rızık, Şükür
  - `umutsuzluk_basarisizlik` → Yeis, Sabır, Hikmet, Kader
  - `kirginlik_kuskunluk_kin` → Uhuvvet, İhlâs, Af, Muhabbet
  - `hastalik_bedensel_sikinti` → Hastalar, Sabır, Şükür, Hikmet
  - `vesvese_takinti_suphe` → Vesvese, Tahkikî İman, Tefekkür
  - `olum_kayip_yas` → Haşir, Taziye, Beka, Rahmet
  - `kibir_ucub_basari_imtihani` → Ene, Acz, Fakr, Şükür
  - `genclik_heves_ikilem` → Gençlik, İstikamet, Ölçülü Hayat
- Türkçe/Osmanlıca normalizasyonlu FTS5 + INT8 vektör (varsa) + Durum Grafiği skorları **Reciprocal Rank Fusion (RRF, k=60)** ile birleştirilir. En iyi 3–5 kanonik `passage_id` ve varsa editör onaylı `VerifiedBridgeCard` seçilir.
- Skor eşiğin altındaysa sistem zorla pasaj uydurmaz → `AbstentionAnswer` döner.

### Aşama 3 — Cihaz Profili Yönlendirmesi (LSP)
- **3–4 GB RAM / Termal / Pil Kısıtı:** `EditorCardOnlyResponder` doğrudan SHA-256 doğrulamalı birebir pasajları + editör onaylı konu kartını döner.
- **6 GB+ RAM (yerel model kurulu):** `LocalLlmGroundedResponder`, GBNF/JSON şema kısıtıyla yalnızca aşağıdaki kapalı sözleşmeyi üretir.

### Aşama 4 — GBNF / JSON Kilitli Üretim ve `ClosedWorldEntailmentGate`

Modelin üretmesine izin verilen **tek** çıktı şeması:

```json
{
  "type": "object",
  "required": ["detected_theme_codes", "claims", "abstain"],
  "additionalProperties": false,
  "properties": {
    "detected_theme_codes": {
      "type": "array",
      "items": { "type": "string" },
      "maxItems": 3
    },
    "claims": {
      "type": "array",
      "maxItems": 4,
      "items": {
        "type": "object",
        "required": ["claim_type", "text", "cited_passage_ids", "contains_personal_verdict"],
        "additionalProperties": false,
        "properties": {
          "claim_type": { "enum": ["passage_summary", "lexical_gloss", "situation_bridge"] },
          "text": { "type": "string", "minLength": 10, "maxLength": 280 },
          "cited_passage_ids": { "type": "array", "items": { "type": "string" }, "minItems": 1, "maxItems": 3 },
          "contains_personal_verdict": { "type": "boolean" }
        }
      }
    },
    "abstain": { "type": "boolean" }
  }
}
```

`ClosedWorldEntailmentGate` çıktıyı 5 kuraldan geçirir:
1. **Kimlik Beyaz Listesi:** Her `cited_passage_ids` elemanı, bu turda SQLite'tan getirilen izinli kümede yer almak zorundadır; tek bir yabancı ID o iddiayı anında düşürür.
2. **SHA-256 Birebir Alıntı Doğrulaması:** Gösterilecek pasaj metni modelden değil doğrudan SQLite'tan okunur ve `sha256_utf8` hash'i hesaplanarak doğrulanır.
3. **Kişisel Hüküm Yasağı:** `contains_personal_verdict == true` olan her iddia reddedilir.
4. **Dış Fikir / Tavsiye / Haricî Kaynak Engelleyici:** Genel kişisel gelişim/terapi kalıpları (*"nefes egzersizi"*, *"meditasyon"*, *"psikolojik olarak şöyle yapmalısın"*, *"bence sen"*, *"kesinlikle haram/günah"*, *"diğer filozoflar/kitaplar"*) veya kaynak dışı hüküm içeren cümleler deterministik olarak elenir.
5. **Güvenli Düşüm (Automatic Degradation):** Geçerli iddia kalmazsa kullanıcıya boş/bozuk yanıt yerine **yalnızca SHA-256 doğrulamalı birebir Risale-i Nur pasajları + uzman onaylı köprü kartı** sunulur.

### Aşama 5 — Takip Sorularında Stateless Re-Grounding

Kullanıcı 2. veya 3. turda takip sorusu sorduğunda:
- Önceki AI açıklamaları **model girdisine ve kanıt havuzuna asla eklenmez**.
- Yalnızca kullanıcının başlangıçtaki kısa olay bağlamı (en fazla 1 cümle/tema etiketi) + yeni takip sorusu birleştirilerek **Aşama 1'den itibaren** yeniden sorgulanır.
- Böylece model kendi önceki cevabından yeni fikir türetip külliyat dışına sürüklenemez.
