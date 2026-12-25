import Foundation
#if canImport(UserNotifications)
import UserNotifications

/// Notification Service Extension desteği (iOS teslim ölçümü + zengin görsel).
/// Uygulamada TEK NSE olur; misafir modunda zincir şöyle kurulur:
///
///     override func didReceive(_ request: UNNotificationRequest,
///                              withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
///         if OnePushNotificationService.process(request, appKey: "…", contentHandler: handler) { return }
///         // bizim değil → öteki sağlayıcının NSE sınıfına devret
///     }
///
/// Uzantı ana uygulamanın durumunu görmez; teslim olayı doğrudan sunucuya gider.
public enum OnePushNotificationService {
    /// Bizim push'umuzsa işler ve `true` döner (handler TAM BİR KEZ çağrılır); değilse `false`
    /// döner ve handler'a DOKUNMAZ.
    @discardableResult
    public static func process(_ request: UNNotificationRequest,
                               appKey: String,
                               endpoint: URL = URL(string: "https://one.adventuredigital.com/push/v1")!,
                               bundleId: String? = nil,
                               contentHandler: @escaping (UNNotificationContent) -> Void) -> Bool {
        process(request, appKey: appKey, bundleId: bundleId,
                transport: URLSessionTransport(endpoint: endpoint), download: defaultDownload,
                categories: SystemCategoryStore(), timeout: 20, contentHandler: contentHandler)
    }

    /// Uzantının içinde bulunduğu UYGULAMANIN paketi (`Uygulama.app/PlugIns/Uzanti.appex`).
    /// Uzantının kendi paket kimliği uygulamanınkinden farklıdır; sunucu kayıtlı paket adını
    /// bekler ve uzantının kimliğiyle gelen isteği 403 ile reddeder.
    static func hostBundle(of main: Bundle = .main) -> Bundle {
        let url = main.bundleURL
        guard url.pathExtension == "appex" else { return main }
        return Bundle(url: url.deletingLastPathComponent().deletingLastPathComponent()) ?? main
    }

    /// Uygulamanın paket kimliği (uzantının değil).
    public static var hostBundleIdentifier: String? { hostBundle().bundleIdentifier }

    /// Uygulamanın Info.plist'indeki `OnePushAppKey`; anahtar tek yerde durur, uzantıya ayrıca yazılmaz.
    public static var hostAppKey: String? {
        guard let key = hostBundle().object(forInfoDictionaryKey: "OnePushAppKey") as? String, !key.isEmpty else { return nil }
        return key
    }

    /// Görsel indirici: geçici dosya yolu ve (varsa) içerik türü.
    typealias Downloader = (URL, @escaping (URL?, String?) -> Void) -> Void

    static let defaultDownload: Downloader = { url, done in
        URLSession.shared.downloadTask(with: url) { tmp, response, _ in done(tmp, response?.mimeType) }.resume()
    }

    /// Dosya uzantısı: adreste varsa o; yoksa içerik türünden. iOS eki uzantıdan tanır;
    /// uzantısız adreste (çoğu CDN) ek oluşturulamaz ve bildirim görselsiz çıkardı.
    static func attachmentExtension(url: URL, mimeType: String?) -> String? {
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "gif"].contains(ext) { return ext }
        switch (mimeType ?? "").lowercased() {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        default: return nil
        }
    }

    /// Bildirime eklenen dosyanın türü.
    enum Media: Equatable { case image, audio }

    /// iOS ses eki sınırı (bayt). Daha büyük dosya eklenmez; bildirim eksiz gösterilir.
    static let audioMaxBytes = 5 * 1024 * 1024

    /// Eklenecek dosya: ses eki varsa o, yoksa görsel. iOS bildirimde tek ek gösterir; sunucu aynı dilde
    /// ikisini birlikte göndermez, yine de ikisi gelirse ses eki seçilir (ek asıl içeriktir).
    static func media(for p: OnePushPayload) -> (url: URL, kind: Media)? {
        if let a = p.audioURL { return (a, .audio) }
        if let i = p.imageURL { return (i, .image) }
        return nil
    }

    /// Ses dosyasının uzantısı: adreste varsa o; yoksa içerik türünden. Tanınmayan dosya eklenmez.
    static func audioExtension(url: URL, mimeType: String?) -> String? {
        let ext = url.pathExtension.lowercased()
        if ["mp3", "m4a", "wav", "aiff", "aif"].contains(ext) { return ext }
        switch (mimeType ?? "").lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a", "audio/aac": return "m4a"
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        default: return nil
        }
    }

    static func fileExtension(kind: Media, url: URL, mimeType: String?) -> String? {
        kind == .audio ? audioExtension(url: url, mimeType: mimeType) : attachmentExtension(url: url, mimeType: mimeType)
    }

    /// Dosya eklenebilir boyutta mı. Sınır yalnız ses ekinde uygulanır; boyut okunamadıysa dosya denenir
    /// (sistem kabul etmezse ek oluşmaz, bildirim eksiz gösterilir).
    static func withinLimit(kind: Media, bytes: Int?) -> Bool {
        guard kind == .audio, let b = bytes else { return true }
        return b <= audioMaxBytes
    }

    /// Testler taşıma, indirici, kategori deposu ve süreyi enjekte eder.
    @discardableResult
    static func process(_ request: UNNotificationRequest, appKey: String, bundleId: String?,
                        transport: OnePushTransport, download: @escaping Downloader,
                        categories: OnePushCategoryStore, now: @escaping () -> Date = Date.init, timeout: TimeInterval,
                        contentHandler: @escaping (UNNotificationContent) -> Void) -> Bool {
        let info = request.content.userInfo
        guard let p = OnePushPayload(userInfo: info) else { return false }
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        let headers = ["X-One-App-Key": appKey,
                       "X-One-Bundle-Id": bundleId ?? (hostBundleIdentifier ?? "unknown"),
                       "X-One-SDK": "ios-nse/\(onePushSDKVersion)"]
        let event: [String: Any] = ["events": [["type": "delivered", "push_id": p.pushId,
                                                 "ts": ISO8601DateFormatter().string(from: Date()),
                                                 "environment": EnvironmentDetector.current().rawValue]]]
        // İçerik TAM BİR KEZ teslim edilir. Eskiden hem iş bitince hem emniyet süresinde koşulsuz
        // çağrılıyordu (27 Kas 2026: okunarak bulundu, testle kilitlendi); sistem ikinci çağrıyı
        // beklemez, uzantı o sırada sonlandırılmış olabilir.
        let lock = NSLock()
        var delivered = false
        let finish = {
            lock.lock(); let first = !delivered; delivered = true; lock.unlock()
            if first { contentHandler(content) }
        }
        let group = DispatchGroup()
        group.enter()
        transport.send(path: "event", method: "POST", body: event, headers: headers) { _ in group.leave() }
        if let m = media(for: p) {
            group.enter()
            download(m.url) { tmp, mime in
                defer { group.leave() }
                guard let tmp = tmp, let ext = fileExtension(kind: m.kind, url: m.url, mimeType: mime) else { return }
                let size = ((try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber)?.intValue
                guard withinLimit(kind: m.kind, bytes: size) else { try? FileManager.default.removeItem(at: tmp); return }
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("onepush-\(UUID().uuidString).\(ext)")
                try? FileManager.default.moveItem(at: tmp, to: dest)
                if let att = try? UNNotificationAttachment(identifier: m.kind == .audio ? "one_audio" : "one_image", url: dest) {
                    lock.lock(); let late = delivered; lock.unlock()
                    if !late { content.attachments = [att] }
                }
            }
        }
        // Aksiyon düğmeleri: iOS düğmeyi ancak kayıtlı bir kategoriyle gösterir. Kategori burada,
        // bildirim gösterilmeden önce kaydedilir; mevcut kategoriler (uygulamanın, öteki sağlayıcının)
        // korunur. Yazdıktan sonra küme yeniden okunur: sistem listesini o okumayla tazeler, okuma
        // dönmeden içerik teslim edilirse ilk bildirim düğmesiz çıkabilir.
        if !p.buttons.isEmpty {
            group.enter()
            categories.load { existing in
                let plan = OnePushActions.plan(existing: existing, buttons: p.buttons, now: now())
                let apply = {
                    lock.lock(); let late = delivered; lock.unlock()
                    if !late { content.categoryIdentifier = plan.identifier }
                    group.leave()
                }
                guard let updated = plan.categories else { apply(); return }
                categories.save(updated)
                categories.load { _ in apply() }
            }
        }
        // Uzantı süresi sınırlı (~30 sn): en geç `timeout` sonunda içerik teslim edilir.
        group.notify(queue: .main) { finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish() }
        return true
    }
}
#endif
