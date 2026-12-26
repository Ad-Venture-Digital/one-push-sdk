package com.adventure.onepush

import org.json.JSONArray
import org.json.JSONObject

/** Cihaz ve uygulama bilgisi; Android tarafı `DeviceInfo.fromContext`, testte elle. */
data class DeviceInfo(
    val appVersion: String,
    val osVersion: String,
    val deviceModel: String,
    val locale: String,
    val timeZone: String,
)

/** Kayıt gövdesi (`POST /push/v1/register`). */
data class RegistrationPayload(
    val token: String,
    val appInstanceId: String?,
    val userId: String?,
    val attributes: Map<String, String>,
    val tags: List<String>,
    val device: DeviceInfo,
    val environment: OnePushEnvironment,
    val consent: Boolean,
    val permission: String,
    /** Sunucunun bildiği önceki token (token değiştiyse). */
    val previousToken: String? = null,
    /** Uygulamanın bildirdiği ekranlar. Boşsa alan gövdeye HİÇ yazılmaz: sunucu "ekran bildirmedi" ile
     *  "ekranı yok" halini ayırır ve bildirmeyen sürümün kaydı paneldeki listeyi değiştirmez. */
    val screens: List<OnePushScreen> = emptyList(),
    /** Cihazın beyan ettiği yetenekler (`buttons`: yalnız veriyle gelen bildirimi SDK çizer). Boşsa alan yazılmaz. */
    val capabilities: List<String> = emptyList(),
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("token", token); put("platform", "android")
        previousToken?.let { put("previous_token", it) }
        appInstanceId?.let { put("app_instance_id", it) }
        userId?.let { put("user_id", it) }
        put("attributes", JSONObject(attributes))
        put("tags", JSONArray(tags.sorted()))
        put("locale", device.locale); put("tz", device.timeZone)
        put("app_version", device.appVersion); put("os_version", device.osVersion)
        put("device_model", device.deviceModel)
        put("environment", environment.wire); put("consent", consent)
        put("permission", permission); put("sdk_version", ONE_PUSH_SDK_VERSION)
        if (screens.isNotEmpty()) put("screens", JSONArray().apply { screens.forEach { put(it.toJson()) } })
        if (capabilities.isNotEmpty()) put("capabilities", JSONArray(capabilities.sorted()))
    }

    /** Gövdenin kararlı özeti (anahtarlar sıralı). `previous_token` özete GİRMEZ: o alan değişim onaylanınca
     *  kendiliğinden düşer; özete girseydi her token değişimi ikinci bir kayıt üretirdi. */
    fun digest(): String {
        val j = toJson().apply { remove("previous_token") }
        val duz = j.keys().asSequence().sorted().joinToString(";") { k -> k + "=" + j.get(k).toString() }
        var h = -0x340d631b7bdddcdbL                            // FNV-1a 64: değişim tespiti için, kriptografik değil
        for (b in duz.toByteArray(Charsets.UTF_8)) { h = h xor (b.toLong() and 0xff); h *= 0x100000001b3L }
        return java.lang.Long.toHexString(h)
    }
}
