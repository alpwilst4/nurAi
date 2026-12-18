# Katkı ve Git İş Akışı Kuralları

Bu projede temiz geçmiş, yüksek kod kalitesi ve güvenli yayın için aşağıdaki Git/GitHub kuralları zorunludur:

1. **Doğrudan `main` dalına push yapılmaz.** Tüm işler özellik/düzeltme dallarında geliştirilir:
   - `feat/<kısa-ad>`
   - `fix/<kısa-ad>`
   - `chore/<kısa-ad>`
   - `docs/<kısa-ad>`
2. **İnsan gibi, atomik commit mesajları:** Her mantıksal değişiklik ayrı commit olarak atılır (`feat(ml): ...`, `fix(mobile): ...`, `chore(ci): ...`). Commit mesajlarında otomatik bot/AI imzası veya gereksiz kalıplar kullanılmaz.
3. **Zorunlu PR ve Review:**
   - Her dal için Pull Request açılır ve `.github/PULL_REQUEST_TEMPLATE.md` doldurulur.
   - CI kontrollerinin (`python-ml-tests`, `services-tests`, `flutter-analyze-and-test`) tamamı yeşil olmadan merge yapılmaz.
   - PR açıldıktan sonra mutlaka kod review'u yapılır; gerekli düzeltmeler varsa eklenip **tekrardan review edildikten sonra** `main` dalına merge edilir.
4. **Telif ve Gizlilik:** `risale_kulliyat/`, `.env*`, `*.pem`, `*.key` dosyaları asla commit edilmez.
