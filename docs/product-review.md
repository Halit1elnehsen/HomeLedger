# HomeLedger ürün ve kod incelemesi (1 Aralık 2026)

HomeLedger, ev arkadaşları için ortak gider ve bakiye uygulamasıdır (Splitwise / Tricount sınıfı). Bu belge mevcut durumu, bu dalda yapılan düzeltmeleri ve satışa/mağazaya hazır olmak için kalan işleri özetler.

## Güçlü yanlar

- **Güvenlik mimarisi sağlam:** Tüm veri erişimi `SECURITY DEFINER` RPC'lerden geçer; her çağrı canlı oturumu, doğrulanmış e-postayı ve ev üyeliğini yeniden kontrol eder. İstemcide yalnızca yayımlanabilir anahtar vardır.
- **Parasal doğruluk:** Tutarlar kuruş (tamsayı) olarak tutulur, paylaşımda artan kuruş dağıtılır, ödeme kaydı `requestId` ile tekrar edilemez.
- **Test kapsamı iyi:** Evler arası izolasyon, geçiş betiği ve hesap akışları PGlite ve JSDOM ile sınanıyor.
- **Sade, erişilebilir arayüz:** Koyu/açık tema, `aria` etiketleri, kısa Türkçe metinler.

## Bu dalda düzeltilenler

| Alan | Sorun | Çözüm |
| --- | --- | --- |
| Hesap silme | Uygulama içinden hesap silinemiyordu. Google Play hesap oluşturan her uygulama için bunu zorunlu kılar. | `softhome_delete_account` + Edge Function `DELETE`; profilde "Hesabımı sil". Kişi anonimleştirilir, yönetici devri yapılır, evde yalnız kalan kişinin tüm ev verisi ve fatura fotoğrafları silinir. |
| Harcama yönetimi | Yanlış girilen harcama düzeltilemiyor ve silinemiyordu. | `softhome_update_expense` ve `softhome_delete_expense`; yalnızca kaydı ekleyen kişi veya ev yöneticisi. Ev arkadaşlarına bildirim gider, fatura dosyası da silinir. |
| WebView | Kendi alanı dışındaki bağlantılar uygulama içinde (yerel köprüyle birlikte) açılabilirdi. | Yalnızca uygulamanın kendi kaynağı WebView'da kalır, diğer `https` bağlantıları sistem tarayıcısında açılır. |
| Web güvenliği | İçerik güvenlik politikası yoktu. | `index.html` içine sıkı bir CSP eklendi (yalnızca kendi betikleri ve Supabase). |
| Metin tutarsızlığı | Arayüz "en fazla 5 MB" diyordu, sunucu sınırı 1 MB (büyük fotoğraf otomatik küçültülüyor). | Metin düzeltildi. |
| Test | Yeni özellikler için test yoktu. | 2 PGlite, 3 arayüz ve 1 aktarım testi eklendi. |

## Kalan işler (öncelik sırasıyla)

**Mağazaya çıkmadan önce zorunlu**
1. **Gizlilik politikası ve silme talebi sayfası:** Play Console, uygulama dışında erişilebilir bir hesap silme bağlantısı ve politika URL'si ister. GitHub Pages'te tek sayfa yeterli. Saklanan veri: ad, e-posta, harcamalar, fatura fotoğrafları; silme sonrası "Eski ev arkadaşı" olarak kalan kayıtlar da yazılmalı.
2. **Data safety formu:** E-posta, ad, finansal kayıtlar ve fotoğraflar beyan edilmeli.
3. **Edge Function ve geçişin canlı Supabase'e uygulanması:** `supabase db push` ve `supabase functions deploy softhome-receipts`; ardından gerçek hesapla silme denemesi.
4. **Gerçek cihaz testi:** Sürüm notları fiziksel telefonda kurulumun doğrulanmadığını söylüyor.
5. **Release derlemesinde `minifyEnabled true` + `shrinkResources`:** Bu ortamda Android SDK olmadığı için denenemedi; `@JavascriptInterface` için ProGuard kuralı gerekir.

**Rakiplere yetişmek için (ürün)**
1. Eşit olmayan paylaşım (tutar, yüzde, pay), ev dışı kişilerle tek seferlik paylaşım.
2. Çoklu para birimi: `Households` tablosunda para birimi yok, arayüz `TRY`'ye sabit.
3. Tekrarlayan harcamalar (kira, internet, aidat) ve ödeme hatırlatmaları.
4. Uygulama kapalıyken push bildirimi (FCM).
5. Dışa aktarma (CSV/PDF aylık özet) ve evden ayrılma / üye çıkarma.
6. Çevrimdışı mod: `sw.js` şu an yalnızca geçiş yapıyor, hiçbir şey önbelleğe almıyor.
7. iOS sürümü ve ev arkadaşı olmayan kullanıcılar için web sürümü.

**Teknik borç**
- Manrope yazı tipi `frontend/css/fonts/` içine gömüldü; harici font isteği yapılmıyor.
- Veri tabloları EF Core'dan kalma `PascalCase` ve `integer` kimlikler kullanıyor; `database_schema.md` bu yüzden eski kalıyor. Yeni özelliklerden önce `supabase/` altındaki gerçek şemaya göre yeniden yazılmalı.
- `frontend/` ve `android/app/src/main/assets/` aynı dosyaların iki kopyası (`npm run build` eşitliyor). CI'da eşitliği doğrulayan bir adım eklenebilir.
- Eski `downloads/*.apk` dosyaları depodan kaldırıldı; yeni sürümler yayımlandığında GitHub Releases'te tutulmalı.
- Eski `legacy/` .NET sunucusu artık kullanılmıyor; ayrı bir arşiv deposuna taşınabilir.
- `join_house` eski (boş) evi siliyor yerine sahipsiz bırakıyor; zamanla boş `Households` satırları birikir.
