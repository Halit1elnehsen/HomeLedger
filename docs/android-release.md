# Android release

Android için dağıtılan istemci `mobile/` altındaki Flutter uygulamasıdır. Android uygulama kimliği mevcut kurulumlarla uyum için `com.softhome.app` olarak korunur. Kaynak sürümü `mobile/pubspec.yaml` içinden okunur; release etiketi bu sürümle aynı olmalıdır.

## İmzalama anahtarını koru

Mevcut uygulamayı güncellemek için APK aynı özel Android anahtarıyla imzalanmalıdır. Başka anahtar kullanılırsa Android bunu normal güncelleme olarak kabul etmez. Keystore ve parolaları Git'e, APK'ya veya sohbete koyma; kayıp anahtar için yeni bir anahtar üretmek eski kurulumların güncellenememesine yol açabilir.

GitHub Actions → Settings → Secrets and variables → Actions altında şu repository secret'ları kullanılır:

- `SOFTHOME_KEYSTORE_BASE64`
- `SOFTHOME_KEYSTORE_PASSWORD`
- `SOFTHOME_KEY_ALIAS`
- `SOFTHOME_KEY_PASSWORD`
- `HOMELEDGER_FIREBASE_CONFIG_JSON` — Firebase Android `google-services.json` dosyasının içeriği

Secret değerleri bu depoya yazılmaz. Workflow keystore'u ve Firebase yapılandırmasını yalnızca geçici runner klasöründe kullanır, iş tamamlanınca dosyaları temizler.

## Yerel debug derlemesi

Flutter 3.44.8, Java 17 ve Android SDK 36 gerekir. `mobile/` klasöründe:

```powershell
flutter pub get
flutter analyze
flutter build apk --debug
```

Debug APK `mobile/build/app/outputs/flutter-apk/app-debug.apk` konumundadır. Dağıtım imzası taşımaz ve kullanıcılara güncelleme olarak verilmemelidir.

## İmzalı release

Release workflow'u **Actions → Signed Android release** içinden elle başlatılır. Etiket, `mobile/pubspec.yaml` sürümüyle eşleşmelidir (ör. `1.9.0+16` için `v1.9.0`). Workflow Flutter release APK'sını üretir, imzayı doğrular ve `HomeLedger.apk` olarak GitHub Release'e ekler. Canlı Supabase migration'ı bu workflow tarafından uygulanmaz.

Yayınlanan APK'lar [HomeLedger Releases](https://github.com/Halit1elnehsen/HomeLedger/releases) sayfasındadır. APK Git kaynak ağacına eklenmez.

## Telefonda yayın öncesi kontrol

Gerçek telefonda en azından mevcut kurulumun üstüne güncelleme, giriş, yeni kayıt, ev kurma ve davet koduyla katılma, harcama ekleme/düzenleme/silme, kamera ve galeri fotoğrafı, koyu/açık tema, profil ve bildirim iznini kontrol et. İki hesapla aynı eve girip harcama bildiriminin diğer cihazda geldiğini de doğrula.

Derleme, fiziksel telefon kabul kontrolü yerine geçmez. Bu çalışma yerel kaynakları hazırlar; APK yayınlamaz ve GitHub'a push yapmaz.
