# HomeLedger Android

HomeLedger'ın yerel Android uygulaması Flutter / Dart ile geliştirilir. Ürün özellikleri, veri güvenliği ve Firebase ayarları için [ana README'ye](../README.md) bak.

```bash
flutter pub get
flutter analyze
flutter run
flutter build apk --debug
```

Firebase bildirimleri için `android/app/google-services.json` dosyasını Firebase Console'dan edin. Bu dosya Git'e eklenmez. Android uygulama kimliği `com.softhome.app` olarak kalır; yayın güncellemelerini aynı imza anahtarıyla imzala.
