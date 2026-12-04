package com.softhome.app;

import android.app.PendingIntent;
import android.content.Intent;
import android.graphics.Color;
import android.os.Build;
import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;
import com.google.firebase.messaging.FirebaseMessagingService;
import com.google.firebase.messaging.RemoteMessage;

public final class ExpenseMessagingService extends FirebaseMessagingService {
    @Override
    public void onNewToken(String token) {
        super.onNewToken(token);
        MainActivity.deliverPushToken(token);
    }

    @Override
    public void onMessageReceived(RemoteMessage message) {
        super.onMessageReceived(message);
        RemoteMessage.Notification notice = message.getNotification();
        if (notice == null) return; // Background notification payloads are displayed by Android.

        Intent openApp = new Intent(this, MainActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent pending = PendingIntent.getActivity(this, 0, openApp,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, "household_expenses")
                .setSmallIcon(R.drawable.ic_notification)
                .setColor(Color.rgb(242, 158, 79))
                .setContentTitle(notice.getTitle() == null ? "HomeLedger" : notice.getTitle())
                .setContentText(notice.getBody() == null ? "Yeni bir ev harcaması eklendi." : notice.getBody())
                .setStyle(new NotificationCompat.BigTextStyle().bigText(notice.getBody()))
                .setContentIntent(pending)
                .setAutoCancel(true)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT);
        NotificationManagerCompat.from(this).notify(
                (int) (System.currentTimeMillis() & 0x7fffffff), builder.build());
    }
}
