package com.adventure.onepush

import android.Manifest
import android.app.Activity
import android.app.Application
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import java.io.File
import java.util.Locale
import java.util.TimeZone

/**
 * Ad Venture One Push — uygulamanın gördüğü yüzey (docs/ONE_PUSH_PLANI.md bölüm 4).
 * `start` öncesi çağrılar sessizce yok sayılır; bir pazarlama SDK'sı uygulamayı çökertmez.
 *
 * Misafir modu (varsayılan): kendi FirebaseMessagingService'imiz YOK. Uygulamanın
 * mevcut servisi iki satır ekler:
 *
 *     override fun onNewToken(token: String) { OnePush.setPushToken(token); /* öteki sağlayıcı */ }
 *     override fun onMessageReceived(m: RemoteMessage) {
 *         if (OnePush.handle(m.data)) return          // bizimse: alındı kaydı + kutu; bildirimi uygulama gösterir
 *         /* öteki sağlayıcıya devret */
 *     }
 *
 * Açılış: bildirime dokunulunca açılan Activity `onCreate`/`onNewIntent` içinde
 * `OnePush.handleIntent(intent)` çağırır (FCM, data alanlarını Intent extras'a koyar).
 */
object OnePush {
    @Volatile private var shared: OnePushClient? = null
    val client: OnePushClient? get() = shared
    @Volatile private var appContext: Context? = null
    private var lifecycleRegistered = false
    private var startedActivities = 0

    fun start(context: Context, config: OnePushConfig): OnePushClient {
        val app = context.applicationContext
        val env = if (config.environment == OnePushEnvironment.AUTO) detectEnvironment(app) else config.environment
        val c = OnePushClient(
            config = config, transport = HttpTransport(config.endpoint),
            storageDir = File(app.filesDir, "onepush"), device = deviceInfo(app),
            environment = env, bundleId = app.packageName,
        )
        shared = c
        appContext = app
        // Sunucunun yalnız veriyle gönderdiği bildirimi (düğmeli bildirim) SDK çizer; uygulamanın mevcut
        // `OnePush.handle(m.data)` çağrısı yeter, ek kod gerekmez.
        c.displayer = { p -> runCatching { OnePushNotifications.show(app, p, OnePushNotifications.smallIcon(app, config.smallIcon)) } }
        c.setPermission(permissionStatus(app))
        c.flush()
        observeForeground(app)
        // `start` bir ekran zaten açıkken çağrıldıysa (Flutter / React Native: başlatma arayüzden sonra gelir)
        // "ekran başladı" bildirimi çoktan geçmiştir; bu açılış sayılmadan kalmasın. Ekran yoksa (bildirimle
        // uyanan arka plan süreci) açılış SAYILMAZ: bildirim almak uygulamayı açmak değildir.
        if (context is Activity) c.appOpened()
        return c
    }

    /**
     * Uygulama öne geldiğinde açılış olayı yazılır. Yalnız ekran yaşam döngüsü DİNLENİR (ilk ekran başladığında);
     * hiçbir şey ele geçirilmez (misafir modu, K12). Süreç önceliğine bakılmaz: bildirim alan arka plan süreci de
     * bir an "ön planda" görünür ve sessiz kullanıcıyı etkin gösterirdi.
     */
    private fun observeForeground(app: Context) {
        val application = app as? Application ?: return
        synchronized(this) { if (lifecycleRegistered) return; lifecycleRegistered = true }
        application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                val first = synchronized(this@OnePush) { startedActivities++ == 0 }
                if (first) shared?.appOpened()
            }
            override fun onActivityStopped(activity: Activity) {
                synchronized(this@OnePush) { if (startedActivities > 0) startedActivities-- }
            }
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }

    /** Testler ve adaptörler için: hazır istemciyi paylaşılan yap. */
    fun use(client: OnePushClient) { shared = client }

    fun setPushToken(token: String) { shared?.setPushToken(token) }
    fun setAppInstanceId(id: String) { shared?.setAppInstanceId(id) }
    fun setUserId(id: String) { shared?.setUserId(id) }
    fun clearUserId() { shared?.setUserId(null) }
    fun setUserAttribute(key: String, value: String?) { shared?.setUserAttribute(key, value) }
    fun addTag(tag: String) { shared?.addTag(tag) }
    fun removeTag(tag: String) { shared?.removeTag(tag) }
    fun setConsent(granted: Boolean) { shared?.setConsent(granted) }
    fun track(event: String, params: Map<String, String> = emptyMap()) { shared?.track(event, params) }
    fun flush() { shared?.flush() }
    /** Açılış olayını elle bildirir. SDK bunu ilk ekran başlayınca kendisi yapar; `start`ı ekran açıldıktan sonra
     *  uygulama bağlamıyla çağıran adaptörler içindir. Aralık kuralı burada da geçerlidir. */
    fun appOpened() { shared?.appOpened() }

    /** Payload bizim mi? Misafir modunda uygulamanın yönlendirme kararı. */
    fun isOnePushMessage(data: Map<String, String?>?): Boolean = OnePushPayload.isOnePush(data)

    /** Bildirim ALINDI (RemoteMessage.data). Bizim değilse false. */
    fun handle(data: Map<String, String?>?): Boolean = shared?.handle(data, opened = false) ?: false

    /** Kullanıcı bildirime DOKUNDU. Bizim değilse false. */
    fun didOpen(data: Map<String, String?>?): Boolean = shared?.handle(data, opened = true) ?: false

    /** Kullanıcı bildirimin `action` kimlikli düğmesine dokundu (gövdeye dokunulduysa null). */
    fun didOpen(data: Map<String, String?>?, action: String?): Boolean = shared?.handle(data, opened = true, action = action) ?: false

    /**
     * Açılış Intent'i: FCM data alanları extras'tadır. SDK'nın çizdiği bildirimde dokunulan düğmenin kimliği de
     * oradadır; açılış o düğmeyle bildirilir ve bildirim kapatılır (düğmeye dokunmak onu kendiliğinden kapatmaz).
     */
    fun handleIntent(intent: Intent?): Boolean {
        val extras = intent?.extras ?: return false
        val data = HashMap<String, String?>()
        for (k in extras.keySet()) data[k] = extras.get(k)?.toString()
        val ours = didOpen(data, data[OnePushPayload.ACTION])
        if (ours) {
            val p = OnePushPayload.from(data); val ctx = appContext
            if (p != null && ctx != null) runCatching { OnePushNotifications.cancel(ctx, p) }
        }
        return ours
    }

    /**
     * Bağlantı kancası (`start` sonrası çağırın): kullanıcı bağlantısı olan bir bildirime dokununca çağrılır;
     * `didOpen` / `handleIntent` onu kendisi tetikler. `link.screen` bildirdiğiniz ekrandır, `link.value`
     * yer tutucunun değeri, `link.url` atıf SDK'sına verilecek tam bağlantıdır.
     */
    fun onLink(handler: ((OnePushLink) -> Unit)?) { shared?.onLink = handler }

    /** Bildirimin bağlantısı ve eşleştiği ekran (kanca kullanmayan uygulamalar için). */
    fun linkFor(data: Map<String, String?>?, action: String? = null): OnePushLink? = shared?.linkFor(data, action)

    val inbox: List<InboxItem> get() = shared?.inboxItems() ?: emptyList()
    fun markInboxRead(pushId: String) { shared?.markInboxRead(pushId) }

    /**
     * Android 13+ bildirim izni (POST_NOTIFICATIONS). Sonuç Activity'nin
     * onRequestPermissionsResult'ına düşer; oradan `refreshPermissionStatus` çağrılır.
     * Ön ekran (K16) uygulamanın kendi UI'sıdır: önce onu göster, "evet"te bunu çağır.
     */
    fun requestPermission(activity: Activity, requestCode: Int = 4101) {
        if (Build.VERSION.SDK_INT >= 33) {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), requestCode)
        } else {
            refreshPermissionStatus(activity)
        }
    }

    fun refreshPermissionStatus(context: Context) { shared?.setPermission(permissionStatus(context)) }

    // ---- Android okumaları
    internal fun permissionStatus(context: Context): String {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return "unknown"
        return if (nm.areNotificationsEnabled()) "granted" else "denied"
    }

    internal fun detectEnvironment(context: Context): OnePushEnvironment {
        val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        val installer = runCatching {
            if (Build.VERSION.SDK_INT >= 30) context.packageManager.getInstallSourceInfo(context.packageName).installingPackageName
            else @Suppress("DEPRECATION") context.packageManager.getInstallerPackageName(context.packageName)
        }.getOrNull()
        return EnvironmentDetector.detect(debuggable, installer)
    }

    internal fun deviceInfo(context: Context): DeviceInfo {
        val pi = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        val code = pi?.let { if (Build.VERSION.SDK_INT >= 28) it.longVersionCode else @Suppress("DEPRECATION") it.versionCode.toLong() } ?: 0L
        return DeviceInfo(
            appVersion = "${pi?.versionName ?: "0"} ($code)",
            osVersion = Build.VERSION.RELEASE ?: "0",
            deviceModel = "${Build.MANUFACTURER} ${Build.MODEL}".trim(),
            locale = Locale.getDefault().toString(),
            timeZone = TimeZone.getDefault().id,
        )
    }
}
