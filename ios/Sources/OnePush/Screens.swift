import Foundation

/// Uygulamanın bir ekranı: bir bildirimin (ya da düğmesinin) götürebileceği yer.
///
/// Uygulama ekranlarını `OnePushConfig.screens` ile bildirir. Liste kayıtla birlikte panele gider;
/// panelde ONAYLANAN ekran kampanyalarda bağlantı hedefi olarak seçilir. `link` ekranın adresidir
/// (uygulamanın şeması ya da kendi evrensel bağlantısı) ve bir tane `{deger}` yer tutucusu
/// taşıyabilir: `shop://urun/{deger}` gibi bir ekran, kampanyada verilen ürün kimliğiyle açılır.
public struct OnePushScreen: Equatable {
    public static let placeholder = "{deger}"
    /// Değer en çok bu kadar karakterdir (sunucudaki sınırla aynı).
    public static let maxValueLength = 120

    /// Uygulama içindeki kalıcı ad (ör. `product`). Panelde görünmez; ekranın adı ve adresi değişse de aynı kalır.
    public let key: String
    /// Panelde görünen ad (ör. "Ürün sayfası"). Ekip panelde değiştirebilir.
    public let title: String
    public let link: String

    public init(key: String, title: String, link: String) {
        self.key = key
        self.title = title
        self.link = link
    }

    func json() -> [String: String] { ["key": key, "title": title, "link": link] }

    /// Adres bu ekrana mı gidiyor? Giderse yer tutucunun değeri (yer tutucusuz ekranda ""), gitmezse nil.
    /// Kural sunucudakiyle aynıdır: değer yalnız harf, rakam ve `. _ ~ -` karakterlerinden oluşur
    /// (ek sorgu alanı ya da başka bir yol sokulamaz).
    func value(for address: String) -> String? {
        guard let r = link.range(of: OnePushScreen.placeholder) else { return address == link ? "" : nil }
        let prefix = String(link[..<r.lowerBound]), suffix = String(link[r.upperBound...])
        guard address.hasPrefix(prefix), address.hasSuffix(suffix),
              address.count > prefix.count + suffix.count else { return nil }
        let value = String(address.dropFirst(prefix.count).dropLast(suffix.count))
        guard value.count <= OnePushScreen.maxValueLength,
              value.unicodeScalars.allSatisfy({ OnePushScreen.valueCharacters.contains($0) }) else { return nil }
        return value
    }

    private static let valueCharacters = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-")
}

/// Dokunulan bildirimin bağlantısı ve karşılık geldiği ekran.
public struct OnePushLink: Equatable {
    /// Bağlantının tamamı, panelin eklediği izleme alanlarıyla (`adjust_…`). Atıf SDK'sına bunu verin.
    public let url: URL
    /// Bağlantının eşleştiği bildirilmiş ekran; hiçbiriyle eşleşmiyorsa nil.
    public let screen: OnePushScreen?
    /// Yer tutuculu ekranda değer (ör. ürün kimliği); ekran değer almıyorsa nil.
    public let value: String?
    /// Dokunulan düğmenin kimliği; bildirimin gövdesine dokunulduysa nil.
    public let buttonId: String?
}

enum OnePushLinks {
    /// Panel, uygulamanın Adjust bağlantı kodu tanımlıysa bağlantıya bu önekle alan ekler.
    static let trackingPrefix = "adjust_"

    /// İzleme alanları ayıklanmış adres: ekran eşleşmesi bununla yapılır. Öteki sorgu alanları ve `#` parçası korunur.
    static func stripTracking(_ address: String) -> String {
        let parts = address.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let base = String(parts[0])
        guard let q = base.firstIndex(of: "?") else { return address }
        let kept = base[base.index(after: q)...].split(separator: "&").filter { !$0.hasPrefix(trackingPrefix) }
        var out = String(base[..<q])
        if !kept.isEmpty { out += "?" + kept.joined(separator: "&") }
        if parts.count > 1 { out += "#" + parts[1] }
        return out
    }

    static func resolve(_ url: URL, screens: [OnePushScreen], buttonId: String?) -> OnePushLink {
        let address = stripTracking(url.absoluteString)
        for s in screens {
            if let v = s.value(for: address) {
                return OnePushLink(url: url, screen: s, value: v.isEmpty ? nil : v, buttonId: buttonId)
            }
        }
        return OnePushLink(url: url, screen: nil, value: nil, buttonId: buttonId)
    }
}
