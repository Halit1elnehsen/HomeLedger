# HomeLedger

**Ev arkadaşlarının ortak giderlerini, harcamaları ve hesaplaşmaları birlikte takip etmesi için.** Herkes kendi hesabıyla giriş yapar; ev kurabilir veya davet koduyla var olan eve katılabilir.

## Arayüz

![HomeLedger giriş ekranı](docs/images/homeledger-login.jpg)

Krem, kahve ve turuncu renkler ürünün ortak görsel dilini oluşturur. Ev özeti ortak toplamı, kişisel bakiye ise yalnızca oturum açan kişinin payını gösterir.

[HomeLedger web uygulamasını aç](https://halit1elnehsen.github.io/HomeLedger/) — sayfa telefona veya bilgisayara PWA olarak kurulabilir.

## Özellikler

- E-posta ile kayıt ve giriş; doğrulama açıksa 6 haneli kod.
- Yeni ev kurma veya davet koduyla mevcut eve katılma.
- Harcama ve fatura fotoğrafı ekleme, düzenleme, arama ve kategoriye göre süzme.
- Harcamaları ev arkadaşları arasında eşit paylaşma ve kimin kime ödeme yapacağını görme.
- Profil, tema, ev ayarları ve bildirim tercihleri.
- Android'de, izin verildiğinde uygulama kapalıyken yeni harcama bildirimi.
- Uygulama içi değişikliklerde ortak ev özetinin güncellenmesi.

## Proje yapısı

| Bölüm | Teknoloji | Konum | Görevi |
|---|---|---|---|
| Android uygulaması | Flutter / Dart | `mobile/` | Yerel Android arayüzü, kamera ve push bildirimleri |
| Web uygulaması ve PWA | HTML / CSS / JavaScript | `frontend/` | Tarayıcı sürümü |
| Veri ve sunucu işlemleri | Supabase, PostgreSQL / SQL, Edge Functions / TypeScript | `supabase/` | Giriş, erişim kuralları ve ortak kayıtlar |
| Eski Android WebView | Java / Android | `android/` | Önceki sürüm ve Android imza geçiş araçları; yeni Android derlemesinde kullanılmaz |
| Eski .NET uygulaması | C# | `legacy/` | Arşiv; HomeLedger'ın güncel uygulaması değildir |

GitHub Languages tüm depoyu gösterir: Dart Android uygulamasında, JavaScript/CSS/HTML web uygulamasında, PL/pgSQL ve TypeScript Supabase tarafında kullanılır; Java ile C# eski uygulama kaynaklarında korunur.

Flutter'a geçiş, mevcut Supabase hesabını veya veritabanını değiştirmez. Android paket kimliği `com.softhome.app` olarak korunur; yayımlanacak güncellemenin aynı Android imza anahtarıyla imzalanması gerekir. Eski Java/WebView kaynakları ve arşivler geri dönüş için depoda tutulur.

## Yerelde çalıştırma

### Web

```bash
npm ci --prefix frontend
npm run build --prefix frontend
cd frontend
python -m http.server 4173
```

Tarayıcıda `http://127.0.0.1:4173` adresini aç.

### Android / Flutter

Flutter 3.44.8, Java 17 ve Android SDK gerekir. Telefonu USB ile bağla veya Android emülatörü aç:

```bash
cd mobile
flutter pub get
flutter analyze
flutter devices
flutter run -d CİHAZ_KİMLİĞİ
```

Yerel debug APK'sı üretmek için `mobile/` içinden:

```bash
flutter build apk --debug
```

APK `mobile/build/app/outputs/flutter-apk/app-debug.apk` konumuna çıkar. Release APK'sı yerelde veya GitHub Actions üzerinden alınabilir; imza bilgileri için [Android release kılavuzuna](docs/android-release.md) bak.

## Firebase bildirim ayarı

Push bildirimlerini açmak için Firebase Android uygulamasının paket adı `com.softhome.app` olmalı. Firebase'den indirilen `google-services.json` dosyasını `mobile/android/app/google-services.json` konumuna koy. Dosya `.gitignore` içindedir ve depoya eklenmemelidir. Firebase kurulum ayrıntıları [Android bildirim kılavuzunda](docs/android-push-notifications.md) bulunur.

Uygulama, Supabase'in herkese açık istemci anahtarıyla çalışır. `service_role` anahtarı, Firebase servis hesabı anahtarı veya imzalama parolası Flutter kaynaklarına, APK'ya ya da Git'e konmaz.

## Veri ve güvenlik

Supabase Auth girişleri yönetir. Ev verileri, oturumu doğrulayan veritabanı RPC'leri ve RLS ile korunur. Fatura deposu herkese açık değildir; erişim Edge Function üzerinden denetlenir. Para hesapları kayan noktalı sayılar yerine kuruş ve sabit hassasiyetli değerlerle yapılır.

Canlı Supabase şemasının sürümlü kaynağı `supabase/migrations/` içindedir. Var olan EF kurulumunu yükseltmek için `supabase/bootstrap/upgrade-existing-supabase.sql` yalnızca ilgili geçişte kullanılır. Migration'lar canlıya uygulanmadan önce gözden geçirilmelidir; release APK oluşturmak veritabanına migration uygulamaz. Flutter ve web istemcileri mevcut Auth, RPC ve Edge Function sözleşmelerini kullanır. Ayrıntılar: [Supabase veri modeli](database_schema.md).

## Geliştirici belgeleri

- [Android bildirimleri](docs/android-push-notifications.md)
- [Android release ve imza](docs/android-release.md)
- [Ev kurma ve davet](docs/household-setup.md)
- [Supabase e-posta doğrulaması](docs/email-verification.md)
- [Veritabanı şema notları](database_schema.md)
- [Arşivlenmiş .NET uygulaması](legacy/README.md)

## GitHub Releases

Dağıtılan APK'lar [HomeLedger Releases](https://github.com/Halit1elnehsen/HomeLedger/releases) sayfasında tutulur. İmzalı APK, release workflow'u elle çalıştırıldığında GitHub Releases'e yayımlanır. Supabase migration'ları ayrı olarak incelenip uygulanır.
