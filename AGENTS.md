# Repository Workflow Rules for Coding Agents

Bu depoda çalışan her ajan aşağıdaki kurallara istisnasız uymak zorundadır:

1. **Önce Issue & `/plan` Zorunluluğu:** Her işten önce ya yeni bir GitHub Issue aç ya da mevcut açık Issue'ları (`gh issue list`) incele. Issue incelenirken kod yazmaya geçmeden önce mutlaka `/plan` komutu/süreciyle planlama yap.
2. **Commit Disiplini:** Commitler her zaman doğal, kısa, anlaşılır ve insan eliyle yazılmış gibi olmalıdır (ör. `feat(corpus): add bilingual aligner`, `fix(auth): handle expired token`). Asla AI/bot imzası, `Co-Authored-By` veya robotik açıklamalar ekleme.
3. **Zorunlu PR Akışı:** Doğrudan `main` dalına commit veya push yapma. Her değişiklik için Issue'ya bağlı (`feat/...`, `fix/...`, `chore/...`, `docs/...`) dal aç, değişikliği orada yap ve `Closes #<issue-no>` ile GitHub üzerinde Pull Request oluştur.
4. **Zorunlu Review & Tekrar Review:** PR açtıktan sonra tüm testleri ve CI kontrollerini doğrula, PR diff'ini baştan sona gözden geçir (review), eksikler varsa düzelt ve **her şey tamam olduğunda tekrar review edip** kullanıcı onayıyla/koşulları sağlandıktan sonra `main` dalına merge et.
5. **Telif ve Gizlilik İzolasyonu:** `risale_kulliyat/` klasörünü, `.env*` dosyalarını veya özel anahtarları (`*.pem`, `*.key`) asla Git'e ekleme.
