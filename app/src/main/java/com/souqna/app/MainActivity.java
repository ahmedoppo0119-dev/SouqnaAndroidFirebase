package com.souqna.app;

import android.Manifest;
import android.app.AlertDialog;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.webkit.CookieManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebChromeClient.FileChooserParams;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.webkit.ValueCallback;
import android.widget.Toast;

import androidx.appcompat.app.AppCompatActivity;
import androidx.core.app.ActivityCompat;
import androidx.core.content.ContextCompat;

import com.google.firebase.messaging.FirebaseMessaging;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.ArrayList;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class MainActivity extends AppCompatActivity {
    private static final String CHANNEL_ID = "souqna_orders";
    private static final String SUPABASE_URL = "https://mqdskheimwtgnekszjxt.supabase.co";
    private static final String SUPABASE_KEY = "sb_publishable_hAvTqtFmwpreVLl38w9G6g_YB_U4pb1";
    private static final String STORE_URL = "https://play.google.com/store/apps/details?id=com.souqna.barq";
    private static final String PREFS = "souqna_update_policy";
    private static final ExecutorService UPDATE_EXECUTOR = Executors.newSingleThreadExecutor();

    private WebView webView;
    private JSONObject pendingNotificationData;
    private ValueCallback<Uri[]> filePathCallback;
    private static final int FILE_CHOOSER_REQUEST = 1002;
    private AlertDialog forceUpdateDialog;
    private volatile boolean policyCheckInProgress = false;
    private volatile boolean firstPolicyCheckFinished = false;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        createNotificationChannels();

        webView = new WebView(this);
        queueNotificationIntent(getIntent());
        webView.setWebViewClient(new WebViewClient() {
            @Override
            public void onPageFinished(WebView view, String url) {
                super.onPageFinished(view, url);
                dispatchPendingNotification();
            }
        });
        webView.setVisibility(View.INVISIBLE);
        setContentView(webView);

        CookieManager cookieManager = CookieManager.getInstance();
        cookieManager.setAcceptCookie(true);
        cookieManager.setAcceptThirdPartyCookies(webView, true);

        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(true);
        // Allow managed advertisement videos to autoplay with sound inside the app WebView.
        settings.setMediaPlaybackRequiresUserGesture(false);

        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback,
                                             FileChooserParams params) {
                if (filePathCallback != null) filePathCallback.onReceiveValue(null);
                filePathCallback = callback;
                try {
                    Intent intent = params.createIntent();
                    if (params.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE) {
                        intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                    }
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

        if (Build.VERSION.SDK_INT >= 33 &&
                ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) {
            ActivityCompat.requestPermissions(this,
                    new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1001);
        }

        FirebaseMessaging.getInstance().getToken().addOnSuccessListener(token ->
                getSharedPreferences("souqna", MODE_PRIVATE).edit()
                        .putString("fcm_token", token).apply());

        checkUpdatePolicy(true);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        queueNotificationIntent(intent);
        dispatchPendingNotification();
    }

    private void queueNotificationIntent(Intent intent) {
        if (intent == null) return;
        String raw = intent.getStringExtra("souqna_notification_data");
        try {
            if (raw != null && !raw.isEmpty()) {
                pendingNotificationData = new JSONObject(raw);
                return;
            }
            Bundle extras = intent.getExtras();
            if (extras == null) return;
            JSONObject data = new JSONObject();
            for (String key : extras.keySet()) {
                Object value = extras.get(key);
                if (value instanceof String && !key.startsWith("google.") && !key.startsWith("gcm.")) {
                    data.put(key, (String) value);
                }
            }
            if (data.length() > 0) pendingNotificationData = data;
        } catch (Exception ignored) { pendingNotificationData = null; }
    }

    private void dispatchPendingNotification() {
        if (webView == null || pendingNotificationData == null || webView.getUrl() == null) return;
        final String payload = pendingNotificationData.toString();
        pendingNotificationData = null;
        webView.evaluateJavascript(
                "if(window.souqnaOpenNotificationFromNative){window.souqnaOpenNotificationFromNative(" + JSONObject.quote(payload) + ");}",
                null
        );
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (webView != null && firstPolicyCheckFinished) checkUpdatePolicy(false);
    }

    private JSONObject readCachedPolicy() {
        try {
            String raw = getSharedPreferences(PREFS, MODE_PRIVATE).getString("policy", "");
            if (raw == null || raw.isEmpty()) return null;
            return new JSONObject(raw);
        } catch (Exception ignored) {
            return null;
        }
    }

    private JSONObject fetchUpdatePolicy() throws Exception {
        String endpoint = SUPABASE_URL
                + "/rest/v1/souqna_app_update_policy?id=eq.1"
                + "&select=minimum_version_code,force_update,store_url,message_ar&limit=1";
        HttpURLConnection connection = (HttpURLConnection) new URL(endpoint).openConnection();
        try {
            connection.setRequestMethod("GET");
            connection.setConnectTimeout(5000);
            connection.setReadTimeout(5000);
            connection.setRequestProperty("apikey", SUPABASE_KEY);
            connection.setRequestProperty("Accept", "application/json");
            int status = connection.getResponseCode();
            InputStream stream = status >= 200 && status < 300
                    ? connection.getInputStream() : connection.getErrorStream();
            if (status < 200 || status >= 300) {
                throw new IllegalStateException("Update policy request failed: HTTP " + status);
            }
            StringBuilder body = new StringBuilder();
            try (BufferedReader reader = new BufferedReader(
                    new InputStreamReader(stream, StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) body.append(line);
            }
            JSONArray rows = new JSONArray(body.toString());
            if (rows.length() == 0) throw new IllegalStateException("Update policy is missing");
            JSONObject policy = rows.getJSONObject(0);
            getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                    .putString("policy", policy.toString()).apply();
            return policy;
        } finally {
            connection.disconnect();
        }
    }

    private void checkUpdatePolicy(boolean initial) {
        if (policyCheckInProgress || isFinishing()) return;
        policyCheckInProgress = true;
        UPDATE_EXECUTOR.execute(() -> {
            JSONObject policy = null;
            try {
                policy = fetchUpdatePolicy();
            } catch (Exception ignored) {
                policy = readCachedPolicy();
            }
            final JSONObject finalPolicy = policy;
            runOnUiThread(() -> {
                policyCheckInProgress = false;
                firstPolicyCheckFinished = true;
                applyUpdatePolicy(finalPolicy, initial);
            });
        });
    }

    private void applyUpdatePolicy(JSONObject policy, boolean initial) {
        if (isFinishing()) return;
        int minimumVersion = 0;
        boolean forceUpdate = false;
        String storeUrl = STORE_URL;
        String message = "يتوفر تحديث جديد لتطبيق سوقنا برق. يرجى تحديث التطبيق للمتابعة.";
        if (policy != null) {
            minimumVersion = policy.optInt("minimum_version_code", 0);
            forceUpdate = policy.optBoolean("force_update", false);
            storeUrl = policy.optString("store_url", STORE_URL);
            message = policy.optString("message_ar", message);
        }

        int installedVersion = 0;
        try {
            installedVersion = getPackageManager()
                    .getPackageInfo(getPackageName(), 0).versionCode;
        } catch (Exception ignored) { }

        boolean mustUpdate = forceUpdate && minimumVersion > installedVersion;
        if (mustUpdate) {
            showForceUpdateDialog(message, storeUrl);
            if (webView != null) webView.setVisibility(View.INVISIBLE);
            return;
        }

        if (forceUpdateDialog != null && forceUpdateDialog.isShowing()) {
            forceUpdateDialog.dismiss();
            forceUpdateDialog = null;
        }
        if (webView != null) {
            if (webView.getUrl() == null) webView.loadUrl("file:///android_asset/index.html");
            webView.setVisibility(View.VISIBLE);
        }
    }

    private void showForceUpdateDialog(String message, String storeUrl) {
        if (isFinishing()) return;
        if (forceUpdateDialog != null && forceUpdateDialog.isShowing()) return;

        forceUpdateDialog = new AlertDialog.Builder(this)
                .setTitle("تحديث مطلوب لتطبيق سوقنا برق")
                .setMessage(message)
                .setCancelable(false)
                .setPositiveButton("تحديث التطبيق الآن", null)
                .create();
        forceUpdateDialog.setCanceledOnTouchOutside(false);
        forceUpdateDialog.setOnShowListener(dialog -> forceUpdateDialog.getButton(AlertDialog.BUTTON_POSITIVE)
                .setOnClickListener(v -> openPlayStore(storeUrl)));
        forceUpdateDialog.show();
        forceUpdateDialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> openPlayStore(storeUrl));
    }

    private void openPlayStore(String storeUrl) {
        String target = (storeUrl == null || storeUrl.trim().isEmpty()) ? STORE_URL : storeUrl.trim();
        try {
            Intent market = new Intent(Intent.ACTION_VIEW,
                    Uri.parse("market://details?id=com.souqna.barq"));
            market.setPackage("com.android.vending");
            startActivity(market);
        } catch (Exception unavailable) {
            try {
                startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(target)));
            } catch (Exception e) {
                Toast.makeText(this, "تعذر فتح صفحة التطبيق. تحقق من اتصال الإنترنت.", Toast.LENGTH_LONG).show();
            }
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == FILE_CHOOSER_REQUEST && filePathCallback != null) {
            Uri[] results = null;
            if (resultCode == RESULT_OK && data != null) {
                ArrayList<Uri> selectedUris = new ArrayList<>();

                // Some Android document providers return multiple selections in ClipData
                // while FileChooserParams.parseResult() may return only the primary URI.
                ClipData clipData = data.getClipData();
                if (clipData != null) {
                    for (int i = 0; i < clipData.getItemCount(); i++) {
                        Uri uri = clipData.getItemAt(i).getUri();
                        if (uri != null && !selectedUris.contains(uri)) selectedUris.add(uri);
                    }
                }

                if (selectedUris.isEmpty()) {
                    Uri[] parsed = FileChooserParams.parseResult(resultCode, data);
                    if (parsed != null) {
                        for (Uri uri : parsed) {
                            if (uri != null && !selectedUris.contains(uri)) selectedUris.add(uri);
                        }
                    }
                }

                if (selectedUris.isEmpty() && data.getData() != null) {
                    selectedUris.add(data.getData());
                }
                if (!selectedUris.isEmpty()) results = selectedUris.toArray(new Uri[0]);
            }
            filePathCallback.onReceiveValue(results);
            filePathCallback = null;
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
        channel.setShowBadge(true);
        manager.createNotificationChannel(channel);
    }

    public static class SouqnaBridge {
        private final Context context;
        SouqnaBridge(Context context) { this.context = context; }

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

