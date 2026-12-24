package com.adventure.onepush

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.os.Looper
import java.net.HttpURLConnection
import java.net.URL

/**
 * Bildirimi SDK'nın çizdiği yol (0.5.0). Sunucu, düğmeli bildirimi Android'e YALNIZ VERİYLE gönderir
 * (`one_goster`): sistem `notification` yüküyle gelen bildirimi arka planda kendisi gösterir ve düğme
 * ekleyemez; düğme ancak bildirimi uygulama süreci çizdiğinde görünür.
 *
 * Dokunuşlar (gövde ve her düğme) uygulamanın başlatıcı ekranını açar; `OnePush.handleIntent(intent)`
 * açılışı ve dokunulan düğmeyi bildirir, bağlantı kancasını çağırır ve bildirimi kapatır. Düğmeler
 * doğrudan ekran açar (yayın alıcısı ya da servis üzerinden değil): Android 12'den beri bildirimden
 * dolaylı ekran açmak engellidir.
 */
object OnePushNotifications {
    const val CHANNEL_ID = "one_push"
    private const val IMAGE_TIMEOUT_MS = 5000

    /** Simge verilmediyse uygulamanın kendi simgesi; o da yoksa sistemin bilgi simgesi (0 geçersizdir, bildirim hiç çıkmaz). */
    fun smallIcon(context: Context, configured: Int?): Int {
        if (configured != null && configured != 0) return configured
        val own = context.applicationInfo.icon
        return if (own != 0) own else android.R.drawable.ic_dialog_info
    }

    /**
     * Bildirimi çizer. Görsel varsa önce indirilir; Android ana iş parçacığında ağ çağrısına izin vermez, bu yüzden
     * ana iş parçacığından çağrıldıysa indirme ve çizim arka planda yapılır (yoksa görsel sessizce düşerdi).
     * Görselsiz bildirim ve arka plandan gelen çağrı (mesaj servisi) olduğu yerde çizilir.
     */
    fun show(context: Context, payload: OnePushPayload, smallIcon: Int, channelName: String = "Bildirimler") {
        val gorselVar = !payload.imageUrl.isNullOrBlank()
        if (gorselVar && Looper.myLooper() == Looper.getMainLooper()) {
            Thread({ runCatching { draw(context, payload, smallIcon, channelName) } }, "onepush-bildirim").start()
            return
        }
        draw(context, payload, smallIcon, channelName)
    }

    private fun draw(context: Context, payload: OnePushPayload, smallIcon: Int, channelName: String) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL_ID, channelName, NotificationManager.IMPORTANCE_DEFAULT))
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        val builder = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(smallIcon)
            .setContentTitle(payload.title ?: "")
            .setContentText(payload.body ?: "")
            .setAutoCancel(true)
            .setContentIntent(tap(context, launch, payload, null))
        val image = bitmap(payload.imageUrl)
        if (image != null) {
            builder.setLargeIcon(image)
            builder.setStyle(Notification.BigPictureStyle().bigPicture(image).bigLargeIcon(null as Bitmap?))
        } else {
            builder.setStyle(Notification.BigTextStyle().bigText(payload.body ?: ""))
        }
        for (b in payload.buttons.take(OnePushButton.MAX)) {
            builder.addAction(Notification.Action.Builder(null as Icon?, b.title, tap(context, launch, payload, b.id)).build())
        }
        nm.notify(payload.notificationId, builder.build())
    }

    /** Düğmeye dokunmak bildirimi kendiliğinden kapatmaz (yalnız gövde kapatır); açılış işlenince kapatılır. */
    fun cancel(context: Context, payload: OnePushPayload) {
        (context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.cancel(payload.notificationId)
    }

    private fun tap(context: Context, launch: Intent, payload: OnePushPayload, buttonId: String?): PendingIntent {
        val i = Intent(launch)
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        i.putExtra(OnePushPayload.ID, payload.pushId)
        payload.pushType?.let { i.putExtra(OnePushPayload.TYPE, it) }
        payload.campaignId?.let { i.putExtra(OnePushPayload.CAMPAIGN, it) }
        payload.deepLink?.let { i.putExtra(OnePushPayload.DEEP_LINK, it) }
        payload.title?.let { i.putExtra(OnePushPayload.TITLE, it) }
        payload.body?.let { i.putExtra(OnePushPayload.BODY, it) }
        payload.buttonsRaw?.let { i.putExtra(OnePushPayload.BUTTONS, it) }
        buttonId?.let { i.putExtra(OnePushPayload.ACTION, it) }
        return PendingIntent.getActivity(context, payload.requestCode(buttonId), i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    /** Görsel indirilemezse bildirim görselsiz çıkar; bildirimin kendisi görsel yüzünden düşmez. Yalnız https. */
    private fun bitmap(url: String?): Bitmap? {
        if (url.isNullOrBlank() || !url.startsWith("https://")) return null
        return try {
            val c = URL(url).openConnection() as HttpURLConnection
            c.connectTimeout = IMAGE_TIMEOUT_MS
            c.readTimeout = IMAGE_TIMEOUT_MS
            try { c.inputStream.use { BitmapFactory.decodeStream(it) } } finally { c.disconnect() }
        } catch (e: Exception) {
            null
        }
    }
}
