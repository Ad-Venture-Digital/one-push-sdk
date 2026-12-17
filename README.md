# Ad Venture One Push SDK

**English below · Türkçe aşağıda.** Version 0.4.0 (pre-release, 9 Dec 2026; native cores — the Flutter and React Native bridge packages still carry 0.1.0). Source of truth for decisions and the API contract: `docs/ONE_PUSH_PLANI.md` in the One repository.

**Step-by-step setup:** [Integration guide (English)](docs/INTEGRATION.md) · [Entegrasyon kılavuzu (Türkçe)](docs/ENTEGRASYON.md). The guides cover the app side, the notification extension, sending from your server and troubleshooting; this page is the reference.

## English

One Push is the push notification SDK for apps managed through [Ad Venture One](https://one.adventuredigital.com). This repository holds **only the SDK sources and documentation**; no keys, no app-specific configuration. The configuration the One wizard generates lives in your app, not here.

### What the SDK does, and what it leaves to tools you already have

| SDK does | Existing tools do |
|---|---|
| Registers the FCM token with One (with app instance id, user id, attributes, tags, locale, time zone, app version, **environment**) | Behavioural analytics: Google Analytics 4 / Adjust |
| Reports delivered / opened / dismissed and the optional `track()` conversion hook | Ad attribution: Adjust |
| Logs `one_push_open{push_id, push_turu, kampanya_id}` to GA4 on open (funnel bridge, via a logger you supply) | Audience definitions: Firebase / GA4 audiences |
| Local notification inbox, consent switch (KVKK/GDPR), permission status | |

The core has **no Firebase dependency**. In **guest mode** (default) your existing Firebase messaging handler forwards the token and the message; the SDK never takes over the notification delegate or messaging service, so it coexists with another push provider during migration. Routing is by payload: a One message carries `one_push_id`; anything else is not ours and is left untouched.

### iOS (Swift Package)

Add the package by URL in Xcode (File > Add Package Dependencies): `https://github.com/Ad-Venture-Digital/one-push-sdk`. Products: `OnePush` (core) and, if your app already uses Firebase, `OnePushFirebase`. The root `Package.swift` exposes both; the packages under `ios/` and `ios-firebase/` are for development of the SDK itself.

```swift
import OnePush

OnePush.start(OnePushConfig(appKey: "<app key from the One wizard>"))

// guest mode: from your existing Firebase Messaging delegate
func messaging(_ m: Messaging, didReceiveRegistrationToken token: String?) {
    if let t = token { OnePush.setPushToken(t) }
}
// and from UNUserNotificationCenterDelegate
func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, ...) {
    if OnePush.handle(n.request.content.userInfo) { /* ours: delivered recorded */ }
}
func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, ...) {
    if OnePush.didOpen(r) { return }   // ours
    // hand over to the other provider
}
```

**Permission status.** The SDK reports the notification permission at start and every time the app becomes active. Dismissing the system permission prompt does not count as "becoming active" (measured on iOS 27), so call `OnePush.refreshPermissionStatus()` in your `requestAuthorization` completion handler; otherwise the answer reaches the server only on the next foreground.

**Next to OneSignal 3.x (measured with 3.9.1, simulator, both SDKs installed).** Set your own `UNUserNotificationCenter` delegate before `OneSignal.initWithLaunchOptions`; OneSignal wraps it. For a notification that is not OneSignal's, OneSignal forwards to your delegate and does not call the completion handler itself, so you call it. For a OneSignal notification it calls your delegate and then calls the completion handler on its own: in `willPresent` do not call it for those (payload has `custom`), or you override OneSignal's decision. In `didReceive` always call it.

```swift
func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    let info = n.request.content.userInfo
    if OnePush.handle(info) { done([.banner, .list, .sound, .badge]); return }
    if info["custom"] != nil { return }            // OneSignal's: it calls `done` itself
    done([.banner, .list, .sound, .badge])
}
func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                            withCompletionHandler done: @escaping () -> Void) {
    OnePush.didOpen(r)
    done()
}
```

Notification Service Extension (iOS delivery receipts and rich images): in your single NSE call `OnePushNotificationService.process(request, appKey:..., contentHandler:)`; it returns `false` for messages that are not ours so you can chain the other provider.

Action buttons (0.2.0, iOS): a campaign can carry up to three buttons. They need no extra code beyond the two calls you already have — the Notification Service Extension call above registers the buttons before the notification is shown (your own and other providers' notification categories are kept), and `OnePush.didOpen(response)` reports which button was tapped. Every button opens the app. To route the user, ask for the link of what was tapped: `OnePush.link(for: response)` returns the button's own link, or the notification's link when the button has none or the body was tapped; the SDK never opens links itself. Without the extension the notification is shown without buttons. Android does not show buttons yet.

Screens and links (0.3.0, iOS and Android): declare the screens a notification can open, and route every tap in one place. Declare them when you start the SDK:

```swift
OnePush.start(OnePushConfig(appKey: "…", screens: [
    OnePushScreen(key: "home", title: "Home", link: "myapp://home"),
    OnePushScreen(key: "product", title: "Product page", link: "myapp://product/{deger}"),
]))
OnePush.onLink { link in
    // link.screen?.key == "product", link.value == "12345"
    // link.url is the full link, including the tracking fields the panel adds: hand it to your attribution SDK
}
```

```kotlin
OnePush.start(this, OnePushConfig(appKey = "…", screens = listOf(
    OnePushScreen("home", "Home", "myapp://home"),
    OnePushScreen("product", "Product page", "myapp://product/{deger}"),
)))
OnePush.onLink { link -> /* link.screen?.key, link.value, link.url */ }
```

The list is sent with the registration. In the panel a team member approves the screens; approved screens are what a campaign can link to, so nobody types an address by hand. A `link` is your app's own address (URL scheme, or your own universal link / App Link) and may contain one `{deger}` placeholder; the campaign supplies the value (a product id, for example), which may only contain letters, digits and `. _ ~ -`. The panel knows which app versions reported which screen and warns before sending when part of the audience is on a version that does not know the target screen. `onLink` is called from `didOpen` (and `handleIntent` on Android) whenever the tapped notification or button carries a link; the SDK never opens links itself. When the app has an Adjust link code set in the panel, links arrive with `adjust_t`, `adjust_campaign`, `adjust_adgroup` and `adjust_creative` appended: pass `link.url` to the Adjust SDK (`Adjust.appWillOpen(url)` on iOS v4, `Adjust.processDeeplink` on v5) so push opens show up there as their own source. Screen matching ignores those fields. If you declare no screens nothing is sent and the list in the panel is left as it is.


Requirements: iOS 15+. Build and test on a machine without Xcode: `cd ios && swift build && swift run OnePushChecks` (the checks target is an XCTest-shaped runner; with Xcode the same file moves to a test target).

App open event (0.4.0, iOS and Android): when the app comes to the foreground the SDK sends a `one_app_open` event by itself, at most once every six hours. The panel uses it for inactivity rules ("users who have not opened the app for N days"). The event carries no fields and is not attributed to a notification. It is not sent while consent is off, and it waits for the push token so the server can tie it to the device. No code is needed; to turn it off pass `autoAppOpen: false` to `OnePushConfig` (the panel then cannot target inactive users of this app), and `appOpenInterval` changes the interval. On Android the SDK listens for the first started screen; receiving a notification in the background does not count as opening the app.

### Android (Kotlin)

```kotlin
OnePush.start(context, OnePushConfig(appKey = "<app key from the One wizard>"))

// guest mode: inside your existing FirebaseMessagingService
override fun onNewToken(token: String) { OnePush.setPushToken(token); /* other provider */ }
override fun onMessageReceived(m: RemoteMessage) {
    if (OnePush.handle(m.data)) return      // ours
    /* other provider */
}
// launcher / deep-link Activity
override fun onCreate(b: Bundle?) { super.onCreate(b); OnePush.handleIntent(intent) }
```

Requirements: Android 8 (API 26)+. Module `android/onepush`; unit tests under `src/test` run on the JVM (`./gradlew :onepush:test`).

### Firebase adapter (optional)

`OnePushFirebase` connects the core to Firebase in one call after `FirebaseApp.configure()` / `OnePush.start`: it reads the FCM token, listens for refreshes, sets the Analytics app instance id (audience matching) and routes `one_push_open` to `Analytics.logEvent`. In guest mode it never touches the messaging delegate or service. iOS: separate package `ios-firebase/` (so the core stays Firebase-free). Android: module `android/onepush-firebase` (`OnePushFirebase.connect(context)`; single-provider mode via `OnePushMessagingService`, which you declare in your manifest only after removing the other provider).

### Flutter and React Native

Thin bridges over the native cores, same surface: `flutter/onepush_flutter` (MethodChannel) and `react-native/onepush-react-native` (NativeModule, TypeScript types). Neither depends on Firebase; pair them with `firebase_messaging` / `@react-native-firebase/messaging` as shown in their READMEs. Routing (`isOnePushMessage`) is decided in Dart/JS without crossing to native.

### Environment and test devices

The SDK reports the build environment itself (`debug` / `test` / `production`): on iOS from the receipt (`sandboxReceipt` = TestFlight), on Android from the installer package. Play internal-test builds look like production on Android; mark those devices as test devices in the One panel. Campaigns in One choose a target environment, so a production audience cannot be hit from a test send by mistake.

### Status (10 Dec 2026)

- iOS core: 48 checks pass (`cd ios && swift run OnePushChecks`). Measured on a real phone in production with a TestFlight build: registration, delivery (including with the app closed), opens, action buttons, screen links, server sends and automation. The app open event (0.4.0) has not been measured on a real device yet.
- Android core: compiles with AGP 8.5.2 / Kotlin 1.9.24 / Gradle 8.9 wrapper (JDK 17); 33 JUnit tests pass on the JVM (`./gradlew :onepush:testDebugUnitTest`). Not measured on a real device. Not published to a package repository; add the module as source (see the integration guide).
- Firebase adapters: Android compiles (AAR); iOS compiles against firebase-ios-sdk 11.15.0 and runs in production next to the core.
- Flutter and React Native bridges: written, **not built** (no Flutter / React Native toolchain on the build machine); the Flutter channel test runs with `flutter test`.
- Not available: server-side inbox, soft permission prompt UI (hook only), action buttons on Android, Huawei HMS (out of scope by decision K17), CocoaPods specs for the core (SPM only).

---

## Türkçe

One Push, [Ad Venture One](https://one.adventuredigital.com) üzerinden yönetilen uygulamaların push notification SDK'sıdır. Bu depoda **yalnız SDK kaynakları ve belgeler** vardır; anahtar ve uygulamaya özel yapılandırma yoktur. One sihirbazının ürettiği yapılandırma markanın uygulamasında yaşar.

### SDK ne yapar, neyi elinizdeki araçlara bırakır

| SDK yapar | Mevcut araç yapar |
|---|---|
| FCM token'ını One'a kaydeder (uygulama örneği kimliği, kullanıcı kimliği, özellikler, etiketler, dil, saat dilimi, sürüm, **ortam** ile) | Davranış analitiği: GA4 / Adjust |
| Alındı / açıldı / kapatıldı olaylarını ve isteğe bağlı `track()` dönüşüm kancasını bildirir | Reklam atfı: Adjust |
| Açılışta GA4'e `one_push_open{push_id, push_turu, kampanya_id}` yazar (funnel köprüsü; logger'ı siz verirsiniz) | Kitle tanımı: Firebase / GA4 kitleleri |
| Yerel bildirim kutusu, KVKK onay anahtarı, izin durumu | |

Çekirdek **Firebase'e bağımlı değildir**. **Misafir modunda** (varsayılan) mevcut Firebase işleyiciniz token'ı ve mesajı iletir; SDK bildirim delegesini ya da mesaj servisini ele geçirmez, bu yüzden geçiş döneminde başka bir push sağlayıcısıyla birlikte çalışır. Yönlendirme payload'dan: One mesajı `one_push_id` taşır; taşımayan bizim değildir ve dokunulmaz.

Adım adım kurulum: [entegrasyon kılavuzu](docs/ENTEGRASYON.md). Kısa kod örnekleri yukarıdaki İngilizce bölümdedir (kod aynı). Gereksinimler: iOS 15+, Android 8 (API 26)+.

Aksiyon düğmeleri (0.2.0, iOS): bir kampanya en çok üç düğme taşıyabilir. Var olan iki çağrının dışında kod gerekmez: bildirim uzantısındaki `OnePushNotificationService.process` çağrısı düğmeleri bildirim gösterilmeden önce kaydeder (uygulamanın ve öteki sağlayıcının bildirim kategorilerine dokunmaz), `OnePush.didOpen(response)` hangi düğmeye dokunulduğunu bildirir. Her düğme uygulamayı açar. Yönlendirme için dokunulan yerin bağlantısı sorulur: `OnePush.link(for: response)` düğmenin kendi bağlantısını, düğmenin bağlantısı yoksa ya da bildirimin gövdesine dokunulduysa bildirimin bağlantısını döner; SDK bağlantıyı kendisi açmaz. Uzantı kurulu değilse bildirim düğmesiz gösterilir. Android'de düğme henüz gösterilmez.

Ekranlar ve bağlantılar (0.3.0, iOS ve Android): bildirimin açabileceği ekranlar SDK başlatılırken bildirilir, dokunuşlar tek yerde yönlendirilir (kod örnekleri yukarıdaki İngilizce bölümde):

- `OnePushConfig(appKey:, screens: [OnePushScreen(key:, title:, link:)])` ekran listesini kayıtla birlikte panele gönderir. Panelde ekip ekranları onaylar; kampanyada bağlantı elle yazılmaz, onaylı ekranlardan seçilir.
- `link` uygulamanın kendi adresidir (şema ya da uygulamanın kendi evrensel bağlantısı) ve bir tane `{deger}` yer tutucusu taşıyabilir. Değeri kampanya verir (ör. ürün kimliği); değer yalnız harf, rakam ve `. _ ~ -` karakterlerinden oluşur.
- Panel hangi uygulama sürümünün hangi ekranı bildirdiğini bilir; kitlenin bir kısmı hedef ekranı tanımayan sürümdeyse gönderimden önce uyarır.
- `OnePush.onLink { link in … }` kancası, bağlantısı olan bir bildirime ya da düğmesine dokunulunca `didOpen` içinden (Android'de `handleIntent` de) çağrılır. `link.screen` bildirdiğiniz ekran, `link.value` yer tutucunun değeri, `link.url` bağlantının tamamıdır. SDK bağlantıyı kendisi açmaz.
- Panelde uygulamanın Adjust bağlantı kodu tanımlıysa bağlantılar `adjust_t`, `adjust_campaign`, `adjust_adgroup`, `adjust_creative` alanlarıyla gelir. `link.url` Adjust SDK'sına verilir (iOS v4'te `Adjust.appWillOpen(url)`, v5'te `Adjust.processDeeplink`); böylece push açılışları Adjust'ta ayrı bir kaynak olarak görünür. Ekran eşleşmesi bu alanları yok sayar.
- Ekran bildirilmezse hiçbir şey gönderilmez ve paneldeki liste değişmez.


iOS'ta paket depo adresiyle eklenir (Xcode > Add Package Dependencies): ürünler `OnePush` ve, uygulamada Firebase varsa, `OnePushFirebase`. İzin durumu başlangıçta ve uygulama her öne geldiğinde bildirilir; sistem izin sorusunun kapanması öne geliş sayılmadığı için (iOS 27'de ölçüldü) izin isteğinin tamamlanma bloğunda `OnePush.refreshPermissionStatus()` çağrılır. OneSignal 3.x ile yan yana kurulumun delege kuralları İngilizce bölümde, ölçülmüş haliyle yazılıdır.

Uygulama açılışı olayı (0.4.0, iOS ve Android): uygulama öne geldiğinde SDK `one_app_open` olayını kendiliğinden gönderir; en çok altı saatte bir. Panel bu olayı hareketsizlik kurallarında kullanır ("uygulamayı N gündür açmayan kullanıcı"). Olay alan taşımaz ve bir bildirime bağlanmaz. Onay kapalıyken gönderilmez; cihaz adresi (token) gelmeden gönderilmez, gelince gider. Kod gerekmez. Kapatmak için `OnePushConfig`e `autoAppOpen: false` verilir (panel o zaman bu uygulamada sessiz kullanıcıyı hedefleyemez); aralık `appOpenInterval` ile değişir. Android'de SDK ilk ekranın başlamasını dinler; arka planda bildirim almak uygulamayı açmak sayılmaz.

### Firebase adaptörü (isteğe bağlı)

`OnePushFirebase` çekirdeği tek çağrıyla Firebase'e bağlar: FCM token'ını okur, yenilemeyi dinler, Analytics uygulama örneği kimliğini ayarlar (kitle eşlemesi) ve `one_push_open` olayını `Analytics.logEvent`e yönlendirir. Misafir modunda mesaj delegesine ya da servisine dokunmaz. iOS: ayrı paket `ios-firebase/`; Android: `android/onepush-firebase` modülü (tek sağlayıcı modu `OnePushMessagingService` ile, yalnız öteki sağlayıcı kaldırılınca manifeste eklenir).

### Flutter ve React Native

Yerel çekirdeklerin üstünde ince köprüler, aynı yüzey: `flutter/onepush_flutter` ve `react-native/onepush-react-native`. İkisi de Firebase'e bağımlı değil; `firebase_messaging` / `@react-native-firebase/messaging` ile birlikte kullanılır. Yönlendirme kararı (`isOnePushMessage`) natife geçmeden Dart/JS'te verilir.

### Ortam ve test cihazları

SDK derleme ortamını kendisi bildirir (`debug` / `test` / `production`): iOS'ta makbuzdan (`sandboxReceipt` = TestFlight), Android'de yükleyici paketinden. Android'de Play dahili test sürümü mağaza sürümünden ayırt edilemez; o cihazlar One panelinde test cihazı olarak adlandırılır. Kampanyalar One'da hedef ortam seçer; test gönderimi yanlışlıkla üretim kitlesine gidemez.

### Durum (10 Ara 2026)

- iOS çekirdeği: 48 doğrulama geçiyor (`cd ios && swift run OnePushChecks`). TestFlight sürümüyle üretimde gerçek telefonda ölçüldü: kayıt, teslim (uygulama kapalıyken dahil), açılış, aksiyon düğmeleri, ekran bağlantıları, sunucudan gönderim ve otomasyon. Uygulama açılışı olayı (0.4.0) gerçek cihazda henüz ölçülmedi.
- Android çekirdeği: AGP 8.5.2 / Kotlin 1.9.24 / Gradle 8.9 sarmalayıcı (JDK 17) ile derleniyor; 33 JUnit testi JVM'de geçiyor (`./gradlew :onepush:testDebugUnitTest`). Gerçek cihazda ölçülmedi. Bir paket deposunda yayınlanmadı; modül kaynak olarak eklenir (entegrasyon kılavuzuna bakın).
- Firebase adaptörleri: Android derleniyor (AAR); iOS firebase-ios-sdk 11.15.0 ile derleniyor ve üretimde çekirdekle birlikte çalışıyor.
- Flutter ve React Native köprüleri yazıldı, **derlenmedi** (bu makinede Flutter / React Native araç zinciri yok); Flutter kanal testi `flutter test` ile koşar.
- Yok: sunucu tarafı kutu, izin ön ekranı arayüzü (yalnız kanca), Android'de aksiyon düğmeleri, Huawei HMS (K17), çekirdek için CocoaPods spec'i (yalnız SPM).
