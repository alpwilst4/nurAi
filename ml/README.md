# Risale-i Nur AI — Tam Model Eğitimi, Colab Ultra QLoRA/RAFT ve Mobil Export Hattı

Bu klasör, **Google AI Ultra Colab (aylık 1.000 / 2.000 işlem birimi)** ve **M2 Max MacBook** üzerinde kapalı-dünya (sıfır dış fikir) mobil modelini (`Qwen3.5-2B` / `Gemma 4 E2B` / `4B`) uçtan uca hazırlamak, eğitmek, kıyaslamak ve telefona paketlemek için eksiksiz boru hattını içerir.

## Uçtan Uca Eğitim Akışı

1. **Öğretmen Taslak Üretimi & Kör Uzman İncelemesi (`scripts/teacher_draft_generator.py`):**
   - Yerel Apache-2.0 öğretmenler (`Gemma 4 31B`, `Qwen4-35B-A3B`) veya `§4.2` damıtma izinli `DeepSeek V4.1 Flash` API (sert USD bütçe tavanıyla) üzerinden taslak üretir.
   - Model adlarını gizleyip (`CANDIDATE_A_...`) iki alan uzmanının kör puanlamasına hazırlar.
2. **Sızıntısız Veri Bölme (`scripts/prepare_leak_free_splits.py`):**
   - `allow_model_training=true` ve `is_turkish_fallback=false` filtreleriyle **80/10/10 + 1 tamamen dışarıda bırakılan kitap** küme-bazlı ayırımı yapar.
3. **Kapalı-Dünya SFT & RAFT JSONL Üretimi (`scripts/build_closed_world_dataset.py`):**
   - Tüm örnekleri mobil `LocalLlmGroundedResponder` JSON şemasına dönüştürür; uydurma `passage_id` veya dış-fikir (terapi/kişisel gelişim/fetva) sızdıran satırları reddeder.
   - **E Kolu (RAFT)** için aynı kitaptan zor negatif çeldirici pasajlar ve kanıtsız `abstain: true` negatif örnekler üretir.
4. **Google AI Ultra Colab Eğitimi (`notebooks/Risale_Nur_Colab_Ultra_QLoRA_RAFT.ipynb` + `scripts/train_qlora_raft.py`):**
   - NF4 4-bit QLoRA + BF16, LoRA `r=16, α=32`, yalnız asistan cevap kaybı (`assistant_only_loss=True`), her **100 adımda Google Drive checkpoint** ve `--resume` kesintiden devam desteği.
5. **A Kolu (Taban) vs. Eğitilen Adaptör Kıyaslama Kapısı (`scripts/eval_closed_world_arms.py`):**
   - Eğitimsiz tabana göre **≥ +3 puan destekli doğruluk artışı**, **0 dış-fikir sızıntısı** ve **0 uydurma alıntı** yoksa adaptörü yayına almaz.
6. **LoRA Merge + GGUF/LiteRT-LM + R2 250 MB Parçalama (`scripts/export_mobile_model.py`):**
   - Adaptörü birleştirir, GGUF `Q4_K_M` / LiteRT-LM paketini Cloudflare 512 MB önbellek sınırının altında **250 MB değişmez parçalara** böler ve `ChunkedPackDownloader` uyumlu SHA-256 manifestosu üretir.
7. **Gerçek Telefon Kabul Protokolü (`scripts/evaluate_mobile_benchmark.py`):**
   - Sıcak P95 TTFT ≤ 4 sn, ≥ 6 token/sn, 20 dk termal kayıp ≤ %30 ve 100 geçişte 0 OOM denetimiyle cihaz sınıfını belirler.

## Otomatik Doğrulama

```bash
python3 -m unittest discover -s ml/tests -v
```
