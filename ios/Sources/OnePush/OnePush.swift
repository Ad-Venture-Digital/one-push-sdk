import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Ad Venture One Push — uygulamanın gördüğü yüzey (docs/ONE_PUSH_PLANI.md bölüm 4).
/// Bütün çağrılar `start` sonrası geçerlidir; öncesinde sessizce yok sayılır ve
/// `logger` yazar (çökertmek bir pazarlama SDK'sına yakışmaz).
public enum OnePush {
    private static let lock = NSLock()
    private static var shared: OnePushClient?
    private static var foregroundObserver: NSObjectProtocol?

    public static var client: OnePushClient? { lock.withLock { shared } }

    @discardableResult
    public static func start(_ config: OnePushConfig) -> OnePushClient {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("OnePush", isDirectory: true)
        let c = OnePushClient(config: config, transport: URLSessionTransport(endpoint: config.endpoint),
                              storageDirectory: dir)
        lock.withLock { shared = c }
        c.flush()
        observeForeground()
        // `start` uygulama zaten öndeyken çağrıldıysa (Flutter / React Native: başlatma arayüz açıldıktan
        // sonra gelir) "öne geldi" bildirimi çoktan geçmiştir; bu açılış sayılmadan kalmasın.
        #if canImport(UIKit) && !os(watchOS)
        DispatchQueue.main.async { if appIsActive() { client?.appOpened(); client?.syncSounds() } }
        #endif
        return c
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Uygulama şu an önde mi. Uzantıda (bildirim servis uzantısı) her zaman hayır. Paylaşılan uygulama
    /// nesnesine adıyla ulaşılır: doğrudan erişim uzantı hedeflerinde derlenmez.
    private static func appIsActive() -> Bool {
        guard !Bundle.main.bundlePath.hasSuffix(".appex") else { return false }
        let sel = NSSelectorFromString("sharedApplication")
        guard UIApplication.responds(to: sel),
              let app = UIApplication.perform(sel)?.takeUnretainedValue() as? UIApplication else { return false }
        return app.applicationState == .active
    }
    #endif

    /// Uygulama öne geldiğinde izin durumu tazelenir, açılış olayı yazılır ve bekleyen kuyruk gönderilir.
    /// Sistem izin sorusu kapanınca da uygulama yeniden etkin olur; yani izin cevabı
    /// bir sonraki açılışı beklemeden sunucuya ulaşır. Yalnız bildirim DİNLENİR:
    /// delege ya da yöntem ele geçirilmez (misafir moduyla uyumlu, K12).
    private static func observeForeground() {
        #if canImport(UIKit) && canImport(UserNotifications) && !os(watchOS)
        let already: Bool = lock.withLock { foregroundObserver != nil }
        guard !already else { return }
        let token = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            refreshPermissionStatus()
            client?.appOpened()
            client?.syncSounds()
            client?.flush()
        }
        lock.withLock { foregroundObserver = token }
        #endif
    }

    /// Testler ve adaptörler için: hazır bir istemciyi paylaşılan yap.
    public static func use(_ client: OnePushClient) { lock.withLock { shared = client } }

    public static func setPushToken(_ token: String) { client?.setPushToken(token) }
    public static func setAppInstanceId(_ id: String) { client?.setAppInstanceId(id) }
    public static func setUserId(_ id: String) { client?.setUserId(id) }
    public static func clearUserId() { client?.setUserId(nil) }
    public static func setUserAttribute(_ key: String, _ value: String?) { client?.setUserAttribute(key, value) }
    public static func addTag(_ tag: String) { client?.addTag(tag) }
    public static func removeTag(_ tag: String) { client?.removeTag(tag) }
    public static func setConsent(_ granted: Bool) { client?.setConsent(granted) }
    public static func track(_ event: String, _ params: [String: String] = [:]) { client?.track(event, params: params) }
    public static func flush() { client?.flush() }
    /// Açılış olayını elle bildirir. SDK bunu uygulama öne gelince kendisi yapar; yalnız kendi yaşam
    /// döngüsünü yöneten uygulamalar içindir. Aralık kuralı burada da geçerlidir.
    public static func appOpened() { client?.appOpened() }
    /// Bildirim seslerini şimdi eşitler (0.6.0). SDK bunu uygulama öne geldiğinde kendisi yapar; elle çağırmak gerekmez.
    public static func syncSounds(force: Bool = true) { client?.syncSounds(force: force) }

    /// Payload bizim mi? Misafir modunda uygulamanın yönlendirme kararı.
    public static func isOnePushMessage(_ userInfo: [AnyHashable: Any]) -> Bool { OnePushPayload.isOnePush(userInfo) }

    /// Bildirim ALINDI (arka planda ya da ön planda). Bizim değilse `false`.
    @discardableResult
    public static func handle(_ userInfo: [AnyHashable: Any]) -> Bool { client?.handle(userInfo, opened: false) ?? false }

    /// Kullanıcı bildirime DOKUNDU. Bizim değilse `false`.
    @discardableResult
    public static func didOpen(_ userInfo: [AnyHashable: Any]) -> Bool { client?.handle(userInfo, opened: true) ?? false }

    /// Bağlantı kancası (`start` sonrası çağırın): kullanıcı bağlantısı olan bir bildirime ya da düğmesine
    /// dokununca çağrılır; `didOpen` onu kendisi tetikler. `link.screen` bildirdiğiniz ekrandır,
    /// `link.value` yer tutucunun değeri, `link.url` atıf SDK'sına verilecek tam bağlantıdır.
    public static func onLink(_ handler: ((OnePushLink) -> Void)?) { client?.onLink = handler }

    public static var inbox: [InboxItem] { client?.inboxItems() ?? [] }
    public static func markInboxRead(_ pushId: String) { client?.markInboxRead(pushId) }

    #if canImport(UserNotifications)
    /// `userNotificationCenter(_:didReceive:)` içinden tek satır.
    /// Kullanıcı bir aksiyon düğmesine dokunduysa açılış o düğmenin kimliğiyle bildirilir.
    @discardableResult
    public static func didOpen(_ response: UNNotificationResponse) -> Bool {
        client?.handle(response.notification.request.content.userInfo, opened: true,
                       action: OnePushActions.buttonId(actionIdentifier: response.actionIdentifier)) ?? false
    }

    /// Dokunulan bildirimin bağlantısı: düğmenin bağlantısı varsa o, yoksa bildirimin bağlantısı.
    /// SDK bağlantıyı AÇMAZ; uygulama yönlendirmeyi kendi yapar. Bizim bildirimimiz değilse nil.
    public static func link(for response: UNNotificationResponse) -> URL? {
        OnePushPayload(userInfo: response.notification.request.content.userInfo)?
            .link(forButton: OnePushActions.buttonId(actionIdentifier: response.actionIdentifier))
    }

    /// `link(for:)` ile aynı bağlantı, eşleştiği ekran ve değeriyle (kanca kullanmayan uygulamalar için).
    public static func openedLink(for response: UNNotificationResponse) -> OnePushLink? {
        client?.link(for: response.notification.request.content.userInfo,
                     action: OnePushActions.buttonId(actionIdentifier: response.actionIdentifier))
    }

    /// İzin isteği. `softPrompt` verilirse önce o çalışır ve `true` dönerse sistem
    /// izni sorulur (K16: ön ekran isteğe bağlı; sistem iznini bir kez sorabilirsin).
    public static func requestPermission(softPrompt: ((@escaping (Bool) -> Void) -> Void)? = nil,
                                         options: UNAuthorizationOptions = [.alert, .badge, .sound],
                                         completion: ((Bool) -> Void)? = nil) {
        let ask: () -> Void = {
            UNUserNotificationCenter.current().requestAuthorization(options: options) { granted, _ in
                client?.setPermission(granted ? "granted" : "denied")
                completion?(granted)
            }
        }
        if let soft = softPrompt {
            soft { proceed in if proceed { ask() } else { client?.setPermission("deferred"); completion?(false) } }
        } else {
            ask()
        }
    }

    /// Mevcut izin durumunu sunucuya bildirir (başlangıçta ve ön plana dönüşte çağır).
    public static func refreshPermissionStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let v: String
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: v = "granted"
            case .denied: v = "denied"
            case .notDetermined: v = "not_determined"
            @unknown default: v = "unknown"
            }
            client?.setPermission(v)
        }
    }
    #endif
}
