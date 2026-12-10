package com.souqna.app;

import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.os.Build;

import androidx.core.app.NotificationCompat;

import com.google.firebase.messaging.FirebaseMessagingService;
import com.google.firebase.messaging.RemoteMessage;

public class SouqnaFirebaseMessagingService extends FirebaseMessagingService {
    private static final String CHANNEL_ID = "souqna_orders";

    @Override
    public void onNewToken(String token) {
        getSharedPreferences("souqna", MODE_PRIVATE)
                .edit().putString("fcm_token", token).apply();
    }

    @Override
    public void onMessageReceived(RemoteMessage message) {
        String title = message.getNotification() != null && message.getNotification().getTitle() != null
                ? message.getNotification().getTitle()
                : message.getData().get("title");
        String body = message.getNotification() != null && message.getNotification().getBody() != null
                ? message.getNotification().getBody()
                : message.getData().get("body");

        if (title == null || title.isEmpty()) title = "سوقنا";
        if (body == null || body.isEmpty()) body = "لديك إشعار جديد";

        String type = message.getData().get("notification_type");
        if (type == null || type.isEmpty()) type = message.getData().get("type");
        if (type == null || type.isEmpty()) type = "orders";
        if (!"orders".equals(type) && !"promotions".equals(type)
                && !"account".equals(type) && !"new_items".equals(type)) type = "orders";
        if (!getSharedPreferences("souqna", MODE_PRIVATE)
                .getBoolean("notification_" + type, true)) return;
        String channelId = "souqna_" + type;

        Intent intent = new Intent(this, MainActivity.class);
        intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent pendingIntent = PendingIntent.getActivity(
                this, 0, intent,
                PendingIntent.FLAG_ONE_SHOT | PendingIntent.FLAG_IMMUTABLE
        );

        NotificationManager manager = getSystemService(NotificationManager.class);
        int badgeCount = 1;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            for (android.service.notification.StatusBarNotification active : manager.getActiveNotifications()) {
                if (channelId.equals(active.getNotification().getChannelId())) badgeCount++;
            }
        }

        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, channelId)
                .setSmallIcon(R.drawable.ic_souqna_notification)
                .setContentTitle(title)
                .setContentText(body)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setNumber(badgeCount)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent);

        manager.notify((int) System.currentTimeMillis(), builder.build());
    }
}
