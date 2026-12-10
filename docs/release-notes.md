HomeLedger 1.9.3

- Profil, ev ayarları, davet, bildirimler ve harcama pencerelerinin açılmama sorunu düzeltildi.
- İşlem hata mesajları uygulamanın bildirim alanında gösterilir.
- Görsel arayüzde tasarım değişikliği yapılmadı.

HomeLedger 1.9.2

- Giriş ve kayıt ekranına telefonda görünür, uygulama içine gömülü oturma odası görseli eklendi.
- Supabase çalışma alanı isteği 20 saniye içinde yanıt vermezse sonsuz yükleme yerine yeniden bağlanma ekranı gösterilir.
- Aynı e-posta ile yeniden kayıt denendiğinde kodun kesin gönderildiğini söylemeyen, giriş ve parola yenileme yolunu açıklayan metin gösterilir.

HomeLedger 1.9.1

- Bildirim izni daha önce verilmemişse, ev kurma veya davet koduyla katılma başarıyla tamamlandıktan sonra açıklamalı ve tek seferlik olarak sorulur.
- Kullanıcı ertelediğinde ana ekrana geçiş engellenmez; Android'in sistem izin penceresi yalnızca kullanıcı bildirimleri açmayı seçtiğinde gösterilir.
- Profil ekranındaki pasif bildirim satırı kaldırıldı.

HomeLedger 1.9.0

- Android arayüzü aynı Supabase hesabı ve ev verilerini kullanan Flutter/Dart istemcisine taşındı; eski Android WebView kaynakları geri dönüş için tutuldu.
- Bildirim kanalı ve marka renkli açılış/simge eklendi; Android hedef SDK 36'ya yükseltildi.
- Issue #28 için evden ayrılan kişilerin geçmiş hesapları korundu, ödeme ayı UTC sınırlarında hesaplanıyor, yinelenen ödeme istekleri güvenli hale getirildi ve hesap silme tekrarı desteklendi.
- Web PWA korunarak README ve Android yayın yönergeleri güncellendi.
- Yeni veritabanı migration'ı kaynakta bulunur; bu release akışı canlı veritabanına migration uygulamaz.

HomeLedger 1.8.1

- Profil ayarlarından ad ve e-posta değiştirme; e-posta Supabase doğrulamasından sonra güncellenir.
- Android WebView, yalnızca uygulamanın HTTPS kökenini ve bu kökenden üretilen blob önizlemelerini içeride açar; diğer gezinme türlerini engeller.
- Android uygulama sürümü 1.8.1 olarak yükseltildi.

HomeLedger 1.6.0

- Marka HomeLedger olarak güncellendi; yeni Yuva logosu PWA ve Android uygulama simgesine eklendi.
- Android sürümü 1.6.0 olarak yükseltildi.

HomeLedger 1.5.0

- Harcama kaydını ekleyen kişi veya ev yöneticisi harcamayı düzenleyip silebilir.
- Profil ekranından hesap silme ve ortak ev kayıtlarını anonimleştirme desteği eklendi.
- Kayıt ve parola yenilemede en az 8 karakterli parola istenir.
- PWA uygulama kabuğu ile Manrope yazı tipi çevrimdışı kullanım için yerel olarak saklanır.
- Android release derlemesinde kod küçültme etkinleştirildi.

HomeLedger 1.4.1

- Standart release imzasında v1/v2/v3 desteği etkinleştirildi.
- Önceki 1.2 test anahtarından özel anahtara geçişi içeren ayrı APK ve üretim betiği eklendi.
- Geçiş zincirindeki sertifikalar eski APK ve mevcut özel anahtarla karşılaştırıldı. Android API 24–35 imza kontrolleri ve ZIP hizalama kontrolü yapıldı.
- Profil, ev kurma/katılma, paylaşım ve yenileme arayüzleri 1.4.0 ile aynıdır.

Android 9+ üzerinde özel anahtara geçiş desteklenir. Android 7/8 geçiş paketinde eski anahtarı kullanır. Standart ve geçiş paketleri ayrı tutulmalıdır. Fiziksel telefonda kurulum henüz doğrulanmamıştır.
