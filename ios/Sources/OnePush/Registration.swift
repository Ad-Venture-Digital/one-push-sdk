import Foundation

/// Kayıt gövdesi (sunucu API `POST /push/v1/register`). Saf: cihaz bilgisi
/// dışarıdan verilir ki test deterministik olsun.
struct RegistrationPayload: Equatable {
    var token: String
    /// Sunucunun bildiği önceki token (token değiştiyse); sunucu eski kaydı bununla bulup yenisine çevirir.
    var previousToken: String? = nil
    var platform: String = "ios"
    var appInstanceId: String?
    var userId: String?
    var attributes: [String: String]
    var tags: [String]
    var locale: String
    var timeZone: String
    var appVersion: String
    var osVersion: String
    var deviceModel: String
    var environment: OnePushEnvironment
    var consent: Bool
    var permission: String   // granted | denied | not_determined | unknown
    /// Uygulamanın bildirdiği ekranlar. Boşsa alan gövdeye HİÇ yazılmaz: sunucu "ekran bildirmedi" ile
    /// "ekranı yok" halini ayırır ve bildirmeyen sürümün kaydı paneldeki listeyi değiştirmez.
    var screens: [OnePushScreen] = []

    func json() -> [String: Any] {
        var d: [String: Any] = [
            "token": token, "platform": platform, "attributes": attributes, "tags": tags.sorted(),
            "locale": locale, "tz": timeZone, "app_version": appVersion, "os_version": osVersion,
            "device_model": deviceModel, "environment": environment.rawValue, "consent": consent,
            "permission": permission, "sdk_version": onePushSDKVersion,
        ]
        if let p = previousToken { d["previous_token"] = p }
        if let a = appInstanceId { d["app_instance_id"] = a }
        if let u = userId { d["user_id"] = u }
        if !screens.isEmpty { d["screens"] = screens.map { $0.json() } }
        return d
    }

    /// Gövdenin kararlı özeti (anahtarlar sıralı). `previous_token` özete GİRMEZ: o alan değişim
    /// onaylanınca kendiliğinden düşer; özete girseydi her token değişimi ikinci bir kayıt üretirdi.
    func digest() -> String {
        var d = json()
        d.removeValue(forKey: "previous_token")
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return "" }
        var h: UInt64 = 0xcbf29ce484222325            // FNV-1a 64: kriptografik değil, değişim tespiti için
        for b in data { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}

/// Uygulama ve cihaz bilgisi okuyucusu; iOS dışı derlemede makul değerler.
struct DeviceInfo {
    var appVersion: String
    var osVersion: String
    var deviceModel: String
    var locale: String
    var timeZone: String

    static func current() -> DeviceInfo {
        let v = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
        let b = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var model = "unknown"
        var sys = utsname(); uname(&sys)
        let mirror = Mirror(reflecting: sys.machine)
        let id = mirror.children.reduce(into: "") { acc, c in
            if let v = c.value as? Int8, v != 0 { acc.append(Character(UnicodeScalar(UInt8(v)))) }
        }
        if !id.isEmpty { model = id }
        return DeviceInfo(appVersion: "\(v) (\(b))",
                          osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                          deviceModel: model,
                          locale: Locale.current.identifier,
                          timeZone: TimeZone.current.identifier)
    }
}
