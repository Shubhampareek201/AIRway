package com.airwayservices.airway

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.RingtoneManager
import android.os.Build
import android.widget.RemoteViews

/** Render only opted-in data messages. FlutterFire owns foreground UI and ordinary pushes. */
class JobAlertReceiver : BroadcastReceiver() {
    companion object {
        const val OFFER = "airway.open.offer"
        const val TAG = "airway.job."
        var foreground = false
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != "com.google.android.c2dm.intent.RECEIVE" ||
            intent.getStringExtra("airway_job_card") != "1" ||
            intent.getStringExtra("notification_kind") != "worker_offer" || foreground) return
        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(
                Manifest.permission.POST_NOTIFICATIONS
            ) != PackageManager.PERMISSION_GRANTED) return

        val id = intent.getStringExtra("offer_id")?.toLongOrNull() ?: return
        val slot = intent.getStringExtra("slot_ms")?.toLongOrNull() ?: return
        val remaining = slot - System.currentTimeMillis()
        if (id <= 0 || remaining <= 0) return
        val title = intent.getStringExtra("alert_title") ?: return
        val body = intent.getStringExtra("alert_body").orEmpty()
        val amount = intent.getStringExtra("worker_payout")
        val rewards = intent.getStringExtra("eligible_reward_jobs")?.toIntOrNull() ?: 0
        val open = Intent(context, MainActivity::class.java).apply {
            action = TAG + id
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(OFFER, id.toString())
        }
        val tap = PendingIntent.getActivity(
            context, 0, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(context, "airway_job_alerts").setTimeoutAfter(remaining)
        } else {
            Notification.Builder(context)
                .setPriority(Notification.PRIORITY_MAX)
                .setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION))
        }
        builder.setSmallIcon(R.drawable.ic_job_alert)
            .setContentTitle(title)
            .setContentText(body)
            .setContentIntent(tap)
            .setCategory(Notification.CATEGORY_EVENT)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
        if (!amount.isNullOrBlank()) {
            fun card(expanded: Boolean) = RemoteViews(context.packageName, R.layout.job_alert).apply {
                setTextViewText(R.id.job_amount, "₹" + amount.removeSuffix(".00"))
                val summary = body.substringBefore(" • +")
                setTextViewText(R.id.job_heading, summary.substringBefore(" • "))
                setTextViewText(R.id.job_summary, summary.substringAfter(" • ", title.substringAfter(" • ")))
                if (expanded && rewards > 0) {
                    setTextViewText(R.id.job_bonus, "★ +$rewards after verified completion")
                    setViewVisibility(R.id.job_bonus, android.view.View.VISIBLE)
                }
            }
            builder.setStyle(Notification.DecoratedCustomViewStyle())
                .setCustomContentView(card(false))
                .setCustomHeadsUpContentView(card(true))
                .setCustomBigContentView(card(true))
        }
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(TAG + id, 0, builder.build())
    }
}
