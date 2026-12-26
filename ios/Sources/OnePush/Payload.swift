import Foundation

/// Bizim push'umuzun `data` alanları. Yönlendirme işareti `one_push_id`:
/// payload bunu taşıyorsa One'ındır, taşımıyorsa öteki sağlayıcınındır (K12).
public struct OnePushPayload: Equatable {
    public static let idKey = "one_push_id"
    public static let typeKey = "one_push_turu"
    /// Sunucu `one_kampanya` gönderir; `one_kampanya_id` eski addır ve yedek olarak okunur
    /// (0.1.x yalnız eski adı okuyordu, kampanya kimliği GA4 köprüsüne hiç ulaşmıyordu).
    public static let campaignKey = "one_kampanya"
    public static let legacyCampaignKey = "one_kampanya_id"
    public static let buttonsKey = "one_dugmeler"
    public static let deepLinkKey = "one_deeplink"
    public static let imageKey = "one_image"
    /// Çalınabilir ses ekinin adresi (0.6.0): bildirim uzantısı indirip bildirime ekler.
    public static let audioKey = "one_audio"
    public static let inboxTitleKey = "one_baslik"
    public static let inboxBodyKey = "one_metin"

    public let pushId: String
    public let pushType: String?
    public let campaignId: String?
    public let deepLink: URL?
    public let imageURL: URL?
    public let audioURL: URL?
    public let title: String?
    public let body: String?
    /// Aksiyon düğmeleri (yoksa boş).
    public let buttons: [OnePushButton]

    /// `userInfo` (APNs) ya da FCM `data` sözlüğünden; işaret yoksa nil.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let id = OnePushPayload.string(userInfo[OnePushPayload.idKey]), !id.isEmpty else { return nil }
        pushId = id
        pushType = OnePushPayload.string(userInfo[OnePushPayload.typeKey])
        campaignId = OnePushPayload.string(userInfo[OnePushPayload.campaignKey])
            ?? OnePushPayload.string(userInfo[OnePushPayload.legacyCampaignKey])
        buttons = OnePushButton.parse(OnePushPayload.string(userInfo[OnePushPayload.buttonsKey]))
        deepLink = OnePushPayload.string(userInfo[OnePushPayload.deepLinkKey]).flatMap(URL.init(string:))
        // Görsel: önce bizim alanımız; yoksa FCM'in `notification.image` için APNs yüküne yazdığı `fcm_options.image`.
        // 0.5.x yalnız bizim alanımızı okuyordu; sunucu o alanı iOS'a göndermediği için görsel hiç eklenmiyordu.
        let fcmImage = (userInfo["fcm_options"] as? [AnyHashable: Any]).flatMap { OnePushPayload.string($0["image"]) }
        imageURL = (OnePushPayload.string(userInfo[OnePushPayload.imageKey]) ?? fcmImage).flatMap(URL.init(string:))
        audioURL = OnePushPayload.string(userInfo[OnePushPayload.audioKey]).flatMap(URL.init(string:))
        // Başlık/metin: önce bizim alanlarımız, yoksa APNs `aps.alert`.
        var t = OnePushPayload.string(userInfo[OnePushPayload.inboxTitleKey])
        var b = OnePushPayload.string(userInfo[OnePushPayload.inboxBodyKey])
        if let aps = userInfo["aps"] as? [AnyHashable: Any], let alert = aps["alert"] as? [AnyHashable: Any] {
            t = t ?? OnePushPayload.string(alert["title"])
            b = b ?? OnePushPayload.string(alert["body"])
        }
        title = t
        body = b
    }

    /// Dokunulan yerin bağlantısı: düğmenin kendi bağlantısı varsa o, yoksa (ya da bildirimin
    /// gövdesine dokunulduysa) bildirimin bağlantısı. Yönlendirmeyi uygulama yapar.
    public func link(forButton id: String?) -> URL? {
        buttons.first(where: { $0.id == id })?.link ?? deepLink
    }

    public static func isOnePush(_ userInfo: [AnyHashable: Any]) -> Bool {
        OnePushPayload(userInfo: userInfo) != nil
    }

    private static func string(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}
