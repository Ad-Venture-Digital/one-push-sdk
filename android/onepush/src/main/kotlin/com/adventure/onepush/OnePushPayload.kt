package com.adventure.onepush

import org.json.JSONArray

/**
 * Bildirimdeki aksiyon düğmesi. Sunucu `data.one_dugmeler` alanında tek satır JSON gönderir:
 * `[{"id":"d1","baslik":"Dinle","hedef":"app://cal"},{"id":"d2","baslik":"Sonra"}]`.
 * Kimlik sıradır (`d1`, `d2`, `d3`) ve her dilde aynı düğmeyi gösterir; `hedef` yoksa düğme
 * uygulamayı açar ve bildirimin kendi bağlantısı geçerlidir.
 */
data class OnePushButton(val id: String, val title: String, val link: String?) {
    companion object {
        /** Sistem bir bildirimde en çok üç düğme gösterir; fazlası çizilmez. */
        const val MAX = 3

        /** Bozuk ya da boş alan düğmesiz bildirim demektir (liste boş döner); yarım satır atlanır. */
        fun parse(raw: String?): List<OnePushButton> {
            if (raw == null) return emptyList()
            val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()   // boş ya da bozuk metin de buraya düşer
            val out = ArrayList<OnePushButton>()
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val id = o.optString("id"); val title = o.optString("baslik")
                if (id.isEmpty() || title.isEmpty()) continue
                out.add(OnePushButton(id, title, o.optString("hedef").takeIf { it.isNotBlank() }))
            }
            return out
        }
    }
}

/**
 * Bildirim sesi (0.6.0). Android'de ses bildirime değil KANALA bağlıdır; bu yüzden her seçim kendi kanalında
 * gösterilir. Kanal bir kez oluşunca sesi değişmez (kullanıcı ayarlardan değiştirebilir).
 */
object OnePushSound {
    const val SILENT = "sessiz"
    const val DEFAULT_CHANNEL = "one_push"
    const val SILENT_CHANNEL = "one_push_sessiz"
    const val SOUND_CHANNEL_PREFIX = "one_push_ses_"
    private val NAME = Regex("^[a-z][a-z0-9_]{0,59}$")

    /** Sunucudan gelen değer: `sessiz`, geçerli bir kaynak adı ya da null (boş ve biçime uymayan değer varsayılan sestir). */
    fun normalize(raw: String?): String? = raw?.trim()?.takeIf { it == SILENT || NAME.matches(it) }

    /**
     * Bildirimin gösterileceği kanal. Özel ses ancak kaynak uygulamada BULUNDUYSA kendi kanalını alır;
     * bulunamadıysa varsayılan kanal kullanılır (bildirim sessiz kalmaz).
     */
    fun channelId(sound: String?, resourceFound: Boolean): String = when {
        sound == null -> DEFAULT_CHANNEL
        sound == SILENT -> SILENT_CHANNEL
        resourceFound -> SOUND_CHANNEL_PREFIX + sound
        else -> DEFAULT_CHANNEL
    }
}

/**
 * Bizim push'umuzun data alanları. Yönlendirme işareti `one_push_id`: taşıyorsa
 * One'ındır, taşımıyorsa öteki sağlayıcınındır (K12). FCM `RemoteMessage.data`
 * ya da açılış Intent'inin extras'ından Map<String, String> olarak gelir.
 */
data class OnePushPayload(
    val pushId: String,
    val pushType: String?,
    val campaignId: String?,
    val deepLink: String?,
    val imageUrl: String?,
    val title: String?,
    val body: String?,
    /** Aksiyon düğmeleri (0.5.0). Sistem `notification` yüküyle gelen bildirimi düğmesiz gösterir; düğme
     *  ancak bildirimi SDK çizdiğinde (`display`) görünür. */
    val buttons: List<OnePushButton> = emptyList(),
    /** Düğmelerin sunucudan geldiği ham hali: bildirime dokunulunca açılış Intent'ine AYNEN konur. */
    val buttonsRaw: String? = null,
    /** Sunucu bu bildirimi yalnız veriyle gönderdi ve SDK'nın çizmesini istiyor (`one_goster`). */
    val display: Boolean = false,
    /** Ses seçimi (0.6.0, `one_ses`): null = varsayılan ses, `sessiz`, ya da uygulamanın `res/raw` kaynağının adı.
     *  Yalnız SDK'nın çizdiği bildirimde uygulanır; sistemin çizdiği bildirim kanalının sesiyle çalar. */
    val sound: String? = null,
) {
    /** Dokunulan yerin bağlantısı: düğmenin kendi bağlantısı varsa o, yoksa (ya da bildirimin gövdesine
     *  dokunulduysa) bildirimin bağlantısı. */
    fun linkFor(buttonId: String?): String? =
        buttons.firstOrNull { it.id == buttonId }?.link ?: deepLink?.takeIf { it.isNotBlank() }

    /** Bildirimin sistemdeki kimliği: aynı bildirim ikinci kez çizilirse üstüne yazılır, dokunulunca bununla kapatılır. */
    val notificationId: Int get() = pushId.hashCode()

    /**
     * Dokunuş niyetinin istek kodu. Android iki niyeti yalnız EK ALANLARI farklıysa AYNI sayar; gövde ve her
     * düğme ayrı kod almazsa hepsi son yazılan düğmenin kimliğini taşır ve her dokunuş o düğme sayılır.
     */
    fun requestCode(buttonId: String?): Int = (pushId + "\u001F" + (buttonId ?: "")).hashCode()

    companion object {
        const val ID = "one_push_id"
        const val TYPE = "one_push_turu"
        /** Sunucu `one_kampanya` gönderir; `one_kampanya_id` eski addır ve yedek olarak okunur
         *  (0.1.x yalnız eski adı okuyordu, kampanya kimliği GA4 köprüsüne hiç ulaşmıyordu). */
        const val CAMPAIGN = "one_kampanya"
        const val LEGACY_CAMPAIGN = "one_kampanya_id"
        const val DEEP_LINK = "one_deeplink"
        const val IMAGE = "one_image"
        const val TITLE = "one_baslik"
        const val BODY = "one_metin"
        const val BUTTONS = "one_dugmeler"
        /** Sunucu yalnız veriyle gönderdiğinde yazar: bildirimi sistem değil SDK gösterir. */
        const val DISPLAY = "one_goster"
        /** SDK'nın çizdiği bildirimde ses seçimi: `sessiz` ya da `res/raw` kaynağının adı. */
        const val SOUND = "one_ses"
        /** Açılış Intent'inde dokunulan düğmenin kimliği (gövdeye dokunulduysa yoktur). Sunucudan GELMEZ. */
        const val ACTION = "one_dugme"

        fun from(data: Map<String, String?>?): OnePushPayload? {
            val id = data?.get(ID)?.takeIf { it.isNotBlank() } ?: return null
            return OnePushPayload(
                pushId = id, pushType = data[TYPE], campaignId = data[CAMPAIGN] ?: data[LEGACY_CAMPAIGN],
                deepLink = data[DEEP_LINK], imageUrl = data[IMAGE],
                title = data[TITLE], body = data[BODY],
                buttons = OnePushButton.parse(data[BUTTONS]), buttonsRaw = data[BUTTONS]?.takeIf { it.isNotBlank() },
                display = data[DISPLAY] == "1",
                sound = OnePushSound.normalize(data[SOUND]),
            )
        }

        fun isOnePush(data: Map<String, String?>?): Boolean = from(data) != null
    }
}
