package com.souqna.app;

import android.Manifest;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.webkit.CookieManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebChromeClient;
import android.webkit.WebChromeClient.FileChooserParams;
import android.webkit.ValueCallback;

import androidx.appcompat.app.AppCompatActivity;
import androidx.core.app.ActivityCompat;
import androidx.core.content.ContextCompat;

import com.google.firebase.messaging.FirebaseMessaging;

public class MainActivity extends AppCompatActivity {
    private static final String CHANNEL_ID = "souqna_orders";
    private WebView webView;
    private ValueCallback<Uri[]> filePathCallback;
    private static final int FILE_CHOOSER_REQUEST = 1002;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        createNotificationChannels();

        webView = new WebView(this);
        setContentView(webView);

        // Kashier hosted checkout and 3-D Secure may rely on third-party cookies inside the iframe.
        CookieManager cookieManager = CookieManager.getInstance();
        cookieManager.setAcceptCookie(true);
        cookieManager.setAcceptThirdPartyCookies(webView, true);

        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(true);

        // Enable JavaScript alert(), confirm(), and prompt() dialogs used by the
        // product edit/delete buttons in the Souqna WebView UI.
        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                if (filePathCallback != null) filePathCallback.onReceiveValue(null);
                filePathCallback = callback;
                try {
                    Intent intent = params.createIntent();
                    startActivityForResult(intent, FILE_CHOOSER_REQUEST);
                } catch (Exception e) {
                    filePathCallback = null;
                    callback.onReceiveValue(null);
                    return false;
                }
                return true;
            }
        });
        webView.addJavascriptInterface(new SouqnaBridge(this), "SouqnaAndroid");
        webView.loadUrl("file:///android_asset/index.html");

        if (Build.VERSION.SDK_INT >= 33 &&
                ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) {
            ActivityCompat.requestPermissions(
                    this,
                    new String[]{Manifest.permission.POST_NOTIFICATIONS},
                    1001
            );
        }

        FirebaseMessaging.getInstance().getToken()
                .addOnSuccessListener(token ->
                        getSharedPreferences("souqna", MODE_PRIVATE)
                                .edit().putString("fcm_token", token).apply());
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == FILE_CHOOSER_REQUEST) {
            if (filePathCallback != null) {
                Uri[] results = (resultCode == RESULT_OK && data != null)
                        ? FileChooserParams.parseResult(resultCode, data) : null;
                filePathCallback.onReceiveValue(results);
                filePathCallback = null;
            }
        }
    }

    private void createNotificationChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManager manager = getSystemService(NotificationManager.class);
            createChannel(manager, "souqna_orders", "طلبات سوقنا", "الطلبات الجديدة وتحديثات حالتها");
            createChannel(manager, "souqna_promotions", "عروض سوقنا", "العروض والخصومات");
            createChannel(manager, "souqna_account", "تنبيهات حساب سوقنا", "التنبيهات المهمة المتعلقة بحسابك");
            createChannel(manager, "souqna_new_items", "جديد سوقنا", "المنتجات والإعلانات الجديدة");
        }
    }

    private void createChannel(NotificationManager manager, String id, String name, String description) {
        NotificationChannel channel = new NotificationChannel(id, name, NotificationManager.IMPORTANCE_HIGH);
        channel.setDescription(description);
        // Allow supported Android launchers to show a badge/dot on the Souqna app icon.
        channel.setShowBadge(true);
        manager.createNotificationChannel(channel);
    }

    public static class SouqnaBridge {
        private final Context context;

        SouqnaBridge(Context context) {
            this.context = context;
        }

        @JavascriptInterface
        public String getFcmToken() {
            return context.getSharedPreferences("souqna", Context.MODE_PRIVATE)
                    .getString("fcm_token", "");
        }

        @JavascriptInterface
        public boolean setNotificationPreference(String type, boolean enabled) {
            if (!"orders".equals(type) && !"promotions".equals(type)
                    && !"account".equals(type) && !"new_items".equals(type)) return false;
            context.getSharedPreferences("souqna", Context.MODE_PRIVATE)
                    .edit().putBoolean("notification_" + type, enabled).apply();
            return true;
        }
    }
}
