import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Bildirimdeki aksiyon düğmesi. Sunucu `data.one_dugmeler` alanında tek satır JSON gönderir:
/// `[{"id":"d1","baslik":"Dinle","hedef":"app://cal"},{"id":"d2","baslik":"Sonra"}]`.
/// Kimlik sıradır (`d1`, `d2`, `d3`) ve her dilde aynı düğmeyi gösterir; `hedef` yoksa düğme
/// uygulamayı açar ve bildirimin kendi bağlantısı geçerlidir.
public struct OnePushButton: Equatable {
    public let id: String
    public let title: String
    public let link: URL?

    /// Bozuk ya da boş alan düğmesiz bildirim demektir (liste boş döner); yarım satır atlanır.
    static func parse(_ raw: String?) -> [OnePushButton] {
        guard let raw = raw, let data = raw.data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let id = d["id"] as? String, !id.isEmpty, let title = d["baslik"] as? String, !title.isEmpty else { return nil }
            return OnePushButton(id: id, title: title, link: (d["hedef"] as? String).flatMap(URL.init(string:)))
        }
    }
}

/// Düğmelerin iOS karşılığı: bildirim kategorisi ve aksiyon kimlikleri.
/// iOS düğmeyi ancak ÖNCEDEN kayıtlı bir kategoriyle gösterir; kategori bildirim uzantısında,
/// bildirim gösterilmeden hemen önce kaydedilir (`OnePushNotificationService`).
enum OnePushActions {
    static let categoryPrefix = "one_push."
    static let actionPrefix = "one_dugme."
    /// Bizim kategorilerimizin üst sınırı; aşılınca EN ESKİ olan düşer (eski bildirim büyük
    /// olasılıkla kapatılmıştır). Uygulamanın ve öteki sağlayıcının kategorilerine dokunulmaz.
    static let categoryLimit = 24

    static func actionIdentifier(_ buttonId: String) -> String { actionPrefix + buttonId }

    /// Dokunulan aksiyon bizim düğmemizse kimliği; bildirimin gövdesine dokunulduysa ya da
    /// aksiyon başkasınınsa nil.
    static func buttonId(actionIdentifier: String?) -> String? {
        guard let a = actionIdentifier, a.hasPrefix(actionPrefix) else { return nil }
        let id = String(a.dropFirst(actionPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// Aynı kimlik ve başlık dizisi her süreçte aynı imzayı verir (FNV-1a; `Hasher` süreç başına tuzludur).
    static func signature(_ buttons: [OnePushButton]) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in buttons {
            for byte in Array("\(b.id)\u{1F}\(b.title)\u{1E}".utf8) { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        }
        return String(h, radix: 16)
    }

    static func epoch(ofCategory identifier: String) -> Int {
        Int(identifier.split(separator: ".").last ?? "") ?? 0
    }

    #if canImport(UserNotifications)
    /// Bu düğmeler için kullanılacak kategori ve (yeni kayıt gerekiyorsa) yazılacak tam küme.
    /// Aynı düğmeler için kayıtlı kategori varsa o kullanılır ve küme nil döner (yazma yok).
    static func plan(existing: Set<UNNotificationCategory>, buttons: [OnePushButton],
                     now: Date) -> (identifier: String, categories: Set<UNNotificationCategory>?) {
        let stem = categoryPrefix + signature(buttons) + "."
        if let found = existing.map({ $0.identifier }).filter({ $0.hasPrefix(stem) }).sorted().last {
            return (found, nil)
        }
        let identifier = stem + String(Int(now.timeIntervalSince1970))
        let actions = buttons.map {
            UNNotificationAction(identifier: actionIdentifier($0.id), title: $0.title, options: [.foreground])
        }
        let fresh = UNNotificationCategory(identifier: identifier, actions: actions, intentIdentifiers: [], options: [])
        let ours = existing.filter { $0.identifier.hasPrefix(categoryPrefix) }
            .sorted { (epoch(ofCategory: $0.identifier), $0.identifier) < (epoch(ofCategory: $1.identifier), $1.identifier) }
        var result = existing.filter { !$0.identifier.hasPrefix(categoryPrefix) }
        ours.suffix(categoryLimit - 1).forEach { result.insert($0) }
        result.insert(fresh)
        return (identifier, result)
    }
    #endif
}

#if canImport(UserNotifications)
/// Kategori deposu: gerçekte `UNUserNotificationCenter`, testte sahte.
protocol OnePushCategoryStore {
    func load(_ done: @escaping (Set<UNNotificationCategory>) -> Void)
    func save(_ categories: Set<UNNotificationCategory>)
}

struct SystemCategoryStore: OnePushCategoryStore {
    func load(_ done: @escaping (Set<UNNotificationCategory>) -> Void) {
        UNUserNotificationCenter.current().getNotificationCategories(completionHandler: done)
    }
    func save(_ categories: Set<UNNotificationCategory>) {
        UNUserNotificationCenter.current().setNotificationCategories(categories)
    }
}
#endif
