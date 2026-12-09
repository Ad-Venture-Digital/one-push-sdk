package com.adventure.onepush

const val ONE_PUSH_SDK_VERSION = "0.4.0"

/** SDK'nın kendiliğinden gönderdiği "uygulama açıldı" olayının adı. Panelde hareketsizlik tetiği
 *  ("N gündür açmayan kullanıcı") bu olayı izler; adı sunucudaki önerilen adla aynıdır. */
const val ONE_PUSH_APP_OPEN_EVENT = "one_app_open"

/** Gönderimde seçilebilen hedef ortam; SDK ortamı KENDİSİ bildirir (K16/K26). */
enum class OnePushEnvironment(val wire: String) {
    AUTO("auto"), DEBUG("debug"), TEST("test"), PRODUCTION("production");
}

/**
 * Başlatma ayarları. appKey gizli değildir (APK'dan okunur); güvenlik sunucudaki
 * paket adı eşlemesi ve hız sınırındadır (K15).
 */
data class OnePushConfig(
    val appKey: String,
    val endpoint: String = "https://one.adventuredigital.com/push/v1",
    val environment: OnePushEnvironment = OnePushEnvironment.AUTO,
    /** Misafir modu (K12): kendi FirebaseMessagingService'imizi bildirmeyiz. */
    val guestMode: Boolean = true,
    /** track() hangi push'a bağlanır: son açılıştan bu yana geçen süre. */
    val attributionWindowMs: Long = 72L * 3600 * 1000,
    val batchSize: Int = 50,
    val logger: ((String) -> Unit)? = null,
    /** Uygulamanın bildirimle açılabilen ekranları. Kayıtla birlikte panele gider; panelde onaylanan ekran
     *  kampanyalarda bağlantı hedefi olur. Boşsa hiçbir şey bildirilmez (paneldeki liste değişmez). */
    val screens: List<OnePushScreen> = emptyList(),
    /** Uygulama öne geldiğinde `one_app_open` olayı kendiliğinden gönderilir (alan taşımaz, bir bildirime bağlanmaz).
     *  Panel "N gündür açmayan kullanıcı" kuralını bununla ölçer. Kapatılırsa o kural bu uygulamada kimseyi hedeflemez. */
    val autoAppOpen: Boolean = true,
    /** Açılış olayı en çok bu aralıkta bir gönderilir (uygulama gün içinde defalarca öne gelir). */
    val appOpenIntervalMs: Long = 6L * 3600 * 1000,
)
