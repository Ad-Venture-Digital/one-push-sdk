package com.adventure.onepush

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * Çekirdek durum makinesi; Android'den bağımsız (JVM'de test edilir). `OnePush`
 * nesnesi bunun üstündeki ince kabuktur. Ağ işleri `executor`da koşar
 * (Android ana iş parçacığında ağ yasak); testler doğrudan çalıştıran executor verir.
 */
class OnePushClient(
    val config: OnePushConfig,
    private val transport: OnePushTransport,
    storageDir: File,
    private val device: DeviceInfo,
    val environment: OnePushEnvironment,
    private val bundleId: String,
    private val now: () -> Long = { System.currentTimeMillis() },
    private val executor: Executor = Executors.newSingleThreadExecutor { r -> Thread(r, "onepush").apply { isDaemon = true } },
) {
    data class State(
        var token: String? = null,
        /** Sunucunun bildiği SON token; token değişince dolar, değişim onaylanınca boşalır (sunucu eski kaydı yenisine çevirir). */
        var previousToken: String? = null,
        var appInstanceId: String? = null,
        var userId: String? = null,
        var attributes: MutableMap<String, String> = LinkedHashMap(),
        var tags: MutableList<String> = ArrayList(),
        var consent: Boolean = true,
        var permission: String = "unknown",
        var lastOpenedPushId: String? = null,
        var lastOpenedAtMs: Long? = null,
        /** Açılışı işlenmiş son bildirimlerin kimlikleri (en çok `HANDLED_OPENS_MAX`). Android aynı açılış niyetini yeniden
         *  verebilir (ekran döndü, uygulama Son kullanılanlar'dan yeniden açıldı); listedeki bildirimin açılışı ikinci kez
         *  işlenmez. Yalnız cihazda durur, sunucuya gitmez; onay kapalıyken de yazılır (yönlendirme de tekrarlanmasın). */
        var handledOpens: MutableList<String> = ArrayList(),
        var registrationPending: Boolean = false,
        /** Sunucuya en son BAŞARIYLA giden kayıt gövdesinin özeti: token aynıyken sürüm, işletim sistemi, dil ya da
         *  saat dilimi değişirse özet tutmaz ve kayıt yeniden gider (eskiden sunucu eski sürümü göstermeye devam ediyordu). */
        var lastSentDigest: String? = null,
        /** Son gönderilen (kuyruğa giren) `one_app_open` olayının anı; aralık dolmadan yenisi gönderilmez. */
        var lastAppOpenAtMs: Long? = null,
        /** Uygulama açıldı ama token henüz yoktu: olay token gelince gönderilir (tokensiz olay sunucuda hiçbir cihaza
         *  bağlanamaz). Diskte tutulur: token o oturumda gelmeden uygulama kapanırsa açılış kaybolmaz, token sonraki
         *  bir oturumda (arka planda da olsa) gelince gider. */
        var appOpenPending: Boolean = false,
    )

    companion object {
        /** Kayıtta beyan edilen yetenek: yalnız veriyle gelen bildirimi (düğmeli bildirim) SDK çizer. */
        const val CAPABILITY_BUTTONS = "buttons"
        /** Açılışı işlenmiş kaç bildirim hatırlanır. Tek kimlik yetmez: uygulama yeni niyeti `setIntent` ile saklamıyorsa
         *  ekran döndüğünde ESKİ bildirimin niyeti geri gelir. */
        const val HANDLED_OPENS_MAX = 20
    }

    private val stateFile = File(storageDir.apply { mkdirs() }, "state.json")
    internal val queue = EventQueue(storageDir)
    internal val inbox = InboxStore(storageDir)
    private val lock = Any()
    private var state: State = loadState()
    /** Durum her değiştiğinde artar: kayıt cevabı geldiğinde gönderilen hâlin hâlâ güncel olup olmadığı bununla anlaşılır. */
    private var revision = 0
    /** GA4 köprüsü: açılışta one_push_open{push_id, push_turu, kampanya_id}. Firebase adaptörü bağlar. */
    var analyticsLogger: ((String, Map<String, String>) -> Unit)? = null

    /** Bağlantı kancası: kullanıcı bağlantısı olan bir bildirime dokununca çağrılır. SDK bağlantıyı AÇMAZ;
     *  uygulama burada kendi ekranına gider ve bağlantıyı atıf SDK'sına verir. Onay kapalıyken de çağrılır:
     *  yönlendirme bir ölçüm değildir. */
    @Volatile var onLink: ((OnePushLink) -> Unit)? = null

    /** Sunucunun yalnız veriyle gönderdiği bildirimi çizen kanca (`OnePush.start` kurar). Çekirdek Android'in
     *  bildirim arayüzünü bilmez; kanca yoksa bildirim çizilmez. */
    @Volatile var displayer: ((OnePushPayload) -> Unit)? = null

    // ---- kimlik ve özellikler
    fun setPushToken(token: String) {
        mutate {
            if (it.token != null && it.previousToken == null) it.previousToken = it.token
            it.token = token
            if (it.previousToken == token) it.previousToken = null
        }
        if (synchronized(lock) { state.appOpenPending }) appOpened()
    }
    fun setAppInstanceId(id: String) = mutate { it.appInstanceId = id }
    fun setUserId(id: String?) = mutate { it.userId = id }
    fun setUserAttribute(key: String, value: String?) = mutate { if (value == null) it.attributes.remove(key) else it.attributes[key] = value }
    fun addTag(tag: String) = mutate { if (!it.tags.contains(tag)) it.tags.add(tag) }
    fun removeTag(tag: String) = mutate { it.tags.remove(tag) }
    fun setPermission(status: String) = mutate { it.permission = status }

    /** KVKK onayı. Kapatılınca kayıt sunucudan SİLİNİR, olay gönderilmez (K7). */
    fun setConsent(granted: Boolean) {
        val token = synchronized(lock) { state.token }
        if (!granted && token != null) {
            synchronized(lock) { state.consent = false; state.registrationPending = false; persistLocked() }
            queue.removeAll()
            executor.execute { transport.send("register", "DELETE", JSONObject().put("token", token), headers()) }
            return
        }
        // Onay kapanınca bekleyen açılış da düşer: onay geri gelince eski açılış bildirilmez. (Bekleyen açılış
        // yalnız token yokken olur; token varken yukarıdaki dal çalışır ve orada bekleyen bir şey bulunmaz.)
        mutate { it.consent = granted; if (!granted) it.appOpenPending = false }
    }

    private fun mutate(change: (State) -> Unit) {
        val changed = synchronized(lock) {
            val before = snapshotJson()
            change(state)
            val after = snapshotJson()
            if (before != after) { revision++; state.registrationPending = true; persistLocked(); true } else false
        }
        if (changed) flush()
    }

    // ---- push olayları
    /** Bizimse işler ve true döner; değilse DOKUNMAZ ve false döner (misafir modu). */
    fun handle(data: Map<String, String?>?, opened: Boolean, action: String? = null): Boolean {
        val p = OnePushPayload.from(data) ?: return false
        // Yalnız bildirimin kendi düğmelerinden biri kabul edilir: tanınmayan kimlik gövdeye dokunuş sayılır.
        val button = p.buttons.firstOrNull { it.id == action }?.id
        // Aynı bildirimin açılışı bir kez işlenir: tekrar gelen niyet yeniden yönlendirmez, açılışı ve dönüşüm penceresini yenilemez.
        if (opened && !firstOpen(p.pushId)) return true
        if (opened) openedLink(p, button)?.let { onLink?.invoke(it) }
        // Çizim bir ölçüm değildir: onay kapalıyken de yapılır (bildirim cihaza ulaştıysa kullanıcı onu görmeli).
        else if (p.display) displayer?.invoke(p)
        if (!synchronized(lock) { state.consent }) return true
        val t = now()
        if (opened) {
            synchronized(lock) { state.lastOpenedPushId = p.pushId; state.lastOpenedAtMs = t; persistLocked() }
            inbox.upsert(p, t, read = true)
            queue.append(PushEvent(EventKind.OPENED, p.pushId, null, null, t, environment, action = button))
            val params = LinkedHashMap<String, String>()
            params["push_id"] = p.pushId
            p.pushType?.let { params["push_turu"] = it }
            p.campaignId?.let { params["kampanya_id"] = it }
            analyticsLogger?.invoke("one_push_open", params)
        } else {
            inbox.upsert(p, t, read = false)
            queue.append(PushEvent(EventKind.DELIVERED, p.pushId, null, null, t, environment))
        }
        flush()
        return true
    }

    /** Bu bildirimin açılışı ilk kez mi işleniyor; ilkse kimliği hatırlar. */
    private fun firstOpen(pushId: String): Boolean = synchronized(lock) {
        if (pushId in state.handledOpens) return@synchronized false
        state.handledOpens.add(pushId)
        while (state.handledOpens.size > HANDLED_OPENS_MAX) state.handledOpens.removeAt(0)
        persistLocked()
        true
    }

    private fun openedLink(p: OnePushPayload, button: String? = null): OnePushLink? =
        p.linkFor(button)?.let { OnePushLinks.resolve(it, config.screens).copy(buttonId = button) }

    /** Bildirimin (ya da `action` kimlikli düğmesinin) bağlantısı ve eşleştiği ekran; bizim bildirimimiz değilse
     *  ya da bağlantı yoksa null. */
    fun linkFor(data: Map<String, String?>?, action: String? = null): OnePushLink? =
        OnePushPayload.from(data)?.let { p -> openedLink(p, p.buttons.firstOrNull { it.id == action }?.id) }

    /** Dönüşüm kancası: son açılıştan attributionWindow içindeyse o push'a bağlanır. */
    fun track(event: String, params: Map<String, String> = emptyMap()) {
        if (!synchronized(lock) { state.consent }) return
        val t = now()
        val pid = synchronized(lock) {
            val at = state.lastOpenedAtMs
            if (at != null && t - at <= config.attributionWindowMs) state.lastOpenedPushId else null
        }
        queue.append(PushEvent(EventKind.TRACK, pid, event, params.ifEmpty { null }, t, environment))
        flush()
    }

    /**
     * Uygulama öne geldi: `one_app_open` olayı gönderilir. En çok `appOpenIntervalMs`de bir; onay kapalıyken ya da
     * `autoAppOpen` kapalıyken gönderilmez. Olay alan taşımaz ve bir bildirime BAĞLANMAZ (bir dönüşüm değildir;
     * bağlansaydı her açılış son bildirimin dönüşümü sayılırdı). `OnePush` bunu kendisi çağırır.
     */
    fun appOpened() {
        if (!config.autoAppOpen) return
        val t = now()
        val due = synchronized(lock) {
            if (!state.consent) return@synchronized false
            if (state.token == null) {
                if (!state.appOpenPending) { state.appOpenPending = true; persistLocked() }
                return@synchronized false
            }
            // Saat geri alındıysa (son > şimdi) aralık ölçülemez: olay gönderilir.
            val last = state.lastAppOpenAtMs
            if (last != null && t >= last && t - last < config.appOpenIntervalMs) return@synchronized false
            // Bekleyen açılış yalnız hiç gönderim yapılmamışken olur (token bir kez gelince geri gitmez),
            // yani buraya ulaşır ve aşağıdaki yazımla birlikte diskten de düşer.
            state.appOpenPending = false
            state.lastAppOpenAtMs = t
            persistLocked()
            true
        }
        if (!due) return
        queue.append(PushEvent(EventKind.TRACK, null, ONE_PUSH_APP_OPEN_EVENT, null, t, environment))
        flush()
    }

    fun inboxItems(limit: Int = 50): List<InboxItem> = inbox.list(limit)
    fun markInboxRead(pushId: String) = inbox.markRead(pushId)

    // ---- gönderim
    /** Kayıt dışındaki her çağrıda cihaz token'ı başlıkta: sunucu olayı aboneliğe böyle bağlar. */
    internal fun headers(): Map<String, String> {
        val h = linkedMapOf("X-One-App-Key" to config.appKey, "X-One-Bundle-Id" to bundleId,
            "X-One-SDK" to "android/$ONE_PUSH_SDK_VERSION")
        synchronized(lock) { state.token }?.let { h["X-One-Device-Token"] = it }
        return h
    }

    internal fun registrationPayload(): RegistrationPayload? = synchronized(lock) {
        val t = state.token ?: return null
        RegistrationPayload(t, state.appInstanceId, state.userId, LinkedHashMap(state.attributes), ArrayList(state.tags),
            device, environment, state.consent, state.permission, previousToken = state.previousToken,
            screens = config.screens, capabilities = if (config.drawNotifications) listOf(CAPABILITY_BUTTONS) else emptyList())
    }

    /** Önce bekleyen kayıt, sonra olay partileri; başarısız parti kuyrukta kalır. */
    fun flush() = executor.execute { flushNow() }

    internal fun flushNow() {
        // Kayıt uçuştayken gelen değişiklik eskiden KAYBOLUYORDU (27 Kas 2026, testle ölçüldü): cevap gelince
        // "bekleyen kayıt yok" yazılıyor, sırada bekleyen flush hiçbir şey göndermiyordu. Artık yalnız
        // gönderilen hâl hâlâ güncelse temizlenir.
        val payload = registrationPayload()
        val digest = payload?.digest()
        // Onay kapalıyken kayıt sunucudan silinmiştir (K7): cihaz bilgisi değişti diye geri doğmaz.
        val sentRevision = synchronized(lock) {
            if (state.registrationPending || (state.consent && payload != null && state.lastSentDigest != digest)) revision else null
        }
        if (sentRevision != null) {
            if (payload != null) {
                when (transport.send("register", "POST", payload.toJson(), headers())) {
                    is TransportResult.Success -> synchronized(lock) {
                        if (revision == sentRevision) state.registrationPending = false
                        if (state.previousToken == payload.previousToken) state.previousToken = null
                        state.lastSentDigest = digest
                        persistLocked()
                    }
                    is TransportResult.Failure -> config.logger?.invoke("One Push: kayıt gönderilemedi, yeniden denenecek")
                }
            }
        }
        while (true) {
            val batch = queue.peek(config.batchSize)
            if (batch.isEmpty()) return
            val body = JSONObject().put("events", JSONArray().apply { batch.forEach { put(it.toJson()) } })
            when (transport.send("event", "POST", body, headers())) {
                is TransportResult.Success -> queue.commit(batch.size)
                is TransportResult.Failure -> { config.logger?.invoke("One Push: ${batch.size} olay gönderilemedi, kuyrukta"); return }
            }
        }
    }

    // ---- durum
    internal val snapshot: State get() = synchronized(lock) { state.copy(attributes = LinkedHashMap(state.attributes), tags = ArrayList(state.tags), handledOpens = ArrayList(state.handledOpens)) }

    private fun snapshotJson(): String = JSONObject().apply {
        put("token", state.token); put("previous_token", state.previousToken)
        put("app_instance_id", state.appInstanceId); put("user_id", state.userId)
        put("attributes", JSONObject(state.attributes as Map<*, *>)); put("tags", JSONArray(state.tags))
        put("consent", state.consent); put("permission", state.permission)
        put("last_opened_push_id", state.lastOpenedPushId); put("last_opened_at", state.lastOpenedAtMs)
        put("handled_opens", JSONArray(state.handledOpens))
        put("registration_pending", state.registrationPending); put("last_sent_digest", state.lastSentDigest)
        put("last_app_open_at", state.lastAppOpenAtMs); put("app_open_pending", state.appOpenPending)
    }.toString()

    private fun persistLocked() {
        val tmp = File(stateFile.parentFile, stateFile.name + ".tmp")
        tmp.writeText(snapshotJson()); tmp.renameTo(stateFile)
    }

    private fun loadState(): State = runCatching {
        if (!stateFile.exists()) return State()
        val o = JSONObject(stateFile.readText())
        State(
            token = o.nullStr("token"),
            previousToken = o.nullStr("previous_token"),
            appInstanceId = o.nullStr("app_instance_id"),
            userId = o.nullStr("user_id"),
            attributes = o.optJSONObject("attributes")?.let { a -> a.keys().asSequence().associateWithTo(LinkedHashMap()) { a.getString(it) } } ?: LinkedHashMap(),
            tags = o.optJSONArray("tags")?.let { a -> MutableList(a.length()) { a.getString(it) } } ?: ArrayList(),
            consent = o.optBoolean("consent", true),
            permission = o.optString("permission", "unknown"),
            lastOpenedPushId = o.nullStr("last_opened_push_id"),
            lastOpenedAtMs = if (o.isNull("last_opened_at")) null else o.getLong("last_opened_at"),
            handledOpens = o.optJSONArray("handled_opens")?.let { a -> MutableList(a.length()) { a.getString(it) } } ?: ArrayList(),
            registrationPending = o.optBoolean("registration_pending", false),
            lastSentDigest = o.nullStr("last_sent_digest"),
            lastAppOpenAtMs = if (o.isNull("last_app_open_at")) null else o.getLong("last_app_open_at"),
            appOpenPending = o.optBoolean("app_open_pending", false),
        )
    }.getOrElse { State() }
}
