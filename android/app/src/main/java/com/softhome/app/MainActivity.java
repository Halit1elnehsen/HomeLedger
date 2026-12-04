package com.softhome.app;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.view.View;
import android.graphics.Color;
import android.os.Build;
import android.webkit.JavascriptInterface;
import androidx.core.view.WindowInsetsControllerCompat;
import android.content.ClipData;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Bundle;
import android.provider.MediaStore;
import android.provider.Settings;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.widget.Toast;
import androidx.activity.OnBackPressedCallback;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.appcompat.app.AlertDialog;
import androidx.appcompat.app.AppCompatActivity;
import androidx.core.content.ContextCompat;
import androidx.core.content.FileProvider;
import androidx.core.app.NotificationManagerCompat;
import androidx.webkit.WebViewAssetLoader;
import androidx.webkit.WebViewClientCompat;
import java.io.File;
import java.io.IOException;
import com.google.firebase.FirebaseApp;
import com.google.firebase.messaging.FirebaseMessaging;

public class MainActivity extends AppCompatActivity {
    private static MainActivity activeActivity;
    private WebView webView;
    private ValueCallback<Uri[]> uploadMessage;
    private Uri cameraUri;
    private File cameraFile;
    private boolean pushPromptRequested = false;
    private final ActivityResultLauncher<String> notificationPermission = registerForActivityResult(
            new ActivityResultContracts.RequestPermission(), granted -> {
                if (granted || Build.VERSION.SDK_INT < 33) {
                    getSharedPreferences("appearance", MODE_PRIVATE).edit()
                            .putBoolean("push_enabled", true).apply();
                    registerPushToken();
                }
            });

    private final ActivityResultLauncher<String> galleryPicker = registerForActivityResult(
            new ActivityResultContracts.GetContent(), uri -> finishUpload(uri));

    private final ActivityResultLauncher<Intent> cameraPicker = registerForActivityResult(
            new ActivityResultContracts.StartActivityForResult(), result -> {
                Uri resultUri = result.getResultCode() == Activity.RESULT_OK
                        && cameraFile != null && cameraFile.length() > 0 ? cameraUri : null;
                if (resultUri == null) discardCameraFile();
                finishUpload(resultUri);
                cameraUri = null;
                cameraFile = null;
            });

    private final ActivityResultLauncher<String> cameraPermission = registerForActivityResult(
            new ActivityResultContracts.RequestPermission(), granted -> {
                if (granted) openCamera();
                else {
                    Toast.makeText(this, "Kamera izni verilmedi. Fotoğrafı galeriden seçebilirsin.", Toast.LENGTH_LONG).show();
                    finishUpload(null);
                }
            });

    @SuppressLint("SetJavaScriptEnabled")
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        activeActivity = this;
        setContentView(R.layout.activity_main);
        webView = findViewById(R.id.webview);
        webView.setOverScrollMode(View.OVER_SCROLL_NEVER);
        applySystemTheme(getSharedPreferences("appearance", MODE_PRIVATE).getString("theme", "light"));
        webView.addJavascriptInterface(new AppearanceBridge(), "SoftHomeNative");
        createNotificationChannel();
        cleanOldPhotos();

        final WebViewAssetLoader assetLoader = new WebViewAssetLoader.Builder()
                .addPathHandler("/assets/", new WebViewAssetLoader.AssetsPathHandler(this))
                .build();
        WebSettings webSettings = webView.getSettings();
        webSettings.setJavaScriptEnabled(true);
        webSettings.setDomStorageEnabled(true);
        webSettings.setDatabaseEnabled(true);
        webSettings.setAllowFileAccess(false);
        webSettings.setAllowContentAccess(true);
        webSettings.setMediaPlaybackRequiresUserGesture(false);
        // The page has a responsive viewport; don't shrink wide content to fit the screen.
        webSettings.setLoadWithOverviewMode(false);
        webSettings.setUseWideViewPort(true);
        webView.setWebViewClient(new WebViewClientCompat() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                return assetLoader.shouldInterceptRequest(request.getUrl());
            }

            // The native bridge must never be reachable from foreign pages: anything outside
            // the app's own origin opens in the system browser instead of this WebView.
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                Uri target = request.getUrl();
                if (isTrustedOrigin(target)) return false;
                if ("https".equals(target.getScheme())) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, target)); }
                    catch (ActivityNotFoundException ignored) { }
                }
                return true;
            }
        });
        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                finishUpload(null);
                uploadMessage = callback;
                if (params.isCaptureEnabled()) requestCamera();
                else new AlertDialog.Builder(MainActivity.this)
                        .setTitle("Fatura fotoğrafı")
                        .setItems(new String[]{"Kamerayla çek", "Galeriden seç"}, (dialog, index) -> {
                            if (index == 0) requestCamera();
                            else openGallery();
                        })
                        .setOnCancelListener(dialog -> finishUpload(null))
                        .show();
                return true;
            }
        });
        getOnBackPressedDispatcher().addCallback(this, new OnBackPressedCallback(true) {
            private boolean awaitingPage = false;

            @Override
            public void handleOnBackPressed() {
                if (awaitingPage) return;
                awaitingPage = true;
                webView.evaluateJavascript("Boolean(window.SoftHomeBack && window.SoftHomeBack())", handled -> {
                    awaitingPage = false;
                    if (isFinishing() || isDestroyed() || "true".equals(handled)) return;
                    if (webView.canGoBack()) webView.goBack();
                    else {
                        setEnabled(false);
                        getOnBackPressedDispatcher().onBackPressed();
                        setEnabled(true);
                    }
                });
            }
        });
        webView.loadUrl(BuildConfig.SOFT_HOME_URL.isEmpty()
                ? "https://appassets.androidplatform.net/assets/index.html" : BuildConfig.SOFT_HOME_URL);
    }

    private boolean isTrustedOrigin(Uri uri) {
        String scheme = uri.getScheme();
        if ("blob".equals(scheme)) {
            String value = uri.toString();
            if (value.startsWith("blob:https://appassets.androidplatform.net/")) return true;
            if (BuildConfig.SOFT_HOME_URL.isEmpty()) return false;
            Uri configured = Uri.parse(BuildConfig.SOFT_HOME_URL);
            return value.startsWith("blob:" + httpsOrigin(configured) + "/");
        }
        if (!"https".equals(scheme)) return false;
        Uri appAssets = Uri.parse("https://appassets.androidplatform.net");
        if (sameHttpsOrigin(uri, appAssets)) return true;
        return !BuildConfig.SOFT_HOME_URL.isEmpty()
                && sameHttpsOrigin(uri, Uri.parse(BuildConfig.SOFT_HOME_URL));
    }

    private boolean sameHttpsOrigin(Uri left, Uri right) {
        return "https".equals(left.getScheme()) && "https".equals(right.getScheme())
                && left.getHost() != null && left.getHost().equalsIgnoreCase(right.getHost())
                && effectiveHttpsPort(left) == effectiveHttpsPort(right);
    }

    private int effectiveHttpsPort(Uri uri) {
        return uri.getPort() == -1 ? 443 : uri.getPort();
    }

    private String httpsOrigin(Uri uri) {
        return "https://" + uri.getHost()
                + (effectiveHttpsPort(uri) == 443 ? "" : ":" + effectiveHttpsPort(uri));
    }

    private void applySystemTheme(String theme) {
        boolean dark = "dark".equals(theme);
        int background = Color.parseColor(dark ? "#17231e" : "#f4f6f2");
        int navigation = Color.parseColor(dark ? "#21312a" : "#fbfcfa");
        getWindow().setStatusBarColor(background);
        getWindow().setNavigationBarColor(navigation);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            getWindow().setNavigationBarContrastEnforced(false);
            getWindow().setStatusBarContrastEnforced(false);
        }
        WindowInsetsControllerCompat controller = new WindowInsetsControllerCompat(getWindow(), getWindow().getDecorView());
        controller.setAppearanceLightStatusBars(!dark);
        controller.setAppearanceLightNavigationBars(!dark);
        if (webView != null) webView.setBackgroundColor(background);
    }

    public final class AppearanceBridge {
        @JavascriptInterface
        public void setTheme(String theme) {
            if (!"dark".equals(theme) && !"light".equals(theme)) return;
            runOnUiThread(() -> {
                applySystemTheme(theme);
                if (!theme.equals(getSharedPreferences("appearance", MODE_PRIVATE).getString("theme", "light")))
                    getSharedPreferences("appearance", MODE_PRIVATE).edit().putString("theme", theme).apply();
            });
        }

        @JavascriptInterface
        public void enableExpenseNotifications() {
            runOnUiThread(() -> {
                if (!BuildConfig.FIREBASE_CONFIGURED || pushPromptRequested) return;
                pushPromptRequested = true;
                android.content.SharedPreferences preferences = getSharedPreferences("appearance", MODE_PRIVATE);
                if (preferences.getBoolean("push_prompted", false)) {
                    boolean notificationsAllowed = NotificationManagerCompat.from(MainActivity.this)
                            .areNotificationsEnabled() && (Build.VERSION.SDK_INT < 33
                            || ContextCompat.checkSelfPermission(MainActivity.this,
                            Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED);
                    if (notificationsAllowed && (preferences.getBoolean("push_enabled", false)
                            || !preferences.getBoolean("push_declined", false))) {
                        preferences.edit().putBoolean("push_enabled", true).apply();
                        registerPushToken();
                    }
                    return;
                }
                preferences.edit().putBoolean("push_prompted", true).apply();
                new AlertDialog.Builder(MainActivity.this)
                    .setTitle("Ev harcaması bildirimleri")
                    .setMessage("Ev arkadaşların ortak harcama eklediğinde, uygulama kapalı olsa bile haber verelim mi?")
                    .setCancelable(false)
                    .setNegativeButton("Şimdi değil", (dialog, which) ->
                            preferences.edit().putBoolean("push_declined", true).apply())
                    .setPositiveButton("Bildirimleri aç", (dialog, which) -> {
                        preferences.edit().putBoolean("push_declined", false).apply();
                        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(
                                MainActivity.this, Manifest.permission.POST_NOTIFICATIONS)
                                != PackageManager.PERMISSION_GRANTED) {
                            notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS);
                        } else {
                            preferences.edit().putBoolean("push_enabled", true).apply();
                            registerPushToken();
                        }
                    }).show();
            });
        }

        @JavascriptInterface
        public void openExpenseNotificationSettings() {
            runOnUiThread(() -> {
                if (!BuildConfig.FIREBASE_CONFIGURED) return;
                getSharedPreferences("appearance", MODE_PRIVATE).edit()
                        .putBoolean("push_declined", false).apply();
                Intent settings = new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, getPackageName());
                try { startActivity(settings); }
                catch (RuntimeException ignored) {
                    startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:" + getPackageName())));
                }
            });
        }
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        NotificationChannel channel = new NotificationChannel(
                "household_expenses", "Ev harcamaları", NotificationManager.IMPORTANCE_DEFAULT);
        channel.setDescription("Ev arkadaşlarının eklediği ortak harcamalar");
        getSystemService(NotificationManager.class).createNotificationChannel(channel);
    }

    private void registerPushToken() {
        if (FirebaseApp.initializeApp(this) == null) {
            Toast.makeText(this, "Bildirimler için Firebase yapılandırması henüz eklenmemiş.", Toast.LENGTH_LONG).show();
            return;
        }
        FirebaseMessaging.getInstance().getToken().addOnSuccessListener(token -> {
            if (webView != null) webView.evaluateJavascript(
                    "window.HomeLedgerPushToken && window.HomeLedgerPushToken(" +
                            org.json.JSONObject.quote(token) + ")", null);
        }).addOnFailureListener(error ->
                Toast.makeText(this, "Bildirim kaydı yapılamadı. Daha sonra tekrar deneyebilirsin.", Toast.LENGTH_LONG).show());
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (webView == null || !BuildConfig.FIREBASE_CONFIGURED) return;
        android.content.SharedPreferences preferences = getSharedPreferences("appearance", MODE_PRIVATE);
        boolean permissionGranted = NotificationManagerCompat.from(this).areNotificationsEnabled()
                && (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(
                this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED);
        if (preferences.getBoolean("push_prompted", false)
                && !preferences.getBoolean("push_declined", false) && permissionGranted) {
            preferences.edit().putBoolean("push_enabled", true).apply();
            registerPushToken();
        }
    }

    static void deliverPushToken(String token) {
        MainActivity activity = activeActivity;
        if (activity == null || activity.webView == null) return;
        activity.runOnUiThread(() -> activity.webView.evaluateJavascript(
                "window.HomeLedgerPushToken && window.HomeLedgerPushToken(" +
                        org.json.JSONObject.quote(token) + ")", null));
    }

    private void requestCamera() {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                == PackageManager.PERMISSION_GRANTED) openCamera();
        else cameraPermission.launch(Manifest.permission.CAMERA);
    }

    private void openGallery() {
        try { galleryPicker.launch("image/*"); }
        catch (RuntimeException error) {
            Toast.makeText(this, "Fotoğraf seçici açılamadı.", Toast.LENGTH_LONG).show();
            finishUpload(null);
        }
    }

    private void openCamera() {
        try {
            File directory = new File(getCacheDir(), "receipts");
            if (!directory.isDirectory() && !directory.mkdirs()) throw new IOException("Photo cache unavailable");
            cameraFile = File.createTempFile("receipt-", ".jpg", directory);
            cameraUri = FileProvider.getUriForFile(this, getPackageName() + ".files", cameraFile);
            Intent intent = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
            intent.putExtra(MediaStore.EXTRA_OUTPUT, cameraUri);
            intent.setClipData(ClipData.newRawUri("receipt", cameraUri));
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            cameraPicker.launch(intent);
        } catch (IOException | RuntimeException error) {
            discardCameraFile();
            Toast.makeText(this, "Kamera açılamadı. Fotoğrafı galeriden seçebilirsin.", Toast.LENGTH_LONG).show();
            finishUpload(null);
        }
    }

    private void finishUpload(Uri uri) {
        ValueCallback<Uri[]> callback = uploadMessage;
        uploadMessage = null;
        if (callback != null) callback.onReceiveValue(uri == null ? null : new Uri[]{uri});
    }

    private void discardCameraFile() {
        if (cameraFile != null) cameraFile.delete();
        cameraFile = null;
        cameraUri = null;
    }

    private void cleanOldPhotos() {
        File[] photos = new File(getCacheDir(), "receipts").listFiles();
        if (photos == null) return;
        long cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000;
        for (File photo : photos) if (photo.isFile() && photo.lastModified() < cutoff) photo.delete();
    }

    @Override
    protected void onDestroy() {
        if (activeActivity == this) activeActivity = null;
        finishUpload(null);
        super.onDestroy();
    }
}
