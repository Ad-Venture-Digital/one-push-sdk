package com.adventure.onepush.firebase

import android.content.Context
import android.os.Bundle
import com.adventure.onepush.OnePush
import com.adventure.onepush.OnePushNotifications
import com.adventure.onepush.OnePushPayload
import com.google.firebase.analytics.FirebaseAnalytics
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Çekirdeği Firebase'e bağlar. Misafir modunda `connect()` yalnız OKUR: token'ı
 * `FirebaseMessaging.token` ile alır, uygulama örneği kimliğini FirebaseAnalytics'ten
 * okur, GA4 köprüsünü bağlar; kendi servisini bildirmez — token yenilemesi ve
 * mesajlar uygulamanın mevcut servisinden `OnePush.setPushToken` / `OnePush.handle`
 * ile gelir. Tek sağlayıcı modunda `OnePushMessagingService` manifeste eklenir.
 */
object OnePushFirebase {
    const val CHANNEL_ID = OnePushNotifications.CHANNEL_ID

    fun connect(context: Context) {
        val client = OnePush.client ?: return
        val app = context.applicationContext
        val fa = FirebaseAnalytics.getInstance(app)
        client.analyticsLogger = { name, params -> fa.logEvent(name, bundleOf(params)) }
        fa.appInstanceId.addOnSuccessListener { id -> if (id != null) client.setAppInstanceId(id) }
        FirebaseMessaging.getInstance().token.addOnSuccessListener { t -> if (t != null) client.setPushToken(t) }
    }

    /**
     * Bizim push'umuzu sistem tepsisinde gösterir (data mesajı ya da ön plan). Çizim çekirdektedir
     * (`OnePushNotifications`): düğmeler, görsel ve dokunuş niyetleri orada kurulur. Dokunuş uygulamanın
     * başlatıcı Activity'sini data alanlarıyla açar; orada `OnePush.handleIntent(intent)` açılışı kaydeder.
     */
    fun showNotification(context: Context, payload: OnePushPayload, smallIcon: Int) =
        OnePushNotifications.show(context, payload, smallIcon)

    internal fun bundleOf(params: Map<String, String>): Bundle = Bundle().apply { params.forEach { (k, v) -> putString(k, v) } }
}

/**
 * Tek sağlayıcı modu servisi. Misafir modunda KULLANILMAZ (manifeste girmez).
 * Gösterim için uygulama `smallIcon`u `OnePushMessagingService.smallIcon` ile verir.
 */
open class OnePushMessagingService : FirebaseMessagingService() {
    companion object { @JvmStatic var smallIcon: Int = android.R.drawable.ic_dialog_info }

    override fun onNewToken(token: String) { OnePush.setPushToken(token) }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data
        val payload = OnePushPayload.from(data) ?: return          // bizim değil
        val handled = OnePush.handle(data)                         // SDK başlatılmadıysa false
        // Bildirim gövdesi FCM "notification" alanıyla geldiyse sistem gösterir.
        if (message.notification != null) return
        // Sunucunun `one_goster` ile işaretlediği bildirimi çekirdek `OnePush.handle` içinde çizdi. İşaretsiz data
        // mesajı burada çizilir; SDK başlatılmamışsa işaretli olan da burada çizilir (bildirim kaybolmasın).
        if (!payload.display || !handled) OnePushFirebase.showNotification(applicationContext, payload, smallIcon)
    }
}
