# Supabase e-posta doğrulaması

HomeLedger kayıt, parola kurtarma ve e-posta değiştirme akışlarında Supabase Auth kodlarını kullanır.
Dashboard ayarları GitHub'a gönderilen koddan bağımsızdır.

## Kayıt doğrulaması

Supabase Dashboard → Authentication → Providers → Email bölümündeki **Confirm email** ayarı kayıt deneyimini belirler:

- Açıkken kayıt sonrası uygulama 6 haneli e-posta kodunu ister.
- Kapalıyken Supabase doğrudan oturum döndürür ve uygulama girişe devam eder.

Mevcut hesabın e-posta adresiyle yeniden kayıt denenirse Supabase, hesap varlığını
ifşa etmemek için doğrulama e-postası göndermeden yanıltılmış bir kullanıcı yanıtı
döndürebilir. Böyle bir durumda yeni kayıt kodu beklemek yerine giriş ekranına dön;
şifreyi hatırlamıyorsan **Şifremi unuttum** akışını kullan.

Kodla kayıt kullanılacaksa **Email OTP length** değerini `6` yap. Kodun geçerlilik süresini de aynı Auth ayarlarından belirle.

## E-posta şablonları

Authentication → Email Templates içindeki ilgili şablonlarda `{{ .Token }}` kullan; bu değişken kullanıcıya gönderilen kodu gösterir.

**Confirm signup** konusu: `HomeLedger hesap doğrulama kodun`

```html
<h2>HomeLedger e-posta doğrulaması</h2>
<p>Hesabını doğrulamak için bu 6 haneli kodu uygulamaya yaz:</p>
<p style="font-size:32px;font-weight:bold;letter-spacing:6px">{{ .Token }}</p>
<p>Bu işlemi sen başlatmadıysan e-postayı yok sayabilirsin.</p>
```

**Reset password** konusu: `HomeLedger parola yenileme kodun`

```html
<h2>HomeLedger parola yenileme</h2>
<p>Uygulamadaki parola yenileme ekranına bu kodu yaz:</p>
<p style="font-size:32px;font-weight:bold;letter-spacing:6px">{{ .Token }}</p>
<p>Bu işlemi sen başlatmadıysan e-postayı yok sayabilirsin.</p>
```

E-posta değişikliği için **Change Email Address** şablonunun konusunu HomeLedger e-posta değişikliği kodun yap; gövdede HomeLedger adını ve {{ .Token }} kodunu kullan. Uygulama yeni e-posta adresi için bu kodu ister.

## SMTP

Supabase Authentication → SMTP Settings altında **Sender name** değerini HomeLedger yap ve kendi e-posta sağlayıcını yapılandır. Gmail kullanıyorsan SMTP sunucusu smtp.gmail.com, port 587 ve Google uygulama şifresi gerekir; normal Gmail parolanı kullanma.

SMTP parolası ve sağlayıcı anahtarları yalnızca Supabase ayarlarında saklanır, depoya eklenmez.
