# HomeLedger

**Ev arkadaşları için ortak gider ve bakiye takibi.**

HomeLedger, evdeki harcamaları ve hesaplaşmaları tek yerde toplar. Herkes kendi hesabıyla giriş yapar; ev yöneticisi olan veya davet koduyla katılan kişiler ortak ev özetini ve harcamaları görür. Kişisel bakiye ise oturum açan kişinin payını gösterir.

## Arayüz

Giriş ekranı, HomeLedger'ın ortak yaşamı ve gider takibini tek yerde toplama yaklaşımını gösterir:

![HomeLedger giriş ekranı](docs/images/homeledger-login.jpg)

- Giriş ve kayıt ekranlarında krem, kahve ve turuncu tonları; masaüstünde bölünmüş, telefonda tek sütunlu düzen.
- Kayıttan sonra iki seçenek: yeni ev kurmak veya ev arkadaşının davet koduyla katılmak. Herkesin ev yöneticisi olması gerekmez.
- Açık/koyu tema seçimi girişte, ev kurulumunda ve uygulama içindeki üst çubukta bulunur.
- Ev özeti ortak toplam gideri ve bütçeyi; kişisel bakiye alanı kullanıcıya ait payı gösterir.
- Harcamalar sayfasında arama ve kategori filtreleri; belirgin tek bir harcama ekleme düğmesi.
- Yerel Manrope yazı tipi, mobil gezinme çubuğu ve Android WebView ile uyumlu düzen.

## Özellikler

- E-posta ile hesap oluşturma; Supabase e-posta doğrulaması açıksa **6 haneli kod** adımı, kapalıysa doğrudan ev kurulumuna geçiş. En az **8 karakterli** parola ile giriş ve parola kurtarma.
- Harcama, kategori, bütçe ve fatura fotoğrafı kaydı; kuruş kaybetmeden eşit paylaşım.
- Harcamayı ekleyen kişi veya ev yöneticisi harcamayı düzenleyebilir ve silebilir.
- Profil içinden ad/e-posta düzenleme ve hesap silme; ev yöneticileri için ev adı ve bütçe ayarları.
- Uygulama açıkken ortak güncellemeler ve bildirim geçmişi; Android'de, izin verilmiş cihazlara uygulama kapalıyken de harcama push bildirimi. Firebase ve Supabase kurulum adımları için [Android bildirim kılavuzuna](docs/android-push-notifications.md) bak.
- Ödeme takibi tekrar kayıtları önler; uygulama gerçek para transferi yapmaz.

## Yerelde çalıştırma ve Android derlemesi

Ön yüzü yerelde açmak için:

```bash
npm ci --prefix frontend
npm run build --prefix frontend
cd frontend
python -m http.server 4173
```

Ardından `http://127.0.0.1:4173` adresini aç. Android varlıkları, `npm run build --prefix frontend` çalışırken `android/app/src/main/assets/` içine eşitlenir.

Debug APK derlemek için Java 17 ve Android SDK 34 gerekir. Push bildirimlerini etkinleştiren release APK için [Firebase ve Supabase kurulumunu](docs/android-push-notifications.md) önce tamamla:

```bash
cd android
./gradlew :app:assembleDebug
```

Paket `android/app/build/outputs/apk/debug/app-debug.apk` konumunda oluşur. Release imzalama adımları için [Android release kılavuzuna](docs/android-release.md) bak. Yayınlanan APK'lar [HomeLedger GitHub Releases](https://github.com/Halit1elnehsen/HomeLedger/releases) sayfasında tutulur.

## Veri ve arka uç

Arka uç Supabase Auth ve PostgreSQL kullanır. Doğrudan istemci tablo erişimi RLS ile kapalıdır; ev verileri oturumu doğrulayan ve ev kimliğini sunucuda belirleyen RPC'ler üzerinden okunur. Fatura deposu herkese açık değildir; dosya işlemleri erişim kontrolü yapan Edge Function üzerinden yürür. Service-role/secret anahtarları yalnızca sunucu ortamında tutulur; Android paketine konmaz. Para tutarları kayan noktalı (`float`) değil, iki basamaklı `numeric` ve kuruş `bigint` alanlarıyla işlenir.

Canlı şemanın kaynak dosyaları `supabase/migrations/` altındadır. Eski `schema.sql` taslağı kullanılmamalıdır; mevcut tablo ve erişim modelinin açıklaması için [veritabanı şema notlarına](database_schema.md) bak.

## Geliştirici notları

- Ürün incelemesi ve yol haritası: [docs/product-review.md](docs/product-review.md)
- İmza ve release bilgileri: [docs/android-release.md](docs/android-release.md)
- Android harcama push bildirimleri: [docs/android-push-notifications.md](docs/android-push-notifications.md)
- Eski .NET uygulaması arşivlenmiştir: [legacy/README.md](legacy/README.md)

Ön yüz testleri: `npm ci --prefix tests/frontend && npm test --prefix tests/frontend`. PostgreSQL geçiş testleri ve arşivlenmiş .NET testleri için ilgili proje klasörlerindeki yönergeleri kullan.
