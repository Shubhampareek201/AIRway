package com.airwayservices.airway

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var alerts: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        alerts = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "airway/job_alerts").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "supported" -> result.success(true)
                    "settings" -> {
                        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        val screen = if (Build.VERSION.SDK_INT >= 26 && manager.areNotificationsEnabled()) {
                            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                .putExtra(Settings.EXTRA_CHANNEL_ID, "airway_job_alerts")
                        } else {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.parse("package:$packageName"))
                        }
                        try {
                            startActivity(screen)
                            result.success(true)
                        } catch (_: android.content.ActivityNotFoundException) {
                            result.success(false)
                        }
                    }
                    "takeOffer" -> {
                        val id = intent.getStringExtra(JobAlertReceiver.OFFER)
                        intent.removeExtra(JobAlertReceiver.OFFER)
                        result.success(id)
                    }
                    "clear" -> {
                        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        val id = call.arguments as? String
                        if (id != null) manager.cancel(JobAlertReceiver.TAG + id, 0)
                        else {
                            intent.removeExtra(JobAlertReceiver.OFFER)
                            manager.activeNotifications.filter { it.tag?.startsWith(JobAlertReceiver.TAG) == true }
                                .forEach { manager.cancel(it.tag, it.id) }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.hasExtra(JobAlertReceiver.OFFER)) alerts?.invokeMethod("opened", null)
    }

    override fun onResume() {
        super.onResume()
        JobAlertReceiver.foreground = true
    }

    override fun onPause() {
        JobAlertReceiver.foreground = false
        super.onPause()
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        createAirwayNotificationChannels()
    }

    private fun createAirwayNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return

        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ringtone = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        val ringtoneAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
            .build()
        val notificationSound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val notificationAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .build()

        val jobAlerts = NotificationChannel(
            "airway_job_alerts",
            "AIRway Job Requests",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Urgent new service requests that need a worker response"
            enableVibration(true)
            setSound(ringtone, ringtoneAttributes)
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }

        val general = NotificationChannel(
            "airway_general",
            "AIRway Updates",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "Booking, account and payment updates"
            setSound(notificationSound, notificationAttributes)
        }

        manager.createNotificationChannels(listOf(jobAlerts, general))
    }
}
