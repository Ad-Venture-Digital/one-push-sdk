import Foundation

/// SDK sürümü — sunucuya `sdk_version` olarak gider.
public let onePushSDKVersion = "0.4.0"

/// SDK'nın kendiliğinden gönderdiği "uygulama açıldı" olayının adı. Panelde hareketsizlik tetiği
/// ("N gündür açmayan kullanıcı") bu olayı izler; adı sunucudaki önerilen adla aynıdır.
public let onePushAppOpenEvent = "one_app_open"

/// Gönderimde seçilebilen hedef ortam (docs/ONE_PUSH_PLANI.md K16/K26).
/// SDK ortamı KENDİSİ bildirir; `auto` dışında bir değer yalnız test amaçlı ezmedir.
public enum OnePushEnvironment: String, Codable {
    case auto
    case debug
    case testFlight = "test"
    case store = "production"
}

/// Başlatma ayarları. `appKey` gizli değildir (uygulama paketinden okunabilir);
/// güvenlik sunucudaki paket adı eşlemesi ve hız sınırındadır (K15).
public struct OnePushConfig {
    public var appKey: String
    public var endpoint: URL
    public var environment: OnePushEnvironment
    /// Misafir modu (K12): SDK bildirim delegesini ve token akışını ELE GEÇİRMEZ;
    /// uygulama mevcut işleyicisinden `OnePush.setPushToken` ve `OnePush.handle` çağırır.
    public var guestMode: Bool
    /// `track()` çağrısının hangi push'a bağlanacağı: son açılıştan bu yana geçen süre.
    public var attributionWindow: TimeInterval
    /// Kuyruk boşaltma partisi.
    public var batchSize: Int
    public var logger: ((String) -> Void)?
    /// Uygulamanın bildirimle açılabilen ekranları. Kayıtla birlikte panele gider; panelde onaylanan
    /// ekran kampanyalarda bağlantı hedefi olur. Boşsa hiçbir şey bildirilmez (paneldeki liste değişmez).
    public var screens: [OnePushScreen]
    /// Uygulama öne geldiğinde `one_app_open` olayı kendiliğinden gönderilir (alan taşımaz, bir bildirime
    /// bağlanmaz). Panel "N gündür açmayan kullanıcı" kuralını bununla ölçer. Kapatılırsa o kural bu
    /// uygulamada kimseyi hedeflemez.
    public var autoAppOpen: Bool
    /// Açılış olayı en çok bu aralıkta bir gönderilir (uygulama gün içinde defalarca öne gelir).
    public var appOpenInterval: TimeInterval

    public init(appKey: String,
                endpoint: URL = URL(string: "https://one.adventuredigital.com/push/v1")!,
                environment: OnePushEnvironment = .auto,
                guestMode: Bool = true,
                attributionWindow: TimeInterval = 72 * 3600,
                batchSize: Int = 50,
                logger: ((String) -> Void)? = nil,
                screens: [OnePushScreen] = [],
                autoAppOpen: Bool = true,
                appOpenInterval: TimeInterval = 6 * 3600) {
        self.appKey = appKey
        self.endpoint = endpoint
        self.environment = environment
        self.guestMode = guestMode
        self.attributionWindow = attributionWindow
        self.batchSize = batchSize
        self.logger = logger
        self.screens = screens
        self.autoAppOpen = autoAppOpen
        self.appOpenInterval = appOpenInterval
    }
}
