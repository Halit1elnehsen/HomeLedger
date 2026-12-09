# Ev kurma ve davet

Herkes kendi HomeLedger hesabıyla giriş yapar. Hesabında henüz tamamlanmış bir ev yoksa uygulama iki seçenek gösterir: yeni ev kurmak veya davet koduyla mevcut eve katılmak. E-posta doğrulama ayarı için [Supabase e-posta doğrulaması](email-verification.md) belgesine bak.

## Yeni ev kurma

Yeni ev kuran kişi ev adını ve aylık bütçeyi belirler; bu kişi ev yöneticisi olur. Ev hazırlandıktan sonra diğer kişileri davet edebilir.

## Davet koduyla katılma

Ev yöneticisi **Profil → Ev arkadaşını davet et** bölümünden kod üretip ev arkadaşlarıyla paylaşır. Kod yedi gün geçerlidir. Yeni kod oluşturulunca önceki kod geçersiz olur. Kodla katılma, e-posta doğrulama kodundan ayrıdır.

Bir hesap başka eve doğrudan taşınamaz; mevcut evinde harcama/ödeme kaydı varsa veya başka üyeler bulunuyorsa önce güvenli bir ayrılma akışı gerekir. Bu sınır veritabanında da uygulanır.

## Veri erişimi

Ev ve üye verileri sunucu tarafında hesap/ev bağlamı doğrulanarak sunulur. Tablo ve RPC güvenlik modeli için [Supabase veri modeli](../database_schema.md) belgesine bak.
