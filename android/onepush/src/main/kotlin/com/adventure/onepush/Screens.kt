package com.adventure.onepush

import org.json.JSONObject

/**
 * Uygulamanın bir ekranı: bir bildirimin götürebileceği yer.
 *
 * Uygulama ekranlarını `OnePushConfig.screens` ile bildirir. Liste kayıtla birlikte panele gider;
 * panelde ONAYLANAN ekran kampanyalarda bağlantı hedefi olarak seçilir. `link` ekranın adresidir
 * (uygulamanın şeması ya da kendi App Link'i) ve bir tane `{deger}` yer tutucusu taşıyabilir:
 * `shop://urun/{deger}` gibi bir ekran, kampanyada verilen ürün kimliğiyle açılır.
 *
 * @param key uygulama içindeki kalıcı ad (ör. `product`); ekranın adı ve adresi değişse de aynı kalır
 * @param title panelde görünen ad (ör. "Ürün sayfası"); ekip panelde değiştirebilir
 */
data class OnePushScreen(val key: String, val title: String, val link: String) {
    internal fun toJson(): JSONObject = JSONObject().put("key", key).put("title", title).put("link", link)

    /**
     * Adres bu ekrana mı gidiyor? Giderse yer tutucunun değeri (yer tutucusuz ekranda ""), gitmezse null.
     * Kural sunucudakiyle aynıdır: değer yalnız harf, rakam ve `. _ ~ -` karakterlerinden oluşur.
     */
    fun valueFor(address: String): String? {
        val at = link.indexOf(PLACEHOLDER)
        if (at < 0) return if (address == link) "" else null
        val prefix = link.substring(0, at)
        val suffix = link.substring(at + PLACEHOLDER.length)
        if (!address.startsWith(prefix) || !address.endsWith(suffix) || address.length <= prefix.length + suffix.length) return null
        val value = address.substring(prefix.length, address.length - suffix.length)
        return if (value.length <= MAX_VALUE_LENGTH && VALUE.matches(value)) value else null
    }

    companion object {
        const val PLACEHOLDER = "{deger}"
        /** Değer en çok bu kadar karakterdir (sunucudaki sınırla aynı). */
        const val MAX_VALUE_LENGTH = 120
        private val VALUE = Regex("^[A-Za-z0-9._~-]+$")
    }
}

/**
 * Dokunulan bildirimin bağlantısı ve karşılık geldiği ekran.
 *
 * @param url bağlantının tamamı, panelin eklediği izleme alanlarıyla (`adjust_…`); atıf SDK'sına bunu verin
 * @param screen bağlantının eşleştiği bildirilmiş ekran; hiçbiriyle eşleşmiyorsa null
 * @param value yer tutuculu ekranda değer (ör. ürün kimliği); ekran değer almıyorsa null
 */
data class OnePushLink(val url: String, val screen: OnePushScreen?, val value: String?, val buttonId: String? = null)

internal object OnePushLinks {
    /** Panel, uygulamanın Adjust bağlantı kodu tanımlıysa bağlantıya bu önekle alan ekler. */
    const val TRACKING_PREFIX = "adjust_"

    /** İzleme alanları ayıklanmış adres: ekran eşleşmesi bununla yapılır. Öteki sorgu alanları ve `#` parçası korunur. */
    fun stripTracking(address: String): String {
        val hash = address.indexOf('#')
        val base = if (hash < 0) address else address.substring(0, hash)
        val q = base.indexOf('?')
        if (q < 0) return address
        val kept = base.substring(q + 1).split("&").filter { it.isNotEmpty() && !it.startsWith(TRACKING_PREFIX) }
        return base.substring(0, q) + (if (kept.isEmpty()) "" else "?" + kept.joinToString("&")) +
            (if (hash < 0) "" else address.substring(hash))
    }

    fun resolve(url: String, screens: List<OnePushScreen>): OnePushLink {
        val address = stripTracking(url)
        for (s in screens) {
            val v = s.valueFor(address) ?: continue
            return OnePushLink(url, s, v.ifEmpty { null })
        }
        return OnePushLink(url, null, null)
    }
}
