import Foundation
import MiniXCTest   // Xcode gelince: import XCTest
#if canImport(UserNotifications)
import UserNotifications
#endif
@testable import OnePush

/// Sahte taşıma: çağrıları kaydeder, istenen cevabı verir (gerçeğin yüzeyi: path, method, body, headers).
final class FakeTransport: OnePushTransport {
    struct Call { let path: String; let method: String; let body: [String: Any]; let headers: [String: String] }
    var calls: [Call] = []
    var failNext = 0
    /// Yola özel cevap (ör. `sounds`): verilmişse `["ok": true]` yerine bu döner.
    var replies: [String: [String: Any]] = [:]
    /// `hold` açıkken cevap verilmez, bekletilir: isteğin UÇUŞTA olduğu an sınanır
    /// (gerçek ağda cevap hemen gelmez; anında cevap veren sahte yarışı gizler).
    var hold = false
    private var held: [() -> Void] = []
    func release() { let h = held; held = []; h.forEach { $0() } }
    func send(path: String, method: String, body: [String: Any], headers: [String: String],
              completion: @escaping (Result<[String: Any], TransportError>) -> Void) {
        calls.append(Call(path: path, method: method, body: body, headers: headers))
        if hold { held.append { completion(.success(["ok": true])) }; return }
        if failNext > 0 { failNext -= 1; completion(.failure(.http(503))); return }
        completion(.success(replies[path] ?? ["ok": true]))
    }
    func paths() -> [String] { calls.map { "\($0.method) \($0.path)" } }
}

#if canImport(UserNotifications)
/// Sahte kategori deposu: çağrı sırasını kaydeder; `hold` açıkken okuma cevap vermez.
final class FakeCategoryStore: OnePushCategoryStore {
    var current: Set<UNNotificationCategory> = []
    var calls: [String] = []
    var hold = false
    func load(_ done: @escaping (Set<UNNotificationCategory>) -> Void) {
        calls.append("load")
        if !hold { done(current) }
    }
    func save(_ categories: Set<UNNotificationCategory>) { calls.append("save"); current = categories }
}
#endif

final class OnePushTests: XCTestCase {
    var dir: URL!
    var transport: FakeTransport!
    #if canImport(UserNotifications)
    var kategoriler = FakeCategoryStore()
    #endif
    var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("onepush-test-\(UUID().uuidString)")
        transport = FakeTransport()
        #if canImport(UserNotifications)
        kategoriler = FakeCategoryStore()
        #endif
    }

    func makeClient(consent: Bool = true, env: OnePushEnvironment = .testFlight,
                    appVersion: String = "1.2 (34)", locale: String = "tr_TR",
                    screens: [OnePushScreen] = [], autoAppOpen: Bool = true) -> OnePushClient {
        let cfg = OnePushConfig(appKey: "app_abc", environment: env, attributionWindow: 3600, screens: screens,
                                autoAppOpen: autoAppOpen, appOpenInterval: 6 * 3600)
        let info = DeviceInfo(appVersion: appVersion, osVersion: "17.1.0", deviceModel: "iPhone15,2",
                              locale: locale, timeZone: "Europe/Istanbul")
        let c = OnePushClient(config: cfg, transport: transport, storageDirectory: dir, deviceInfo: info,
                              environment: env, bundleId: "com.lumvio.app", now: { self.clock })
        if !consent { c.setConsent(false) }
        return c
    }

    // MARK: payload
    func test_payload_isareti_ve_aps_alert_yedegi() {
        let info: [AnyHashable: Any] = ["one_push_id": "p1", "one_push_turu": "promosyon",
                                        "aps": ["alert": ["title": "Başlık", "body": "Metin"]]]
        let p = OnePushPayload(userInfo: info)!
        XCTAssertEqual(p.pushId, "p1"); XCTAssertEqual(p.pushType, "promosyon")
        XCTAssertEqual(p.title, "Başlık"); XCTAssertEqual(p.body, "Metin")
        XCTAssertTrue(OnePushPayload.isOnePush(info))
        XCTAssertFalse(OnePushPayload.isOnePush(["custom": ["i": "onesignal-id"]]))   // öteki sağlayıcı
        XCTAssertNil(OnePushPayload(userInfo: ["one_push_id": ""]))
    }

    // MARK: ortam
    func test_ortam_tespiti_debug_testflight_store() {
        XCTAssertEqual(EnvironmentDetector.detect(debugBuild: true, receiptName: "receipt", hasEmbeddedProvision: false), .debug)
        XCTAssertEqual(EnvironmentDetector.detect(debugBuild: false, receiptName: "sandboxReceipt", hasEmbeddedProvision: false), .testFlight)
        XCTAssertEqual(EnvironmentDetector.detect(debugBuild: false, receiptName: "receipt", hasEmbeddedProvision: true), .testFlight)
        XCTAssertEqual(EnvironmentDetector.detect(debugBuild: false, receiptName: "receipt", hasEmbeddedProvision: false), .store)
        XCTAssertEqual(OnePushEnvironment.store.rawValue, "production")
    }

    // MARK: kuyruk
    func test_kuyruk_diske_yazar_ve_yeniden_acilinca_okur() {
        let q = EventQueue(directory: dir)
        q.append(PushEvent(kind: .delivered, pushId: "a", eventName: nil, params: nil, ts: clock, environment: .store))
        q.append(PushEvent(kind: .track, pushId: nil, eventName: "purchase", params: ["v": "9"], ts: clock, environment: .store))
        let q2 = EventQueue(directory: dir)
        XCTAssertEqual(q2.count, 2)
        XCTAssertEqual(q2.peek(1).first?.pushId, "a")
        q2.commit(1)
        XCTAssertEqual(EventQueue(directory: dir).count, 1)
    }

    // MARK: kayıt
    func test_token_gelmeden_kayit_gitmez_gelince_basliklarla_gider() {
        let c = makeClient()
        c.setUserId("u1")
        XCTAssertTrue(transport.calls.isEmpty)
        c.setPushToken("tok1")
        XCTAssertEqual(transport.paths(), ["POST register"])
        let call = transport.calls[0]
        XCTAssertEqual(call.headers["X-One-App-Key"], "app_abc")
        XCTAssertEqual(call.headers["X-One-Bundle-Id"], "com.lumvio.app")
        XCTAssertEqual(call.body["token"] as? String, "tok1")
        XCTAssertEqual(call.body["user_id"] as? String, "u1")
        XCTAssertEqual(call.body["environment"] as? String, "test")
        XCTAssertEqual(call.body["consent"] as? Bool, true)
        XCTAssertEqual(call.body["sdk_version"] as? String, onePushSDKVersion)
        XCTAssertFalse(c.snapshot.registrationPending)
    }

    func test_ozellik_ve_etiket_degisince_yeniden_kayit_ayni_deger_gondermez() {
        let c = makeClient(); c.setPushToken("tok1")
        c.setUserAttribute("plan", "pro"); c.addTag("vip"); c.addTag("vip")
        XCTAssertEqual(transport.paths().filter { $0 == "POST register" }.count, 3)
        let son = transport.calls.last!
        XCTAssertEqual((son.body["attributes"] as? [String: String])?["plan"], "pro")
        XCTAssertEqual(son.body["tags"] as? [String], ["vip"])
        c.removeTag("vip"); c.setUserAttribute("plan", nil)
        XCTAssertEqual(transport.calls.last?.body["tags"] as? [String], [])
        XCTAssertEqual((transport.calls.last?.body["attributes"] as? [String: String])?.count, 0)
    }

    func test_kayit_dusunce_bekler_sonraki_flush_yeniden_dener() {
        transport.failNext = 1
        let c = makeClient(); c.setPushToken("tok1")
        XCTAssertTrue(c.snapshot.registrationPending)
        c.flush()
        XCTAssertFalse(c.snapshot.registrationPending)
        XCTAssertEqual(transport.paths(), ["POST register", "POST register"])
    }

    func test_kayit_UCUSTAYKEN_gelen_degisiklik_KAYBOLMAZ() {
        transport.hold = true
        let c = makeClient(); c.setPushToken("tok1")          // ilk kayıt uçuşta
        c.setPermission("granted")                              // cevap gelmeden değişiklik
        XCTAssertEqual(transport.paths(), ["POST register"])
        transport.hold = false
        transport.release()                                     // ilk kayıt başarıyla döner
        XCTAssertEqual(transport.paths(), ["POST register", "POST register"])
        XCTAssertEqual(transport.calls.last?.body["permission"] as? String, "granted")
        XCTAssertFalse(c.snapshot.registrationPending)
    }

    func test_token_degisince_ESKI_token_bildirilir_onaydan_sonra_bildirilmez() {
        let c = makeClient(); c.setPushToken("tok1")
        XCTAssertTrue(transport.calls[0].body["previous_token"] == nil)
        c.setPushToken("tok2")
        XCTAssertEqual(transport.calls.last?.body["token"] as? String, "tok2")
        XCTAssertEqual(transport.calls.last?.body["previous_token"] as? String, "tok1")
        c.addTag("vip")                                         // değişim onaylandı: artık bildirilmez
        XCTAssertTrue(transport.calls.last?.body["previous_token"] == nil)
        XCTAssertEqual(transport.calls.last?.body["token"] as? String, "tok2")
    }

    func test_token_degisimi_ONAYLANMADAN_yine_degisirse_sunucunun_BILDIGI_token_bildirilir() {
        let c = makeClient(); c.setPushToken("tok1")
        transport.failNext = 2
        c.setPushToken("tok2")                                  // sunucuya ulaşmadı
        c.setPushToken("tok3")                                  // sunucuya ulaşmadı
        c.flush()
        XCTAssertEqual(transport.calls.last?.body["token"] as? String, "tok3")
        XCTAssertEqual(transport.calls.last?.body["previous_token"] as? String, "tok1")
        XCTAssertFalse(c.snapshot.registrationPending)
    }

    func test_token_ESKISINE_donerse_kendini_eski_token_diye_bildirmez() {
        let c = makeClient(); c.setPushToken("tok1")
        transport.failNext = 1
        c.setPushToken("tok2")                                  // sunucuya ulaşmadı
        c.setPushToken("tok1")                                  // sunucunun bildiği token'a geri döndü
        XCTAssertEqual(transport.calls.last?.body["token"] as? String, "tok1")
        XCTAssertTrue(transport.calls.last?.body["previous_token"] == nil)
    }

    func test_eski_token_yeniden_acilista_UNUTULMAZ() {
        transport.failNext = 1
        var c = makeClient(); c.setPushToken("tok1")           // düşer: sunucu hiçbir şey bilmiyor
        c.flush()                                                // tok1 onaylandı
        transport.failNext = 1
        c.setPushToken("tok2")                                  // düşer
        c = makeClient()                                        // uygulama yeniden açıldı
        c.flush()
        XCTAssertEqual(transport.calls.last?.body["previous_token"] as? String, "tok1")
    }

    // MARK: olaylar
    func test_bizim_olmayan_payload_DOKUNULMAZ_false_doner() {
        let c = makeClient(); c.setPushToken("t")
        let n = transport.calls.count
        XCTAssertFalse(c.handle(["custom": ["i": "x"], "aps": ["alert": "y"]], opened: false))
        XCTAssertEqual(transport.calls.count, n)
        XCTAssertTrue(c.inboxItems().isEmpty)
    }

    func test_alindi_olayi_kutuya_ve_sunucuya_gider() {
        let c = makeClient(); c.setPushToken("t")
        XCTAssertTrue(c.handle(["one_push_id": "p9", "one_baslik": "Kampanya", "one_metin": "Bugün"], opened: false))
        XCTAssertEqual(transport.paths().last, "POST event")
        XCTAssertEqual(transport.calls.last!.headers["X-One-Device-Token"], "t")
        let events = transport.calls.last!.body["events"] as! [[String: Any]]
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0]["type"] as? String, "delivered")
        XCTAssertEqual(events[0]["push_id"] as? String, "p9")
        XCTAssertEqual(events[0]["environment"] as? String, "test")
        XCTAssertEqual(c.inboxItems().first?.title, "Kampanya")
        XCTAssertEqual(c.inboxItems().first?.read, false)
        XCTAssertEqual(c.queue.count, 0)
    }

    func test_acilis_GA4_koprusunu_cagirir_ve_kutuyu_okundu_yapar() {
        let c = makeClient(); c.setPushToken("t")
        var logged: (String, [String: String])?
        c.analyticsLogger = { logged = ($0, $1) }
        c.handle(["one_push_id": "p1", "one_push_turu": "geri_kazanim", "one_kampanya_id": "k7"], opened: false)
        c.handle(["one_push_id": "p1", "one_push_turu": "geri_kazanim", "one_kampanya_id": "k7"], opened: true)
        XCTAssertEqual(logged?.0, "one_push_open")
        XCTAssertEqual(logged?.1, ["push_id": "p1", "push_turu": "geri_kazanim", "kampanya_id": "k7"])
        XCTAssertEqual(c.inboxItems().count, 1)
        XCTAssertEqual(c.inboxItems().first?.read, true)
        let turler = transport.calls.filter { $0.path == "event" }
            .flatMap { ($0.body["events"] as! [[String: Any]]).map { $0["type"] as! String } }
        XCTAssertEqual(turler, ["delivered", "opened"])
    }

    func test_track_pencere_icinde_push_a_baglanir_disinda_baglanmaz() {
        let c = makeClient(); c.setPushToken("t")
        c.handle(["one_push_id": "p1"], opened: true)
        c.track("purchase", params: ["value": "199"])
        var e = (transport.calls.last!.body["events"] as! [[String: Any]])[0]
        XCTAssertEqual(e["type"] as? String, "track"); XCTAssertEqual(e["push_id"] as? String, "p1")
        XCTAssertEqual((e["params"] as? [String: String])?["value"], "199")
        clock = clock.addingTimeInterval(3601)                       // pencere 3600 sn
        c.track("purchase")
        e = (transport.calls.last!.body["events"] as! [[String: Any]])[0]
        XCTAssertNil(e["push_id"])
    }

    func test_onay_kapaninca_kayit_SILINIR_olay_gitmez_acilinca_yeniden_kayit() {
        let c = makeClient(); c.setPushToken("t")
        c.setConsent(false)
        XCTAssertEqual(transport.paths().last, "DELETE register")
        XCTAssertEqual(transport.calls.last?.body["token"] as? String, "t")
        let n = transport.calls.count
        XCTAssertTrue(c.handle(["one_push_id": "p1"], opened: true))   // bizim, ama kayıt YOK
        c.track("purchase")
        XCTAssertEqual(transport.calls.count, n)
        XCTAssertEqual(c.queue.count, 0)
        c.setConsent(true)
        XCTAssertEqual(transport.paths().last, "POST register")
        XCTAssertEqual(transport.calls.last?.body["consent"] as? Bool, true)
    }

    func test_gonderim_dusunce_olaylar_kuyrukta_KALIR_sonra_bosalir() {
        let c = makeClient(); c.setPushToken("t")
        transport.failNext = 1
        c.handle(["one_push_id": "p1"], opened: false)
        XCTAssertEqual(c.queue.count, 1)
        c.handle(["one_push_id": "p2"], opened: false)                // başarılı: ikisi tek partide
        XCTAssertEqual(c.queue.count, 0)
        let son = transport.calls.last!.body["events"] as! [[String: Any]]
        XCTAssertEqual(son.map { $0["push_id"] as! String }, ["p1", "p2"])
    }

    func test_durum_diske_yazilir_yeniden_acilinca_token_ve_kullanici_durur() {
        let c = makeClient(); c.setPushToken("t"); c.setUserId("u")
        let c2 = makeClient()
        XCTAssertEqual(c2.snapshot.token, "t"); XCTAssertEqual(c2.snapshot.userId, "u")
    }

    func test_facade_start_olmadan_cokmez() {
        OnePush.use(makeClient())
        XCTAssertFalse(OnePush.isOnePushMessage(["x": 1]))
        OnePush.setPushToken("tok")
        XCTAssertEqual(transport.paths(), ["POST register"])
    }

    // MARK: cihaz bilgisi değişimi
    func test_token_AYNIYKEN_surum_ya_da_dil_degisirse_YENIDEN_kayit_gider_degismezse_GITMEZ() {
        var c = makeClient(); c.setPushToken("tok1")
        XCTAssertEqual(transport.paths(), ["POST register"])
        c = makeClient(); c.flush()                              // yeniden açılış, hiçbir şey değişmedi
        XCTAssertEqual(transport.paths(), ["POST register"])    // gereksiz kayıt YOK
        c = makeClient(appVersion: "1.3 (40)"); c.flush()        // uygulama güncellendi, token aynı
        XCTAssertEqual(transport.paths(), ["POST register", "POST register"])
        XCTAssertEqual(transport.calls.last?.body["app_version"] as? String, "1.3 (40)")
        XCTAssertTrue(transport.calls.last?.body["previous_token"] == nil)
        c.flush(); c = makeClient(appVersion: "1.3 (40)"); c.flush()
        XCTAssertEqual(transport.paths().count, 2)              // aynı bilgi bir kez gider
        c = makeClient(appVersion: "1.3 (40)", locale: "en_US"); c.flush()
        XCTAssertEqual(transport.calls.last?.body["locale"] as? String, "en_US")
        XCTAssertEqual(transport.paths().count, 3)
    }

    func test_token_degisimi_onaylaninca_IKINCI_kayit_URETMEZ() {
        let c = makeClient(); c.setPushToken("tok1"); c.setPushToken("tok2")
        XCTAssertEqual(transport.paths().count, 2)
        c.flush(); c.flush()                                     // eski token alanı düştü diye yeniden kayıt gitmez
        XCTAssertEqual(transport.paths().count, 2)
    }

    func test_cihaz_bilgisi_degisimi_sunucuya_ULASMADIYSA_sonraki_acilista_yeniden_denenir() {
        var c = makeClient(); c.setPushToken("tok1")
        transport.failNext = 1
        c = makeClient(appVersion: "1.3 (40)"); c.flush()        // düşer
        c = makeClient(appVersion: "1.3 (40)"); c.flush()        // yeniden dener
        XCTAssertEqual(transport.paths().count, 3)
        XCTAssertEqual(transport.calls.last?.body["app_version"] as? String, "1.3 (40)")
        c.flush()
        XCTAssertEqual(transport.paths().count, 3)
    }

    func test_ONAY_KAPALIYKEN_cihaz_bilgisi_degisse_de_kayit_GITMEZ() {
        var c = makeClient(); c.setPushToken("tok1"); c.setConsent(false)      // kayıt sunucudan silindi
        let once = transport.paths().count
        c = makeClient(appVersion: "1.3 (40)"); c.flush()
        XCTAssertEqual(transport.paths().count, once)           // silinen kayıt geri DOĞMAZ (K7)
    }

    // MARK: bildirim uzantısı (NSE)
    #if canImport(UserNotifications)
    private func istek(_ userInfo: [AnyHashable: Any]) -> UNNotificationRequest {
        let c = UNMutableNotificationContent(); c.title = "B"; c.userInfo = userInfo
        return UNNotificationRequest(identifier: "r1", content: c, trigger: nil)
    }
    private func bekle(_ sn: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(sn)) }
    #endif

    func test_uzanti_bizim_olmayan_bildirime_DOKUNMAZ() {
        #if canImport(UserNotifications)
        var cagri = 0
        let bizim = OnePushNotificationService.process(istek(["custom": ["i": "onesignal"]]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, timeout: 0.05) { _ in cagri += 1 }
        bekle(0.15)
        XCTAssertFalse(bizim); XCTAssertEqual(cagri, 0); XCTAssertTrue(transport.calls.isEmpty)
        #endif
    }

    func test_uzanti_teslim_olayini_gonderir_icerigi_TAM_BIR_KEZ_teslim_eder() {
        #if canImport(UserNotifications)
        var cagri = 0
        let bizim = OnePushNotificationService.process(istek(["one_push_id": "kmp_1:7"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, timeout: 0.05) { _ in cagri += 1 }
        bekle(0.2)                                             // iş bitti VE emniyet süresi doldu
        XCTAssertTrue(bizim)
        XCTAssertEqual(cagri, 1)
        XCTAssertEqual(transport.paths(), ["POST event"])
        let call = transport.calls[0]
        XCTAssertEqual(call.headers["X-One-App-Key"], "app_abc")
        XCTAssertEqual(call.headers["X-One-Bundle-Id"], "com.x")
        XCTAssertTrue(call.headers["X-One-Device-Token"] == nil)   // uzantı token'ı bilmez: sunucu push_id'den bulur
        let e = (call.body["events"] as? [[String: Any]])?.first
        XCTAssertEqual(e?["type"] as? String, "delivered")
        XCTAssertEqual(e?["push_id"] as? String, "kmp_1:7")
        #endif
    }

    func test_uzanti_is_bitince_SUREYI_BEKLEMEDEN_teslim_eder() {
        #if canImport(UserNotifications)
        var cagri = 0
        OnePushNotificationService.process(istek(["one_push_id": "p1"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, timeout: 30) { _ in cagri += 1 }
        bekle(0.15)                                            // emniyet süresi (30 sn) dolmadı
        XCTAssertEqual(cagri, 1)                               // bildirim 30 sn bekletilmez
        #endif
    }

    func test_uzanti_sunucu_CEVAP_VERMESE_de_sure_dolunca_icerigi_teslim_eder() {
        #if canImport(UserNotifications)
        transport.hold = true                                   // sunucu cevap vermiyor
        var cagri = 0
        OnePushNotificationService.process(istek(["one_push_id": "p1"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, timeout: 0.05) { _ in cagri += 1 }
        XCTAssertEqual(cagri, 0)
        bekle(0.15)
        XCTAssertEqual(cagri, 1)                                // bildirim sunucuyu beklerken kaybolmaz
        transport.hold = false; transport.release(); bekle(0.1)  // cevap SONRADAN gelir
        XCTAssertEqual(cagri, 1)                                // ikinci kez teslim edilmez
        #endif
    }

    func test_uzanti_UYGULAMANIN_paketini_bulur_kendi_kimligini_degil() {
        #if canImport(UserNotifications)
        // Uygulama.app/PlugIns/Uzanti.appex yerleşimi (iOS düzeni: Info.plist paketin kökünde)
        let app = dir.appendingPathComponent("Uygulama.app"), ext = app.appendingPathComponent("PlugIns/Uzanti.appex")
        try? FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
        func plist(_ d: [String: Any], _ u: URL) {
            try? PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: u.appendingPathComponent("Info.plist"))
        }
        plist(["CFBundleIdentifier": "com.x.app", "OnePushAppKey": "opk_test"], app)
        plist(["CFBundleIdentifier": "com.x.app.Uzanti"], ext)
        guard let uzanti = Bundle(url: ext) else { XCTAssertTrue(false, "uzantı paketi açılamadı"); return }
        XCTAssertEqual(uzanti.bundleIdentifier, "com.x.app.Uzanti")
        let ev = OnePushNotificationService.hostBundle(of: uzanti)
        XCTAssertEqual(ev.bundleIdentifier, "com.x.app")
        XCTAssertEqual(ev.object(forInfoDictionaryKey: "OnePushAppKey") as? String, "opk_test")
        // Uzantı olmayan pakette kendisi döner
        guard let uyg = Bundle(url: app) else { XCTAssertTrue(false, "uygulama paketi açılamadı"); return }
        XCTAssertEqual(OnePushNotificationService.hostBundle(of: uyg).bundleIdentifier, "com.x.app")
        #endif
    }

    func test_uzanti_gorsel_uzantisi_adresten_yoksa_icerik_turunden() {
        #if canImport(UserNotifications)
        let f = OnePushNotificationService.attachmentExtension
        XCTAssertEqual(f(URL(string: "https://cdn.x/a/b.PNG")!, nil), "png")
        XCTAssertEqual(f(URL(string: "https://cdn.x/gorsel?id=5")!, "image/jpeg"), "jpg")
        XCTAssertEqual(f(URL(string: "https://cdn.x/gorsel.webp")!, "image/png"), "png")   // tanınmayan uzantı: türe bakılır
        XCTAssertTrue(f(URL(string: "https://cdn.x/gorsel")!, "text/html") == nil)          // görsel değil: ek kurulmaz
        XCTAssertTrue(f(URL(string: "https://cdn.x/gorsel")!, nil) == nil)
        #endif
    }

    // MARK: görsel ve ses eki (0.6.0)
    func test_gorsel_BIZIM_alandan_yoksa_FCM_alanindan_okunur() {
        let fcm: [AnyHashable: Any] = ["one_push_id": "p1", "fcm_options": ["image": "https://cdn.x/fcm.png"]]
        XCTAssertEqual(OnePushPayload(userInfo: fcm)?.imageURL?.absoluteString, "https://cdn.x/fcm.png")   // sunucu iOS'a yalnız bunu gönderiyordu
        let ikisi: [AnyHashable: Any] = ["one_push_id": "p1", "one_image": "https://cdn.x/bizim.png", "fcm_options": ["image": "https://cdn.x/fcm.png"]]
        XCTAssertEqual(OnePushPayload(userInfo: ikisi)?.imageURL?.absoluteString, "https://cdn.x/bizim.png")
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1"])?.imageURL == nil)
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1", "fcm_options": "bozuk"])?.imageURL == nil)
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1", "fcm_options": ["baska": "x"]])?.imageURL == nil)
    }

    func test_ses_eki_adresi_okunur_ve_EK_SECIMINDE_gorselden_ONCE_gelir() {
        #if canImport(UserNotifications)
        let sesli = OnePushPayload(userInfo: ["one_push_id": "p1", "one_audio": "https://cdn.x/s.mp3", "one_image": "https://cdn.x/g.png"])!
        XCTAssertEqual(sesli.audioURL?.absoluteString, "https://cdn.x/s.mp3")
        let m = OnePushNotificationService.media(for: sesli)
        XCTAssertEqual(m?.url.absoluteString, "https://cdn.x/s.mp3"); XCTAssertTrue(m?.kind == .audio)
        let gorselli = OnePushPayload(userInfo: ["one_push_id": "p1", "one_image": "https://cdn.x/g.png"])!
        XCTAssertTrue(gorselli.audioURL == nil)
        XCTAssertTrue(OnePushNotificationService.media(for: gorselli)?.kind == .image)
        XCTAssertTrue(OnePushNotificationService.media(for: OnePushPayload(userInfo: ["one_push_id": "p1"])!) == nil)
        #endif
    }

    func test_ses_uzantisi_adresten_yoksa_icerik_turunden_ve_BOYUT_siniri() {
        #if canImport(UserNotifications)
        let f = OnePushNotificationService.audioExtension
        XCTAssertEqual(f(URL(string: "https://cdn.x/a/b.MP3")!, nil), "mp3")
        XCTAssertEqual(f(URL(string: "https://cdn.x/sarki?id=5")!, "audio/mpeg"), "mp3")
        XCTAssertEqual(f(URL(string: "https://cdn.x/sarki")!, "audio/x-m4a"), "m4a")
        XCTAssertEqual(f(URL(string: "https://cdn.x/sarki.ogg")!, "audio/wav"), "wav")       // tanınmayan uzantı: türe bakılır
        XCTAssertEqual(f(URL(string: "https://cdn.x/sarki")!, "audio/x-aiff"), "aiff")
        XCTAssertTrue(f(URL(string: "https://cdn.x/sarki.ogg")!, "audio/ogg") == nil)        // iOS'un çalmadığı tür: ek kurulmaz
        XCTAssertTrue(f(URL(string: "https://cdn.x/sarki")!, "image/png") == nil)
        XCTAssertTrue(f(URL(string: "https://cdn.x/sarki")!, nil) == nil)
        let uz = OnePushNotificationService.fileExtension
        XCTAssertEqual(uz(.audio, URL(string: "https://cdn.x/a.png")!, "audio/mpeg"), "mp3")  // ses ekinde görsel uzantısı sayılmaz
        XCTAssertEqual(uz(.image, URL(string: "https://cdn.x/a.png")!, nil), "png")
        XCTAssertTrue(uz(.image, URL(string: "https://cdn.x/a.mp3")!, nil) == nil)
        let sinir = OnePushNotificationService.audioMaxBytes
        XCTAssertEqual(sinir, 5 * 1024 * 1024)
        XCTAssertTrue(OnePushNotificationService.withinLimit(kind: .audio, bytes: sinir))
        XCTAssertFalse(OnePushNotificationService.withinLimit(kind: .audio, bytes: sinir + 1))
        XCTAssertTrue(OnePushNotificationService.withinLimit(kind: .audio, bytes: nil))       // boyut okunamadı: denenir
        XCTAssertTrue(OnePushNotificationService.withinLimit(kind: .image, bytes: sinir + 1)) // sınır yalnız ses ekinde
        #endif
    }

    #if canImport(UserNotifications)
    /// Geçerli, kısa bir WAV dosyası (8 kHz, tek kanal, 8 bit, sessiz).
    private func wavDosyasi(ornek: Int) -> URL {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + ornek)); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(8000); u32(8000); u16(1); u16(8)
        d.append("data".data(using: .ascii)!); u32(UInt32(ornek)); d.append(Data(repeating: 128, count: ornek))
        let yol = FileManager.default.temporaryDirectory.appendingPathComponent("onepush-test-\(UUID().uuidString).tmp")
        try! d.write(to: yol)
        return yol
    }
    #endif

    func test_uzanti_ses_ekini_INDIRIR_ve_bildirime_EKLER_buyuk_dosyayi_EKLEMEZ() {
        #if canImport(UserNotifications)
        var istenen: [URL] = []
        var gelen: UNNotificationContent?
        let kucuk = wavDosyasi(ornek: 800)
        _ = OnePushNotificationService.process(istek(["one_push_id": "p1", "one_audio": "https://cdn.x/sarki.wav"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { url, done in istenen.append(url); done(kucuk, "audio/wav") }, categories: kategoriler, timeout: 30) { c in gelen = c }
        bekle(0.3)
        XCTAssertEqual(istenen.map { $0.absoluteString }, ["https://cdn.x/sarki.wav"])
        XCTAssertEqual(gelen?.attachments.map { $0.identifier } ?? [], ["one_audio"])
        XCTAssertEqual(gelen?.attachments.first?.url.pathExtension, "wav")
        // Sınırı aşan dosya: ek kurulmaz, geçici dosya silinir, bildirim yine teslim edilir.
        let buyuk = wavDosyasi(ornek: OnePushNotificationService.audioMaxBytes)
        var ikinci: UNNotificationContent?
        let gecici = { (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
            .filter { $0.hasPrefix("onepush-") && $0.hasSuffix(".wav") }.count ?? -1 }
        let once = gecici()
        _ = OnePushNotificationService.process(istek(["one_push_id": "p2", "one_audio": "https://cdn.x/uzun.wav"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(buyuk, "audio/wav") }, categories: kategoriler, timeout: 30) { c in ikinci = c }
        bekle(0.3)
        XCTAssertTrue(ikinci != nil); XCTAssertEqual(ikinci?.attachments.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: buyuk.path))
        XCTAssertEqual(gecici(), once)                         // büyük dosya uzantının geçici dizininde de kalmaz
        // Tanınmayan tür: ek kurulmaz.
        var ucuncu: UNNotificationContent?
        _ = OnePushNotificationService.process(istek(["one_push_id": "p3", "one_audio": "https://cdn.x/sarki"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(self.wavDosyasi(ornek: 80), "text/html") }, categories: kategoriler, timeout: 30) { c in ucuncu = c }
        bekle(0.3)
        XCTAssertEqual(ucuncu?.attachments.count, 0)
        #endif
    }

    // MARK: bildirim sesleri (0.6.0)
    func test_ses_adi_YALNIZ_bizim_onekimizle_ve_dizinsiz_kabul_edilir() {
        for ad in ["onepush_hazir_ding.wav", "onepush_ab12.caf", "onepush_a.aiff", "onepush_a_b_9.aif"] { XCTAssertTrue(OnePushSounds.valid(name: ad)) }
        for ad in ["ding.wav", "uygulamanin_sesi.wav", "xonepush_ab.wav", "onepush_.wav", "onepush_a.mp3", "onepush_A.wav", "onepush_a.b.wav", "onepush_../x.wav", "onepush_a/b.wav",
                   "onepush_a", "", "onepush_" + String(repeating: "a", count: 80) + ".wav"] { XCTAssertFalse(OnePushSounds.valid(name: ad)) }
    }

    func test_ses_listesi_BOZUK_satiri_atlar_alan_yoksa_OKUNAMADI_der() {
        let govde: [String: Any] = ["sounds": [
            ["name": "onepush_hazir_ding.wav", "path": "/static/one_push_sesler/hazir_ding.wav"],
            ["name": "onepush_hazir_ding.wav", "path": "/baska.wav"],                       // aynı ad ikinci kez alınmaz
            ["name": "kotu.wav", "path": "/a.wav"], ["name": "onepush_a.wav", "path": "https://baska.com/a.wav"],
            ["name": "onepush_b.wav", "path": "//baska.com/b.wav"], ["name": "onepush_c.wav"], "bozuk",
            ["name": "onepush_d.wav", "path": "/push/v1/medya/app_1/d.wav"]]]
        XCTAssertEqual(OnePushSounds.parse(govde)?.map { $0.name } ?? [], ["onepush_hazir_ding.wav", "onepush_d.wav"])
        XCTAssertEqual(OnePushSounds.parse(govde)?.first?.path, "/static/one_push_sesler/hazir_ding.wav")
        XCTAssertTrue(OnePushSounds.parse(["ok": true]) == nil)                                 // alan yok: okunamadı
        XCTAssertTrue(OnePushSounds.parse(["sounds": "x"]) == nil)
        XCTAssertEqual(OnePushSounds.parse(["sounds": [Any]()])?.count, 0)                      // boş liste: ses yok
        let cok = (0..<30).map { ["name": "onepush_s\($0).wav", "path": "/s\($0).wav"] }
        XCTAssertEqual(OnePushSounds.parse(["sounds": cok])?.count, OnePushSounds.maxFiles)
    }

    func test_ses_plani_EKSIGI_indirir_YALNIZ_bizim_dosyamizi_siler_ve_adres_AYNI_sunucudadir() {
        let liste = [OnePushSoundFile(name: "onepush_a.wav", path: "/a.wav"), OnePushSoundFile(name: "onepush_b.wav", path: "/b.wav")]
        let p = OnePushSounds.plan(listed: liste, existing: ["onepush_a.wav", "onepush_eski.wav", "uygulamanin_sesi.caf", "ding.wav"])
        XCTAssertEqual(p.download.map { $0.name }, ["onepush_b.wav"])
        XCTAssertEqual(p.delete, ["onepush_eski.wav"])                                           // uygulamanın kendi dosyasına dokunulmaz
        let uc = URL(string: "https://one.adventuredigital.com/push/v1")!
        XCTAssertEqual(OnePushSounds.url(for: "/static/one_push_sesler/hazir_ding.wav", endpoint: uc)?.absoluteString,
                       "https://one.adventuredigital.com/static/one_push_sesler/hazir_ding.wav")
        XCTAssertEqual(OnePushSounds.url(for: "/push/v1/medya/app_1/a.wav", endpoint: URL(string: "http://localhost:5051/push/v1?x=1")!)?.absoluteString,
                       "http://localhost:5051/push/v1/medya/app_1/a.wav")
        XCTAssertTrue(OnePushSounds.url(for: "https://baska.com/a.wav", endpoint: uc) == nil)
        XCTAssertTrue(OnePushSounds.url(for: "//baska.com/a.wav", endpoint: uc) == nil)
    }

    private func sesOrtami(_ c: OnePushClient, bozuk: Set<String> = [], buyuk: Set<String> = []) -> (URL, () -> [String], () -> [String]) {
        let dizin = dir.appendingPathComponent("Sounds")
        c.soundDirectory = dizin
        var istenen: [String] = []
        c.soundDownload = { url, done in
            istenen.append(url.absoluteString)
            if bozuk.contains(url.lastPathComponent) { done(nil); return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("onepush-ses-\(UUID().uuidString).tmp")
            try! Data(repeating: 7, count: buyuk.contains(url.lastPathComponent) ? OnePushSounds.maxBytes + 1 : 64).write(to: tmp)
            done(tmp)
        }
        let dosyalar = { ((try? FileManager.default.contentsOfDirectory(atPath: dizin.path)) ?? []).sorted() }
        return (dizin, dosyalar, { istenen })
    }
    private let sesCevabi: [String: Any] = ["ok": true, "sounds": [
        ["name": "onepush_hazir_ding.wav", "path": "/static/one_push_sesler/hazir_ding.wav"],
        ["name": "onepush_abc.wav", "path": "/push/v1/medya/app_1/abc.wav"]]]

    func test_ses_esitlemesi_EKSIGI_indirir_listeden_cikani_SILER_ve_ARALIK_dolmadan_sormaz() {
        let c = makeClient(); c.setPushToken("t")
        let (dizin, dosyalar, istenen) = sesOrtami(c)
        try! FileManager.default.createDirectory(at: dizin, withIntermediateDirectories: true)
        try! Data([1]).write(to: dizin.appendingPathComponent("onepush_eski.wav"))
        try! Data([1]).write(to: dizin.appendingPathComponent("uygulamanin.caf"))
        transport.replies["sounds"] = sesCevabi
        var sonuc: ([String], [String])?
        c.syncSounds { a, b in sonuc = (a, b) }
        bekle(0.2)
        XCTAssertEqual(sonuc?.0 ?? [], ["onepush_abc.wav", "onepush_hazir_ding.wav"]); XCTAssertEqual(sonuc?.1 ?? [], ["onepush_eski.wav"])
        XCTAssertEqual(dosyalar(), ["onepush_abc.wav", "onepush_hazir_ding.wav", "uygulamanin.caf"])
        XCTAssertEqual(istenen().sorted(), ["https://one.adventuredigital.com/push/v1/medya/app_1/abc.wav",
                                           "https://one.adventuredigital.com/static/one_push_sesler/hazir_ding.wav"])
        let cagri = transport.calls.last { $0.path == "sounds" }
        XCTAssertEqual(cagri?.method, "GET"); XCTAssertEqual(cagri?.headers["X-One-App-Key"], "app_abc")
        let once = transport.calls.filter { $0.path == "sounds" }.count
        c.syncSounds(); bekle(0.05)
        XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, once)              // aralık dolmadı: sorulmaz
        clock = clock.addingTimeInterval(OnePushSounds.syncInterval + 1)
        c.syncSounds(); bekle(0.1)
        XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, once + 1)
        XCTAssertEqual(istenen().count, 2)                                                       // dosyalar yerinde: yeniden indirilmez
        c.syncSounds(force: true); bekle(0.05)
        XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, once + 2)
        let yeniden = makeClient()                                                               // damga diske yazılır
        yeniden.soundDirectory = dizin; yeniden.syncSounds(); bekle(0.05)
        XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, once + 2)
    }

    func test_ses_listesi_ALINAMAZSA_dosyalara_DOKUNULMAZ_ve_sonraki_acilista_YENIDEN_denenir() {
        let c = makeClient(); c.setPushToken("t")
        let (dizin, dosyalar, _) = sesOrtami(c)
        try! FileManager.default.createDirectory(at: dizin, withIntermediateDirectories: true)
        try! Data([1]).write(to: dizin.appendingPathComponent("onepush_eski.wav"))
        transport.failNext = 1
        c.syncSounds(); bekle(0.1)
        XCTAssertEqual(dosyalar(), ["onepush_eski.wav"])                                         // sunucu hata verdi: silme yok
        c.syncSounds(); bekle(0.1)                                                               // alan taşımayan cevap: okunamadı
        XCTAssertEqual(dosyalar(), ["onepush_eski.wav"])
        XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, 2)                  // damga vurulmadı: yeniden soruldu
        transport.replies["sounds"] = ["sounds": [Any]()]
        c.syncSounds(); bekle(0.1)
        XCTAssertEqual(dosyalar(), [])                                                           // boş liste: bizim dosyamız silinir
    }

    func test_ses_indirilemezse_ya_da_BUYUKSE_yazilmaz_ve_DAMGA_vurulmaz() {
        let c = makeClient(); c.setPushToken("t")
        let (_, dosyalar, _) = sesOrtami(c, bozuk: ["hazir_ding.wav"], buyuk: ["abc.wav"])
        transport.replies["sounds"] = sesCevabi
        var sonuc: ([String], [String])?
        c.syncSounds { a, b in sonuc = (a, b) }
        bekle(0.2)
        XCTAssertEqual(sonuc?.0 ?? ["x"], []); XCTAssertEqual(dosyalar(), [])
        c.syncSounds(); bekle(0.1)
        XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, 2)                  // eksik kaldı: aralığı beklemeden yeniden sorulur
    }

    func test_ses_esitlemesi_ONAY_kapaliyken_SORMAZ() {
        let c = makeClient(consent: false)
        _ = sesOrtami(c)
        var cagrildi = false
        c.syncSounds(force: true) { _, _ in cagrildi = true }
        bekle(0.05)
        XCTAssertTrue(cagrildi); XCTAssertEqual(transport.calls.filter { $0.path == "sounds" }.count, 0)
    }

    // MARK: aksiyon düğmeleri (0.2.0)
    static let dugmeler = #"[{"id":"d1","baslik":"Dinle","hedef":"app://cal?a=1"},{"id":"d2","baslik":"Sonra"}]"#

    func test_payload_dugmeleri_okur_bozuk_alan_DUGMESIZ_kampanya_kimligi_iki_addan() {
        let p = OnePushPayload(userInfo: ["one_push_id": "p1", "one_dugmeler": OnePushTests.dugmeler, "one_kampanya": "kmp_1"])!
        XCTAssertEqual(p.buttons, [OnePushButton(id: "d1", title: "Dinle", link: URL(string: "app://cal?a=1")),
                                   OnePushButton(id: "d2", title: "Sonra", link: nil)])
        XCTAssertEqual(p.campaignId, "kmp_1")                    // sunucunun gönderdiği ad
        XCTAssertEqual(OnePushPayload(userInfo: ["one_push_id": "p1", "one_kampanya_id": "eski"])!.campaignId, "eski")
        XCTAssertEqual(OnePushPayload(userInfo: ["one_push_id": "p1", "one_kampanya": "yeni", "one_kampanya_id": "eski"])!.campaignId, "yeni")
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1"])!.buttons.isEmpty)
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1", "one_dugmeler": "bozuk{"])!.buttons.isEmpty)
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1", "one_dugmeler": #"{"id":"d1"}"#])!.buttons.isEmpty)
        let yarim = OnePushPayload(userInfo: ["one_push_id": "p1", "one_dugmeler": #"[{"id":"d1"},{"baslik":"x"},{"id":"","baslik":"y"},{"id":"d3","baslik":""},{"id":"d2","baslik":"Tamam"}]"#])!
        XCTAssertEqual(yarim.buttons.map { $0.id }, ["d2"])      // kimliği ya da başlığı olmayan satır atlanır
    }

    func test_dugmenin_baglantisi_yoksa_BILDIRIMIN_baglantisi_gecerli() {
        let p = OnePushPayload(userInfo: ["one_push_id": "p1", "one_dugmeler": OnePushTests.dugmeler, "one_deeplink": "app://ana"])!
        XCTAssertEqual(p.link(forButton: "d1"), URL(string: "app://cal?a=1"))
        XCTAssertEqual(p.link(forButton: "d2"), URL(string: "app://ana"))
        XCTAssertEqual(p.link(forButton: nil), URL(string: "app://ana"))
        XCTAssertEqual(p.link(forButton: "d9"), URL(string: "app://ana"))
        XCTAssertTrue(OnePushPayload(userInfo: ["one_push_id": "p1", "one_dugmeler": OnePushTests.dugmeler])!.link(forButton: "d2") == nil)
    }

    func test_aksiyon_kimligi_yalniz_BIZIM_dugmemizde_ve_imza_her_surecte_ayni() {
        XCTAssertEqual(OnePushActions.buttonId(actionIdentifier: "one_dugme.d1"), "d1")
        XCTAssertEqual(OnePushActions.buttonId(actionIdentifier: OnePushActions.actionIdentifier("d3")), "d3")
        XCTAssertTrue(OnePushActions.buttonId(actionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier") == nil)
        XCTAssertTrue(OnePushActions.buttonId(actionIdentifier: "one_dugme.") == nil)
        XCTAssertTrue(OnePushActions.buttonId(actionIdentifier: "__onesignal__d1") == nil)
        XCTAssertTrue(OnePushActions.buttonId(actionIdentifier: nil) == nil)
        let a = [OnePushButton(id: "d1", title: "Dinle", link: nil), OnePushButton(id: "d2", title: "Sonra", link: nil)]
        XCTAssertEqual(OnePushActions.signature(a), "248b3316678e5189")            // sabit: süreçten sürece değişmez
        XCTAssertEqual(OnePushActions.signature(a), OnePushActions.signature(OnePushButton.parse(OnePushTests.dugmeler)))   // bağlantı imzaya girmez
        XCTAssertTrue(OnePushActions.signature(a) != OnePushActions.signature(a.reversed()))
        XCTAssertTrue(OnePushActions.signature(a) != OnePushActions.signature([a[0]]))
        XCTAssertTrue(OnePushActions.signature(a) != OnePushActions.signature([a[0], OnePushButton(id: "d2", title: "Later", link: nil)]))
    }

    func test_kategori_plani_MEVCUTLARI_korur_ayni_dugmede_YAZMAZ_en_eskiyi_dusurur() {
        #if canImport(UserNotifications)
        let kat = { (id: String) in UNNotificationCategory(identifier: id, actions: [], intentIdentifiers: [], options: []) }
        let dugme = OnePushButton.parse(OnePushTests.dugmeler)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let ilk = OnePushActions.plan(existing: [kat("UYGULAMA"), kat("__onesignal__dyn")], buttons: dugme, now: t)
        XCTAssertEqual(ilk.identifier, "one_push.248b3316678e5189.1800000000")
        XCTAssertEqual(Set(ilk.categories!.map { $0.identifier }), ["UYGULAMA", "__onesignal__dyn", "one_push.248b3316678e5189.1800000000"])
        let yeni = ilk.categories!.first { $0.identifier == ilk.identifier }!
        XCTAssertEqual(yeni.actions.map { $0.identifier }, ["one_dugme.d1", "one_dugme.d2"])
        XCTAssertEqual(yeni.actions.map { $0.title }, ["Dinle", "Sonra"])
        XCTAssertTrue(yeni.actions.allSatisfy { $0.options.contains(.foreground) })   // düğme uygulamayı açar
        // aynı düğmeler yeniden gelirse kayıtlı kategori kullanılır, küme yazılmaz
        let ikinci = OnePushActions.plan(existing: ilk.categories!, buttons: dugme, now: t.addingTimeInterval(500))
        XCTAssertEqual(ikinci.identifier, ilk.identifier)
        XCTAssertTrue(ikinci.categories == nil)
        // sınır: bizim en eski kategorimiz düşer; başkasınınkine dokunulmaz
        var dolu: Set<UNNotificationCategory> = [kat("UYGULAMA")]
        // Yaş kimlikteki ZAMANDAN okunur, addan değil: en eski zaman alfabetik olarak en SONDAKİ kimliktedir.
        let son = OnePushActions.categoryLimit - 1
        for i in 0...son { dolu.insert(kat("one_push.x\(i).\(5000 - i)")) }
        let tasan = OnePushActions.plan(existing: dolu, buttons: dugme, now: t)
        let adlar = Set(tasan.categories!.map { $0.identifier })
        XCTAssertEqual(adlar.filter { $0.hasPrefix("one_push.") }.count, OnePushActions.categoryLimit)
        XCTAssertFalse(adlar.contains("one_push.x\(son).\(5000 - son)"))   // en eski
        XCTAssertTrue(adlar.contains("one_push.x\(son - 1).\(5000 - son + 1)"))
        XCTAssertTrue(adlar.contains("one_push.x0.5000"))
        XCTAssertTrue(adlar.contains("UYGULAMA") && adlar.contains(tasan.identifier))
        // sınırın bir altında hiçbiri düşmez
        dolu.remove(kat("one_push.x0.5000"))
        XCTAssertEqual(OnePushActions.plan(existing: dolu, buttons: dugme, now: t).categories!.count, OnePushActions.categoryLimit + 1)
        #endif
    }

    func test_uzanti_dugmeleri_kategoriye_yazar_YENIDEN_OKUR_sonra_icerigi_teslim_eder() {
        #if canImport(UserNotifications)
        kategoriler.current = [UNNotificationCategory(identifier: "UYGULAMA", actions: [], intentIdentifiers: [], options: [])]
        var gelen: UNNotificationContent?
        var cagri = 0
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        OnePushNotificationService.process(istek(["one_push_id": "kmp_1:7", "one_dugmeler": OnePushTests.dugmeler]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, now: { t }, timeout: 30) { c in gelen = c; cagri += 1 }
        bekle(0.15)
        XCTAssertEqual(cagri, 1)
        XCTAssertEqual(kategoriler.calls, ["load", "save", "load"])
        XCTAssertEqual(gelen?.categoryIdentifier, "one_push.248b3316678e5189.1800000000")
        XCTAssertEqual(Set(kategoriler.current.map { $0.identifier }), ["UYGULAMA", "one_push.248b3316678e5189.1800000000"])
        // aynı düğmelerle ikinci bildirim: kayıtlı kategori kullanılır, yazma yok
        kategoriler.calls = []
        var ikinci: UNNotificationContent?
        OnePushNotificationService.process(istek(["one_push_id": "kmp_1:8", "one_dugmeler": OnePushTests.dugmeler]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, now: { t.addingTimeInterval(60) }, timeout: 30) { c in ikinci = c }
        bekle(0.15)
        XCTAssertEqual(kategoriler.calls, ["load"])
        XCTAssertEqual(ikinci?.categoryIdentifier, "one_push.248b3316678e5189.1800000000")
        #endif
    }

    func test_uzanti_DUGMESIZ_bildirimde_kategoriye_dokunmaz() {
        #if canImport(UserNotifications)
        var gelen: UNNotificationContent?
        OnePushNotificationService.process(istek(["one_push_id": "kmp_1:7"]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, timeout: 30) { c in gelen = c }
        bekle(0.15)
        XCTAssertTrue(kategoriler.calls.isEmpty)
        XCTAssertEqual(gelen?.categoryIdentifier, "")
        #endif
    }

    func test_uzanti_kategori_deposu_CEVAP_VERMEZSE_sure_dolunca_dugmesiz_teslim_eder() {
        #if canImport(UserNotifications)
        kategoriler.hold = true
        var gelen: UNNotificationContent?
        var cagri = 0
        OnePushNotificationService.process(istek(["one_push_id": "kmp_1:7", "one_dugmeler": OnePushTests.dugmeler]), appKey: "app_abc", bundleId: "com.x",
            transport: transport, download: { _, done in done(nil, nil) }, categories: kategoriler, timeout: 0.05) { c in gelen = c; cagri += 1 }
        bekle(0.2)
        XCTAssertEqual(cagri, 1)                                // bildirim yine gösterilir
        XCTAssertEqual(gelen?.categoryIdentifier, "")
        XCTAssertEqual(kategoriler.calls, ["load"])
        #endif
    }

    func test_acilis_dokunulan_dugmeyi_action_olarak_bildirir_baska_kimligi_YAZMAZ() {
        let c = makeClient(); c.setPushToken("t")
        var logged: [String: String] = [:]
        c.analyticsLogger = { logged = $1 }
        let info: [AnyHashable: Any] = ["one_push_id": "p1", "one_kampanya": "k7", "one_dugmeler": OnePushTests.dugmeler]
        let sonOlay = { () -> [String: Any] in (self.transport.calls.last!.body["events"] as! [[String: Any]]).last! }
        c.handle(info, opened: true, action: "d2")
        XCTAssertEqual(sonOlay()["type"] as? String, "opened")
        XCTAssertEqual(sonOlay()["action"] as? String, "d2")
        XCTAssertEqual(logged, ["push_id": "p1", "kampanya_id": "k7", "dugme": "d2"])
        c.handle(info, opened: true, action: "d9")              // bildirimin taşımadığı kimlik
        XCTAssertTrue(sonOlay()["action"] == nil)
        XCTAssertEqual(sonOlay()["type"] as? String, "opened")
        XCTAssertEqual(logged, ["push_id": "p1", "kampanya_id": "k7"])
        c.handle(info, opened: true)                            // gövdeye dokunuldu
        XCTAssertTrue(sonOlay()["action"] == nil)
        c.handle(info, opened: false, action: "d1")             // alındı olayı düğme taşımaz
        XCTAssertEqual(sonOlay()["type"] as? String, "delivered")
        XCTAssertTrue(sonOlay()["action"] == nil)
        // 0.1.x'in diske yazdığı olay (action alanı yok) okunur
        let eski = #"[{"type":"opened","push_id":"p0","ts":"2026-11-30T10:00:00Z","environment":"test"}]"#.data(using: .utf8)!
        let olaylar = try? JSONDecoder.onePush.decode([PushEvent].self, from: eski)
        XCTAssertEqual(olaylar?.count, 1)
        XCTAssertTrue(olaylar?.first?.action == nil)
    }

    // MARK: ekranlar ve bağlantı (0.3.0)
    static let ekranlar = [OnePushScreen(key: "home", title: "Ana sayfa", link: "app://home"),
                           OnePushScreen(key: "product", title: "Ürün", link: "app://urun/{deger}"),
                           OnePushScreen(key: "campaign", title: "Kampanya", link: "https://s.com/k/{deger}/detay?x=1")]

    func test_ekranlar_kayitla_gider_BOS_liste_alani_YAZMAZ_liste_degisince_yeniden_kayit() {
        var c = makeClient()
        c.setPushToken("t1")
        XCTAssertTrue(transport.calls.last?.body["screens"] == nil)          // bildirmeyen uygulama paneldeki listeyi değiştirmez
        XCTAssertEqual(transport.calls.last?.body["sdk_version"] as? String, "0.6.0")
        c = makeClient(screens: OnePushTests.ekranlar)                       // uygulama güncellendi: ekran bildiriyor
        c.flush()
        XCTAssertEqual(transport.paths(), ["POST register", "POST register"])
        let giden = transport.calls.last?.body["screens"] as? [[String: String]]
        XCTAssertEqual(giden?.count, 3)
        XCTAssertEqual(giden?[1], ["key": "product", "title": "Ürün", "link": "app://urun/{deger}"])
        XCTAssertEqual(transport.calls.last?.body["app_version"] as? String, "1.2 (34)")
        makeClient(screens: OnePushTests.ekranlar).flush()                   // aynı liste: yeniden gitmez
        XCTAssertEqual(transport.calls.count, 2)
        makeClient(screens: Array(OnePushTests.ekranlar.prefix(2))).flush()  // liste değişti
        XCTAssertEqual(transport.calls.count, 3)
        XCTAssertEqual((transport.calls.last?.body["screens"] as? [[String: String]])?.count, 2)
    }

    func test_ekran_eslesmesi_degeri_ayiklar_GUVENSIZ_degeri_ve_baska_adresi_ESLESTIRMEZ() {
        let urun = OnePushTests.ekranlar[1], ana = OnePushTests.ekranlar[0], kamp = OnePushTests.ekranlar[2]
        XCTAssertEqual(ana.value(for: "app://home"), "")
        XCTAssertTrue(ana.value(for: "app://home/") == nil)
        XCTAssertTrue(ana.value(for: "APP://home") == nil)
        XCTAssertEqual(urun.value(for: "app://urun/123"), "123")
        XCTAssertEqual(urun.value(for: "app://urun/a.b-c_d~9"), "a.b-c_d~9")
        XCTAssertEqual(urun.value(for: "app://urun/" + String(repeating: "x", count: 120))?.count, 120)
        for kotu in ["app://urun/", "app://urun/" + String(repeating: "x", count: 121), "app://urun/1?x=1", "app://urun/1/2",
                     "app://urun/1&a=b", "app://urun/1 2", "app://urun/ş", "app://urun/{deger}", "app://baska/1", "xyz://urun/123", ""] {
            XCTAssertTrue(urun.value(for: kotu) == nil, kotu)
        }
        XCTAssertEqual(kamp.value(for: "https://s.com/k/yaz/detay?x=1"), "yaz")
        XCTAssertTrue(kamp.value(for: "https://s.com/k/yaz/detay") == nil)
        XCTAssertTrue(kamp.value(for: "https://s.com/k//detay?x=1") == nil)
        // yer tutucunun iki yanı üst üste binemez; adresin sonu da ekranın sonuyla aynı olmalı
        let ust = OnePushScreen(key: "u", title: "Ü", link: "app://ab{deger}b")
        XCTAssertTrue(ust.value(for: "app://ab") == nil)
        XCTAssertTrue(ust.value(for: "app://abb") == nil)
        XCTAssertTrue(ust.value(for: "app://abxc") == nil)
        XCTAssertEqual(ust.value(for: "app://abxb"), "x")
    }

    func test_izleme_alanlari_AYIKLANIR_oteki_sorgu_ve_kare_KORUNUR() {
        let iz = "adjust_t=abc123&adjust_campaign=Yaz%20%28kmp_1%29&adjust_adgroup=tr%2FB&adjust_creative=d2"
        XCTAssertEqual(OnePushLinks.stripTracking("app://home?" + iz), "app://home")
        XCTAssertEqual(OnePushLinks.stripTracking("app://urun/1?renk=mavi&" + iz + "#ust"), "app://urun/1?renk=mavi#ust")
        XCTAssertEqual(OnePushLinks.stripTracking("https://s.com/k/yaz/detay?x=1&" + iz), "https://s.com/k/yaz/detay?x=1")
        XCTAssertEqual(OnePushLinks.stripTracking("app://home"), "app://home")
        XCTAssertEqual(OnePushLinks.stripTracking("app://home#adjust_t=1"), "app://home#adjust_t=1")
        XCTAssertEqual(OnePushLinks.stripTracking("app://home?xadjust_t=1&deger=adjust_t"), "app://home?xadjust_t=1&deger=adjust_t")
    }

    func test_baglanti_kancasi_dokunulan_yerin_EKRANINI_degerini_ve_TAM_baglantiyi_verir() {
        let c = makeClient(screens: OnePushTests.ekranlar)
        c.setPushToken("t1")
        var gelen: [OnePushLink] = []
        c.onLink = { gelen.append($0) }
        let iz = "adjust_t=abc123&adjust_campaign=K%20%28k1%29&adjust_adgroup=tr&adjust_creative="
        let dugmeler = #"[{"id":"d1","baslik":"Ürün","hedef":"app://urun/42?"# + iz + #"d1"},{"id":"d2","baslik":"Sonra"},{"id":"d3","baslik":"Dışarı","hedef":"https://baska.com/x"}]"#
        let info: [AnyHashable: Any] = ["one_push_id": "p1", "one_deeplink": "app://home?" + iz + "govde", "one_dugmeler": dugmeler]
        c.handle(info, opened: false)                                        // alındı: yönlendirme yok
        XCTAssertEqual(gelen.count, 0)
        c.handle(info, opened: true, action: "d1")
        XCTAssertEqual(gelen.last?.screen?.key, "product")
        XCTAssertEqual(gelen.last?.value, "42")
        XCTAssertEqual(gelen.last?.buttonId, "d1")
        XCTAssertEqual(gelen.last?.url.absoluteString, "app://urun/42?" + iz + "d1")   // atıf SDK'sına giden tam bağlantı
        c.handle(info, opened: true)                                         // gövde
        XCTAssertEqual(gelen.last?.screen?.key, "home")
        XCTAssertTrue(gelen.last?.value == nil)
        XCTAssertTrue(gelen.last?.buttonId == nil)
        c.handle(info, opened: true, action: "d2")                           // bağlantısız düğme: bildirimin bağlantısı
        XCTAssertEqual(gelen.last?.screen?.key, "home")
        XCTAssertEqual(gelen.last?.buttonId, "d2")
        c.handle(info, opened: true, action: "d3")                           // bildirilmemiş adres: ekran yok, bağlantı yine verilir
        XCTAssertTrue(gelen.last?.screen == nil)
        XCTAssertEqual(gelen.last?.buttonId, "d3")
        XCTAssertEqual(gelen.last?.url.absoluteString, "https://baska.com/x")
        c.handle(info, opened: true, action: "yabanci")                      // tanınmayan kimlik gövde sayılır
        XCTAssertTrue(gelen.last?.buttonId == nil)
        XCTAssertEqual(gelen.count, 5)
        XCTAssertEqual(c.link(for: info, action: "d1")?.value, "42")         // kancasız okuma aynı sonucu verir
        XCTAssertTrue(c.link(for: info, action: "yabanci")?.buttonId == nil)   // tanınmayan kimlik düğme sayılmaz
        XCTAssertEqual(c.link(for: info, action: "yabanci")?.screen?.key, "home")
        XCTAssertTrue(c.link(for: ["x": "y"]) == nil)
    }

    func test_baglanti_kancasi_BAGLANTISIZ_bildirimde_cagrilmaz_ONAY_KAPALIYKEN_de_cagrilir() {
        var c = makeClient(screens: OnePushTests.ekranlar)
        c.setPushToken("t1")
        var sayac = 0
        c.onLink = { _ in sayac += 1 }
        XCTAssertTrue(c.handle(["one_push_id": "p1"], opened: true))
        XCTAssertEqual(sayac, 0)
        XCTAssertFalse(c.handle(["baska": "x", "one_deeplink": "app://home"], opened: true))   // bizim değil
        XCTAssertEqual(sayac, 0)
        XCTAssertTrue(c.link(for: ["one_push_id": "p1"]) == nil)
        c = makeClient(consent: false, screens: OnePushTests.ekranlar)
        var kapali: [OnePushLink] = []
        c.onLink = { kapali.append($0) }
        let once = transport.calls.count
        XCTAssertTrue(c.handle(["one_push_id": "p2", "one_deeplink": "app://urun/7"], opened: true))
        XCTAssertEqual(kapali.first?.value, "7")                              // yönlendirme bir ölçüm değildir
        XCTAssertEqual(transport.calls.count, once)                          // olay gitmez
    }

    /// Liste ELLE tutuluyor (XCTest keşfi yok). Listeye yazılmayan test sessizce hiç koşmaz
    /// (27 Kas 2026: dört yeni test yazıldı, koşucu "14 geçti" dedi). Bu test kaynaktaki
    /// test sayısını listeyle karşılaştırır.
    // MARK: uygulama açılışı (0.4.0)
    func olaylar(_ i: Int? = nil) -> [[String: Any]] {
        let c = i.map { transport.calls[$0] } ?? transport.calls.last!
        return (c.body["events"] as? [[String: Any]]) ?? []
    }

    func test_acilis_olayi_ALANSIZ_gider_ve_bir_bildirime_BAGLANMAZ() {
        let c = makeClient(); c.setPushToken("t")
        c.handle(["one_push_id": "p1"], opened: true)                // dönüşüm penceresi açık: track olsa p1'e bağlanırdı
        let once = transport.calls.count
        c.appOpened()
        XCTAssertEqual(transport.calls.count, once + 1)
        let e = olaylar()
        XCTAssertEqual(e.count, 1)
        XCTAssertEqual(e[0]["type"] as? String, "track"); XCTAssertEqual(e[0]["event_name"] as? String, "one_app_open")
        XCTAssertEqual(onePushAppOpenEvent, "one_app_open")
        XCTAssertNil(e[0]["push_id"]); XCTAssertNil(e[0]["params"])
        XCTAssertEqual(transport.calls.last?.headers["X-One-Device-Token"], "t")
        XCTAssertEqual(transport.calls.filter { $0.path == "register" }.count, 1)   // açılış yeniden kayıt doğurmaz
    }

    func test_acilis_olayi_ARALIK_dolmadan_yinelenmez_dolunca_gider_yeniden_baslatmada_HATIRLANIR() {
        let c = makeClient(); c.setPushToken("t")
        c.appOpened()
        let ilk = transport.calls.count
        c.appOpened()
        clock = clock.addingTimeInterval(6 * 3600 - 1); c.appOpened()
        XCTAssertEqual(transport.calls.count, ilk)                   // aralık dolmadı
        let yeniden = makeClient()                                   // uygulama kapanıp açıldı: an diskten okunur
        yeniden.appOpened()
        XCTAssertEqual(transport.calls.count, ilk)
        clock = clock.addingTimeInterval(1); yeniden.appOpened()
        XCTAssertEqual(transport.calls.count, ilk + 1)
        XCTAssertEqual(olaylar()[0]["event_name"] as? String, "one_app_open")
        yeniden.appOpened()
        XCTAssertEqual(transport.calls.count, ilk + 1)               // yeni an yazıldı
    }

    func test_acilis_olayi_TOKEN_gelmeden_GITMEZ_gelince_KAYITTAN_SONRA_bir_kez_gider() {
        let c = makeClient()
        c.appOpened()
        XCTAssertTrue(transport.calls.isEmpty); XCTAssertEqual(c.queue.count, 0)
        XCTAssertNil(c.snapshot.lastAppOpenAt)                       // gönderilmeyen açılış "gönderildi" yazılmaz
        c.setPushToken("t")
        XCTAssertEqual(transport.paths(), ["POST register", "POST event"])
        XCTAssertEqual(olaylar()[0]["event_name"] as? String, "one_app_open")
        clock = clock.addingTimeInterval(7 * 3600)
        c.setPushToken("t2")                                         // bekleyen açılış bir kez kullanılır: arka plandaki
        XCTAssertEqual(transport.calls.filter { $0.path == "event" }.count, 1)   // token yenilemesi "açtı" sayılmaz
    }

    func test_bekleyen_acilis_YENIDEN_BASLATMADA_kaybolmaz_token_gelince_bir_kez_gider() {
        let c = makeClient()
        c.appOpened()                                                // token yok: beklemeye alınır
        XCTAssertEqual(c.snapshot.appOpenPending, true)
        XCTAssertTrue(transport.calls.isEmpty)
        c.setConsent(true)                                           // onayı yeniden bildirmek beklemeyi düşürmez
        XCTAssertEqual(c.snapshot.appOpenPending, true)
        let yeniden = makeClient()                                   // uygulama kapandı; sonraki oturumda açılış çağrısı yok (arka plan)
        XCTAssertEqual(yeniden.snapshot.appOpenPending, true)
        yeniden.setPushToken("t")
        XCTAssertEqual(transport.paths(), ["POST register", "POST event"])
        XCTAssertEqual(olaylar()[0]["event_name"] as? String, "one_app_open")
        XCTAssertNil(yeniden.snapshot.appOpenPending)
        let ucuncu = makeClient()                                    // gönderilen bekleme diskte kalmaz
        XCTAssertNil(ucuncu.snapshot.appOpenPending)
        clock = clock.addingTimeInterval(7 * 3600)
        ucuncu.setPushToken("t2")
        XCTAssertEqual(transport.calls.filter { $0.path == "event" }.count, 1)
    }

    func test_bekleyen_acilis_ONAY_KAPANINCA_duser_sonradan_bildirilmez() {
        let c = makeClient()
        c.appOpened()
        XCTAssertEqual(c.snapshot.appOpenPending, true)
        c.setConsent(false)
        XCTAssertNil(c.snapshot.appOpenPending)
        let yeniden = makeClient()                                   // düşen bekleme diske de yazıldı
        XCTAssertNil(yeniden.snapshot.appOpenPending)
        yeniden.setConsent(true)
        yeniden.setPushToken("t")
        XCTAssertEqual(transport.calls.filter { $0.path == "event" }.count, 0)
    }

    func test_acilis_olayi_ONAY_ya_da_AYAR_KAPALIYKEN_gitmez_ve_BEKLEMEYE_alinmaz() {
        let kapali = makeClient(autoAppOpen: false)
        kapali.appOpened()                                           // token yok + ayar kapalı: beklemeye alınmaz
        kapali.setPushToken("t"); kapali.appOpened()
        XCTAssertEqual(transport.paths(), ["POST register"])
        setUp()
        let c = makeClient(); c.setPushToken("t"); c.setConsent(false)
        let once = transport.calls.count
        c.appOpened()
        XCTAssertEqual(transport.calls.count, once); XCTAssertEqual(c.queue.count, 0)
        XCTAssertNil(c.snapshot.lastAppOpenAt)
        c.setConsent(true); c.appOpened()                            // onay açılınca sıradaki açılış gider
        XCTAssertEqual(olaylar()[0]["event_name"] as? String, "one_app_open")
    }

    func test_saat_GERI_alinirsa_acilis_olayi_yine_gider() {
        let c = makeClient(); c.setPushToken("t")
        c.appOpened()
        let ilk = transport.calls.count
        clock = clock.addingTimeInterval(-86_400); c.appOpened()
        XCTAssertEqual(transport.calls.count, ilk + 1)
    }

    func test_LISTEDE_olmayan_test_YOK() {
        guard let kaynak = try? String(contentsOfFile: #filePath, encoding: .utf8) else {
            XCTAssertTrue(false, "kaynak okunamadı"); return
        }
        let tanim = kaynak.components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("func test_") }.count
        XCTAssertEqual(tanim, OnePushTests.all.count)
    }

    static let all: [(String, (OnePushTests) -> () -> Void)] = [
        ("test_payload_isareti_ve_aps_alert_yedegi", OnePushTests.test_payload_isareti_ve_aps_alert_yedegi),
        ("test_ortam_tespiti_debug_testflight_store", OnePushTests.test_ortam_tespiti_debug_testflight_store),
        ("test_kuyruk_diske_yazar_ve_yeniden_acilinca_okur", OnePushTests.test_kuyruk_diske_yazar_ve_yeniden_acilinca_okur),
        ("test_token_gelmeden_kayit_gitmez_gelince_basliklarla_gider", OnePushTests.test_token_gelmeden_kayit_gitmez_gelince_basliklarla_gider),
        ("test_ozellik_ve_etiket_degisince_yeniden_kayit_ayni_deger_gondermez", OnePushTests.test_ozellik_ve_etiket_degisince_yeniden_kayit_ayni_deger_gondermez),
        ("test_kayit_dusunce_bekler_sonraki_flush_yeniden_dener", OnePushTests.test_kayit_dusunce_bekler_sonraki_flush_yeniden_dener),
        ("test_bizim_olmayan_payload_DOKUNULMAZ_false_doner", OnePushTests.test_bizim_olmayan_payload_DOKUNULMAZ_false_doner),
        ("test_alindi_olayi_kutuya_ve_sunucuya_gider", OnePushTests.test_alindi_olayi_kutuya_ve_sunucuya_gider),
        ("test_acilis_GA4_koprusunu_cagirir_ve_kutuyu_okundu_yapar", OnePushTests.test_acilis_GA4_koprusunu_cagirir_ve_kutuyu_okundu_yapar),
        ("test_track_pencere_icinde_push_a_baglanir_disinda_baglanmaz", OnePushTests.test_track_pencere_icinde_push_a_baglanir_disinda_baglanmaz),
        ("test_onay_kapaninca_kayit_SILINIR_olay_gitmez_acilinca_yeniden_kayit", OnePushTests.test_onay_kapaninca_kayit_SILINIR_olay_gitmez_acilinca_yeniden_kayit),
        ("test_gonderim_dusunce_olaylar_kuyrukta_KALIR_sonra_bosalir", OnePushTests.test_gonderim_dusunce_olaylar_kuyrukta_KALIR_sonra_bosalir),
        ("test_durum_diske_yazilir_yeniden_acilinca_token_ve_kullanici_durur", OnePushTests.test_durum_diske_yazilir_yeniden_acilinca_token_ve_kullanici_durur),
        ("test_facade_start_olmadan_cokmez", OnePushTests.test_facade_start_olmadan_cokmez),
        ("test_kayit_UCUSTAYKEN_gelen_degisiklik_KAYBOLMAZ", OnePushTests.test_kayit_UCUSTAYKEN_gelen_degisiklik_KAYBOLMAZ),
        ("test_token_degisince_ESKI_token_bildirilir_onaydan_sonra_bildirilmez", OnePushTests.test_token_degisince_ESKI_token_bildirilir_onaydan_sonra_bildirilmez),
        ("test_token_degisimi_ONAYLANMADAN_yine_degisirse_sunucunun_BILDIGI_token_bildirilir", OnePushTests.test_token_degisimi_ONAYLANMADAN_yine_degisirse_sunucunun_BILDIGI_token_bildirilir),
        ("test_eski_token_yeniden_acilista_UNUTULMAZ", OnePushTests.test_eski_token_yeniden_acilista_UNUTULMAZ),
        ("test_token_ESKISINE_donerse_kendini_eski_token_diye_bildirmez", OnePushTests.test_token_ESKISINE_donerse_kendini_eski_token_diye_bildirmez),
        ("test_LISTEDE_olmayan_test_YOK", OnePushTests.test_LISTEDE_olmayan_test_YOK),
        ("test_token_AYNIYKEN_surum_ya_da_dil_degisirse_YENIDEN_kayit_gider_degismezse_GITMEZ", OnePushTests.test_token_AYNIYKEN_surum_ya_da_dil_degisirse_YENIDEN_kayit_gider_degismezse_GITMEZ),
        ("test_cihaz_bilgisi_degisimi_sunucuya_ULASMADIYSA_sonraki_acilista_yeniden_denenir", OnePushTests.test_cihaz_bilgisi_degisimi_sunucuya_ULASMADIYSA_sonraki_acilista_yeniden_denenir),
        ("test_ONAY_KAPALIYKEN_cihaz_bilgisi_degisse_de_kayit_GITMEZ", OnePushTests.test_ONAY_KAPALIYKEN_cihaz_bilgisi_degisse_de_kayit_GITMEZ),
        ("test_token_degisimi_onaylaninca_IKINCI_kayit_URETMEZ", OnePushTests.test_token_degisimi_onaylaninca_IKINCI_kayit_URETMEZ),
        ("test_uzanti_bizim_olmayan_bildirime_DOKUNMAZ", OnePushTests.test_uzanti_bizim_olmayan_bildirime_DOKUNMAZ),
        ("test_uzanti_UYGULAMANIN_paketini_bulur_kendi_kimligini_degil", OnePushTests.test_uzanti_UYGULAMANIN_paketini_bulur_kendi_kimligini_degil),
        ("test_uzanti_teslim_olayini_gonderir_icerigi_TAM_BIR_KEZ_teslim_eder", OnePushTests.test_uzanti_teslim_olayini_gonderir_icerigi_TAM_BIR_KEZ_teslim_eder),
        ("test_uzanti_sunucu_CEVAP_VERMESE_de_sure_dolunca_icerigi_teslim_eder", OnePushTests.test_uzanti_sunucu_CEVAP_VERMESE_de_sure_dolunca_icerigi_teslim_eder),
        ("test_uzanti_is_bitince_SUREYI_BEKLEMEDEN_teslim_eder", OnePushTests.test_uzanti_is_bitince_SUREYI_BEKLEMEDEN_teslim_eder),
        ("test_uzanti_gorsel_uzantisi_adresten_yoksa_icerik_turunden", OnePushTests.test_uzanti_gorsel_uzantisi_adresten_yoksa_icerik_turunden),
        ("test_gorsel_BIZIM_alandan_yoksa_FCM_alanindan_okunur", OnePushTests.test_gorsel_BIZIM_alandan_yoksa_FCM_alanindan_okunur),
        ("test_ses_eki_adresi_okunur_ve_EK_SECIMINDE_gorselden_ONCE_gelir", OnePushTests.test_ses_eki_adresi_okunur_ve_EK_SECIMINDE_gorselden_ONCE_gelir),
        ("test_ses_uzantisi_adresten_yoksa_icerik_turunden_ve_BOYUT_siniri", OnePushTests.test_ses_uzantisi_adresten_yoksa_icerik_turunden_ve_BOYUT_siniri),
        ("test_uzanti_ses_ekini_INDIRIR_ve_bildirime_EKLER_buyuk_dosyayi_EKLEMEZ", OnePushTests.test_uzanti_ses_ekini_INDIRIR_ve_bildirime_EKLER_buyuk_dosyayi_EKLEMEZ),
        ("test_ses_adi_YALNIZ_bizim_onekimizle_ve_dizinsiz_kabul_edilir", OnePushTests.test_ses_adi_YALNIZ_bizim_onekimizle_ve_dizinsiz_kabul_edilir),
        ("test_ses_listesi_BOZUK_satiri_atlar_alan_yoksa_OKUNAMADI_der", OnePushTests.test_ses_listesi_BOZUK_satiri_atlar_alan_yoksa_OKUNAMADI_der),
        ("test_ses_plani_EKSIGI_indirir_YALNIZ_bizim_dosyamizi_siler_ve_adres_AYNI_sunucudadir", OnePushTests.test_ses_plani_EKSIGI_indirir_YALNIZ_bizim_dosyamizi_siler_ve_adres_AYNI_sunucudadir),
        ("test_ses_esitlemesi_EKSIGI_indirir_listeden_cikani_SILER_ve_ARALIK_dolmadan_sormaz", OnePushTests.test_ses_esitlemesi_EKSIGI_indirir_listeden_cikani_SILER_ve_ARALIK_dolmadan_sormaz),
        ("test_ses_listesi_ALINAMAZSA_dosyalara_DOKUNULMAZ_ve_sonraki_acilista_YENIDEN_denenir", OnePushTests.test_ses_listesi_ALINAMAZSA_dosyalara_DOKUNULMAZ_ve_sonraki_acilista_YENIDEN_denenir),
        ("test_ses_indirilemezse_ya_da_BUYUKSE_yazilmaz_ve_DAMGA_vurulmaz", OnePushTests.test_ses_indirilemezse_ya_da_BUYUKSE_yazilmaz_ve_DAMGA_vurulmaz),
        ("test_ses_esitlemesi_ONAY_kapaliyken_SORMAZ", OnePushTests.test_ses_esitlemesi_ONAY_kapaliyken_SORMAZ),
        ("test_payload_dugmeleri_okur_bozuk_alan_DUGMESIZ_kampanya_kimligi_iki_addan", OnePushTests.test_payload_dugmeleri_okur_bozuk_alan_DUGMESIZ_kampanya_kimligi_iki_addan),
        ("test_dugmenin_baglantisi_yoksa_BILDIRIMIN_baglantisi_gecerli", OnePushTests.test_dugmenin_baglantisi_yoksa_BILDIRIMIN_baglantisi_gecerli),
        ("test_aksiyon_kimligi_yalniz_BIZIM_dugmemizde_ve_imza_her_surecte_ayni", OnePushTests.test_aksiyon_kimligi_yalniz_BIZIM_dugmemizde_ve_imza_her_surecte_ayni),
        ("test_kategori_plani_MEVCUTLARI_korur_ayni_dugmede_YAZMAZ_en_eskiyi_dusurur", OnePushTests.test_kategori_plani_MEVCUTLARI_korur_ayni_dugmede_YAZMAZ_en_eskiyi_dusurur),
        ("test_uzanti_dugmeleri_kategoriye_yazar_YENIDEN_OKUR_sonra_icerigi_teslim_eder", OnePushTests.test_uzanti_dugmeleri_kategoriye_yazar_YENIDEN_OKUR_sonra_icerigi_teslim_eder),
        ("test_uzanti_DUGMESIZ_bildirimde_kategoriye_dokunmaz", OnePushTests.test_uzanti_DUGMESIZ_bildirimde_kategoriye_dokunmaz),
        ("test_uzanti_kategori_deposu_CEVAP_VERMEZSE_sure_dolunca_dugmesiz_teslim_eder", OnePushTests.test_uzanti_kategori_deposu_CEVAP_VERMEZSE_sure_dolunca_dugmesiz_teslim_eder),
        ("test_acilis_dokunulan_dugmeyi_action_olarak_bildirir_baska_kimligi_YAZMAZ", OnePushTests.test_acilis_dokunulan_dugmeyi_action_olarak_bildirir_baska_kimligi_YAZMAZ),
        ("test_ekranlar_kayitla_gider_BOS_liste_alani_YAZMAZ_liste_degisince_yeniden_kayit", OnePushTests.test_ekranlar_kayitla_gider_BOS_liste_alani_YAZMAZ_liste_degisince_yeniden_kayit),
        ("test_ekran_eslesmesi_degeri_ayiklar_GUVENSIZ_degeri_ve_baska_adresi_ESLESTIRMEZ", OnePushTests.test_ekran_eslesmesi_degeri_ayiklar_GUVENSIZ_degeri_ve_baska_adresi_ESLESTIRMEZ),
        ("test_izleme_alanlari_AYIKLANIR_oteki_sorgu_ve_kare_KORUNUR", OnePushTests.test_izleme_alanlari_AYIKLANIR_oteki_sorgu_ve_kare_KORUNUR),
        ("test_baglanti_kancasi_dokunulan_yerin_EKRANINI_degerini_ve_TAM_baglantiyi_verir", OnePushTests.test_baglanti_kancasi_dokunulan_yerin_EKRANINI_degerini_ve_TAM_baglantiyi_verir),
        ("test_baglanti_kancasi_BAGLANTISIZ_bildirimde_cagrilmaz_ONAY_KAPALIYKEN_de_cagrilir", OnePushTests.test_baglanti_kancasi_BAGLANTISIZ_bildirimde_cagrilmaz_ONAY_KAPALIYKEN_de_cagrilir),
        ("test_acilis_olayi_ALANSIZ_gider_ve_bir_bildirime_BAGLANMAZ", OnePushTests.test_acilis_olayi_ALANSIZ_gider_ve_bir_bildirime_BAGLANMAZ),
        ("test_acilis_olayi_ARALIK_dolmadan_yinelenmez_dolunca_gider_yeniden_baslatmada_HATIRLANIR", OnePushTests.test_acilis_olayi_ARALIK_dolmadan_yinelenmez_dolunca_gider_yeniden_baslatmada_HATIRLANIR),
        ("test_acilis_olayi_TOKEN_gelmeden_GITMEZ_gelince_KAYITTAN_SONRA_bir_kez_gider", OnePushTests.test_acilis_olayi_TOKEN_gelmeden_GITMEZ_gelince_KAYITTAN_SONRA_bir_kez_gider),
        ("test_bekleyen_acilis_YENIDEN_BASLATMADA_kaybolmaz_token_gelince_bir_kez_gider", OnePushTests.test_bekleyen_acilis_YENIDEN_BASLATMADA_kaybolmaz_token_gelince_bir_kez_gider),
        ("test_bekleyen_acilis_ONAY_KAPANINCA_duser_sonradan_bildirilmez", OnePushTests.test_bekleyen_acilis_ONAY_KAPANINCA_duser_sonradan_bildirilmez),
        ("test_acilis_olayi_ONAY_ya_da_AYAR_KAPALIYKEN_gitmez_ve_BEKLEMEYE_alinmaz", OnePushTests.test_acilis_olayi_ONAY_ya_da_AYAR_KAPALIYKEN_gitmez_ve_BEKLEMEYE_alinmaz),
        ("test_saat_GERI_alinirsa_acilis_olayi_yine_gider", OnePushTests.test_saat_GERI_alinirsa_acilis_olayi_yine_gider),
    ]
}
