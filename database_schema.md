# HomeLedger veritabanı şeması

## Gerçek kaynak

Canlı Supabase yapısının tek kaynak dizini [`supabase/migrations/`](supabase/migrations/) klasörüdür. Migration'lar sırayla uygulanır. [`supabase/bootstrap/upgrade-existing-supabase.sql`](supabase/bootstrap/upgrade-existing-supabase.sql) eski .NET kurulumundaki mevcut veriyi kaybetmeden Supabase'e taşımak için tek seferlik uyarlama betiğidir; yeni değişikliklerin yerine kullanılmaz.

Kökteki [`schema.sql`](schema.sql) eski ve uyumsuz lowercase taslağın yanlışlıkla çalıştırılmasını önleyen açıklama dosyasıdır; tablo oluşturmaz.

## Aktif uygulama tabloları

Uygulamanın kullandığı tablolar `public` şemasında ve PascalCase adlarıyla bulunur. Kimlikler `integer` tipindedir.

| Tablo | Kullanım |
|---|---|
| `Users` | Supabase Auth kullanıcısına bağlı profil, doğrulanmış e-posta ve `HouseholdId`. Parolalar Supabase Auth'ta tutulur; eski `PasswordHash` uygulama girişinde kullanılmaz. |
| `Households` | Ev adı, yönetici, iki basamaklı aylık bütçe ve süreli davet kodu özeti. |
| `Expenses` | Harcama başlığı, ödeyen, oluşturan, kategori, ev, tarih ve fatura metadata'sı. |
| `ExpenseParticipants` | Harcama başına kullanıcı ve iki basamaklı borç payı. |
| `Payments` | Ev içi hesap kapatma kaydı; tutar `Cents bigint` olarak tutulur. Para transferi yapmaz. |
| `HouseholdActivities` | Ortak evde yapılan işlemlerin etkinlik kaydı. |
| `NotificationReadStates` | Her üyenin ev etkinliklerinde okuduğu son kayıt. |

`public` içinde küçük harfli `users`, `houses`, `expenses`, `expense_splits`, `settlements` ve `categories` gibi eski tablolar da bulunabilir. Bunlar mevcut istemci uygulamanın şeması değildir; doğrudan istemci erişimleri RLS ile kapalıdır. Yeni özellikler için paralel tablo açmadan önce migration'lar ve mevcut veritabanı incelenmelidir.

## Erişim ve ev izolasyonu

Canlı projede uygulama tablolarının hepsinde RLS etkindir. `softhome_server_only` adlı restrictive politika istemci rollerine (`anon`/`authenticated`) doğrudan satır erişimini `false` ile reddeder. Bu nedenle uygulama, tablolara doğrudan Supabase sorgusu göndermez; `public.softhome_*` RPC uçlarını çağırır.

Uygulama veri RPC sarmalayıcıları `SECURITY INVOKER` kullanır. Yetkili işlemler `softhome_private` fonksiyonlarında yürütülür; her işlem mevcut Auth kullanıcısını ve canlı oturumu `softhome_private.actor()` / `identity()` ile yeniden doğrular ve ev kimliğini sunucuda bulur. İstemciden gelen kullanıcı ya da ev kimliği yetki kanıtı sayılmaz. Harcamayı oluşturan kişi veya ev yöneticisi düzenleme/silme yapabilir; diğer tablolar ve hesaplaşmalar ilgili ev bağlamında doğrulanır. Push token listeleme/silme için `SECURITY DEFINER` olan iki özel RPC ise yalnızca `service_role` rolüne verilir. Doğrudan tablo okuma/yazma politikası açılmamalıdır.

Bu tasarımda RLS'nin rolü istemcinin tablo erişimini tamamen kapatmaktır; üyeye göre okuma, doğrulanmış ve evle sınırlandırılmış RPC'lerde yapılır. PostgreSQL tablo sahibi ve `service_role` RLS'yi aşabilir; bu roller yalnızca güvenilir veritabanı fonksiyonlarında veya sunucu ortamında kullanılmalıdır.

## Para hassasiyeti

- Harcama toplamı `Expenses.TotalAmount numeric(12,2)`, ev bütçesi `Households.MonthlyBudget numeric(12,2)` ve kişi payı `ExpenseParticipants.OwedAmount numeric(12,2)` biçimindedir. Bunlar `float` değildir.
- İstemci API'si bu tutarları tam sayı kuruşla taşır. Paylaştırma kuruşlar üzerinden tamsayı bölme ve kalan kuruşları üyelere birer birer verme yöntemiyle yapılır; sonra `numeric(12,2)` alana çevrilir.
- Ödeme `Payments.Cents bigint` olarak saklanır. Yinelenen ödeme isteği `RequestId` ile engellenir.

## Fatura fotoğrafları ve sunucu anahtarı

`softhome-receipts` Storage bucket'ı `public=false`, izin verilen görsel türleri JPEG/PNG/WebP ve üst sınırı 1 MiB olacak şekilde yapılandırılmıştır. `storage.objects` SELECT politikası bucket adını ve klasörün ilk bölümündeki ev kimliğini doğrular; istemcinin keyfi yükleme/silme politikası yoktur. Yükleme, indirme, değiştirme ve silme `softhome-receipts` Edge Function'ından geçer. Function kullanıcı token'ını Auth ile doğrular; fotoğraf işleminin iznini veritabanındaki yetkili RPC belirler. İstemcideki imzalı görüntü bağlantıları kısa ömürlüdür.

Service-role/secret anahtarlar Edge Function ortamından okunur ve web/Android dosyalarına eklenmez. `frontend/js/backend-config.js` içindeki publishable anahtar istemci anahtarıdır; tek başına tablo politikalarını aşmaz.

## Android WebView

Android, yerel `WebViewAssetLoader` kökenini veya ayrıca yapılandırılmış HTTPS kökenini içeride tutar; diğer HTTPS bağlantıları sistem tarayıcısında açılır. JavaScript, yerel web uygulamasının çalışması için açıktır; dosya sistemi erişimi kapalıdır. Kamera/galeri aktarımı Android seçicileri ve sınırlandırılmış `FileProvider` üzerinden yürür. Cleartext trafik ve Android yedeklemesi kapalıdır. Release derlemesinde küçültme açık ve `@JavascriptInterface` metotları ProGuard tarafından korunur. `debuggable` Android Gradle tarafından yapı türüne göre belirlenir: debug derlemesi hata ayıklanabilir, release derlemesi değildir.

WebView yerel köken ve RLS doğrulamaları kaynak kod incelemesi ile kontrol edilmiştir. Üretim güvenliğini kesinleştirmek için imzalı release APK üzerinde gerçek cihaz kabul testi ayrıca yapılmalıdır.
