# Repository Workflow Rules for Coding Agents

Bu depoda çalışan her ajan aşağıdaki kurallara istisnasız uymak zorundadır:

1. **Commit Disiplini:** Commitler her zaman doğal, kısa, anlaşılır ve insan eliyle yazılmış gibi olmalıdır (ör. `feat(corpus): add bilingual aligner`, `fix(auth): handle expired token`). Asla AI/bot imzası, `Co-Authored-By` veya robotik açıklamalar ekleme.
2. **Zorunlu PR Akışı:** Doğrudan `main` dalına commit veya push yapma. Her değişiklik için `feat/...`, `fix/...`, `chore/...` veya `docs/...` dalı aç, değişikliği orada yap ve GitHub üzerinde Pull Request oluştur.
3. **Zorunlu Review & Tekrar Review:** PR açtıktan sonra tüm testleri ve CI kontrollerini doğrula, PR diff'ini baştan sona gözden geçir (review), eksikler varsa düzelt ve **her şey tamam olduğunda tekrar review edip** kullanıcı onayıyla/koşulları sağlandıktan sonra `main` dalına merge et.
4. **Telif ve Gizlilik İzolasyonu:** `risale_kulliyat/` klasörünü, `.env*` dosyalarını veya özel anahtarları (`*.pem`, `*.key`) asla Git'e ekleme.
