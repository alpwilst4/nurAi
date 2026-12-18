# Katkı ve Git İş Akışı Kuralları

Bu projede temiz geçmiş, yüksek kod kalitesi ve güvenli yayın için aşağıdaki Git/GitHub kuralları zorunludur:

1. **Önce Issue Aç veya Açık Issue'ları İncele:**
   - Her yeni görev veya düzeltme için önce GitHub üzerinde Issue açılır ya da mevcut açık Issue'lar (`gh issue list`) incelenir. Issue olmadan doğrudan kod değişikliğine başlanmaz.
2. **İnceleme Sırasında `/plan` Kullan:**
   - Açık Issue incelenirken kod yazmaya geçmeden önce `/plan` komutuyla planlama yapılır; kapsam, etkilenecek dosyalar ve doğrulama adımları netleştirilir.
3. **Doğrudan `main` Dalına Push Yapılmaz:**
   - Tüm işler Issue'ya bağlı dallarda geliştirilir (`feat/<issue>-<kısa-ad>`, `fix/<issue>-<kısa-ad>`, `chore/<issue>-<kısa-ad>`, `docs/<issue>-<kısa-ad>`).
4. **İnsan Gibi, Atomik Commit Mesajları:**
   - Her mantıksal değişiklik ayrı commit olarak atılır (`feat(ml): ...`, `fix(mobile): ...`, `chore(ci): ...`). Commit mesajlarında otomatik bot/AI imzası veya `Co-Authored-By` gibi kalıplar kullanılmaz.
5. **Zorunlu PR, CI, Review ve Tekrar-Review:**
   - Her dal için `Closes #<issue-no>` bağlantılı Pull Request açılır ve `.github/PULL_REQUEST_TEMPLATE.md` doldurulur.
   - CI kontrollerinin (`python-ml-tests`, `services-tests`, `flutter-analyze-and-test`) tamamı yeşil olmadan merge yapılmaz.
   - PR açıldıktan sonra mutlaka kod review'u yapılır; eksikler varsa düzeltilip **tekrardan review edildikten sonra** `main` dalına merge edilir.
6. **Telif ve Gizlilik:** `risale_kulliyat/`, `.env*`, `*.pem`, `*.key` dosyaları asla commit edilmez.
