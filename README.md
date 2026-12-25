# Ad Venture One Push SDK

**English below · Türkçe aşağıda.** Version 0.6.0 (pre-release, 25 Dec 2026; native cores — the Flutter and React Native bridge packages still carry 0.1.0). Source of truth for decisions and the API contract: `docs/ONE_PUSH_PLANI.md` in the One repository.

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

Action buttons (0.2.0, iOS): a campaign can carry up to three buttons. They need no extra code beyond the two calls you already have — the Notification Service Extension call above registers the buttons before the notification is shown (your own and other providers' notification categories are kept), and `OnePush.didOpen(response)` reports which button was tapped. Every button opens the app. To route the user, ask for the link of what was tapped: `OnePush.link(for: response)` returns the button's own link, or the notification's link when the button has none or the body was tapped; the SDK never opens links itself. Without the extension the notification is shown without buttons.

Action buttons on Android (0.5.0, not yet measured on a device): Android's system tray shows a notification that arrives with a `notification` payload by itself and cannot add buttons to it. So for a notification with buttons the server sends a data-only message and the SDK draws the notification, buttons and image included. This is opt-in, because it only works when two things are true in your app:

1. `OnePush.start(...)` is called in `Application.onCreate` (a message can wake the app process in the background, with no screen open).
2. Every received message reaches the SDK: you use `OnePushMessagingService` from the Firebase adapter, or your own messaging service calls `OnePush.handle(message.data)` for every message, in the background too.

Then declare it: `OnePushConfig(..., drawNotifications = true, smallIcon = R.drawable.ic_notification)`. The registration reports the capability and the server starts sending notifications with buttons to that device as data-only messages. A device that has not declared it keeps getting the notification the old way, without buttons. If you declare it without meeting the two conditions, a notification with buttons is not shown in the background at all. Taps need no new code: the body and every button open your launcher activity and the `OnePush.handleIntent(intent)` call you already have reports the tapped button and calls `onLink` with the button's link (`link.buttonId` tells which). `smallIcon` should be a single-colour drawable; without it the app's own icon is used. Notifications without buttons are not affected.

Sound, audio attachment and images (0.6.0, not yet measured on a device):

- **Sound.** The panel picks the sound per notification: default, silent, or one of the app's own sounds. On iOS the system plays it and no SDK code is involved; a custom sound is a file inside the app bundle (`ding.caf`; `caf`, `aiff` or `wav`, at most 30 seconds). If the file is missing, iOS plays the default sound. On Android the sound belongs to the notification channel, not to the message, so the choice applies only where the SDK draws the notification (`drawNotifications = true`, see above). A custom sound is a resource under `res/raw` (`ding`); the SDK creates one channel per sound (`one_push_ses_<name>`) and a silent channel (`one_push_sessiz`). If the resource is missing the default channel is used. A notification the system draws plays the default channel's sound.
- **Built-in and uploaded sounds.** The panel also offers a few built-in sounds, and the team can upload sounds for an app. Neither is inside your app bundle. On iOS the SDK fetches the list when the app comes to the foreground (`GET /sounds`, at most once every 12 hours), downloads the missing files into the app's `Library/Sounds` folder and removes the ones no longer listed. It only touches files whose name starts with `onepush_`; your own sound files stay. Until a file has been downloaded the device plays the default sound. On Android the built-in sounds ship inside the SDK (`res/raw/onepush_hazir_*`, about 160 KB in total); uploaded sounds are not played on Android (default sound). To sync by hand: `OnePush.syncSounds()`.
- **Audio attachment (iOS).** A notification can carry a playable audio file (`data.one_audio`, https; `mp3`, `m4a`, `wav`, `aiff`; at most 5 MB). The notification service extension downloads it and attaches it; the user long-presses the notification to listen. iOS shows one attachment, so a notification carries either an image or an audio file. Needs the extension (see above). There is no Android counterpart.
- **Images on iOS.** The extension reads the image address from `data.one_image`, and from 0.6.0 also from the field FCM writes for `notification.image` (`fcm_options.image`). Earlier versions read only `one_image`.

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

### Status (19 Oct 2026)

- iOS core: builds and passes 14 checks on macOS (no Xcode on the build machine yet; device tests pending).
- Android core: compiles with AGP 8.5.2 / Kotlin 1.9.24 / Gradle 8.9 wrapper (JDK 17); 13 JUnit tests pass on the JVM (`./gradlew :onepush:testDebugUnitTest`). No device test yet.
- Firebase adapters: Android compiles (AAR); iOS compiles against firebase-ios-sdk 11.15.0 (`cd ios-firebase && swift build`, resolves ~150 MB of Firebase on first run).
- Flutter and React Native bridges: written, **not built** (no Flutter / React Native toolchain on the build machine); the Flutter channel test runs with `flutter test`.
- Not in 0.1: server-side inbox, soft permission prompt UI (hook only), Huawei HMS (out of scope by decision K17), CocoaPods specs for the core (SPM only until the repository is public).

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

Kurulum örnekleri yukarıdaki İngilizce bölümdedir (kod aynı). Gereksinimler: iOS 15+, Android 8 (API 26)+.

Aksiyon düğmeleri (0.2.0, iOS): bir kampanya en çok üç düğme taşıyabilir. Var olan iki çağrının dışında kod gerekmez: bildirim uzantısındaki `OnePushNotificationService.process` çağrısı düğmeleri bildirim gösterilmeden önce kaydeder (uygulamanın ve öteki sağlayıcının bildirim kategorilerine dokunmaz), `OnePush.didOpen(response)` hangi düğmeye dokunulduğunu bildirir. Her düğme uygulamayı açar. Yönlendirme için dokunulan yerin bağlantısı sorulur: `OnePush.link(for: response)` düğmenin kendi bağlantısını, düğmenin bağlantısı yoksa ya da bildirimin gövdesine dokunulduysa bildirimin bağlantısını döner; SDK bağlantıyı kendisi açmaz. Uzantı kurulu değilse bildirim düğmesiz gösterilir.

Android'de aksiyon düğmeleri (0.5.0, cihazda henüz ölçülmedi): Android, `notification` yüküyle gelen bildirimi kendisi gösterir ve ona düğme ekleyemez. Bu yüzden düğmeli bildirimi sunucu yalnız veriyle gönderir ve bildirimi düğmeleri ve görseliyle SDK çizer. Bu isteğe bağlıdır, çünkü ancak uygulamanızda iki şey doğruysa çalışır:

1. `OnePush.start(...)` `Application.onCreate` içinde çağrılır (mesaj, hiçbir ekran açık değilken uygulama sürecini arka planda uyandırabilir).
2. Gelen her mesaj SDK'ya ulaşır: Firebase adaptöründeki `OnePushMessagingService` kullanılır ya da kendi mesaj servisiniz her mesajda, arka planda da, `OnePush.handle(message.data)` çağırır.

Sonra bunu bildirin: `OnePushConfig(..., drawNotifications = true, smallIcon = R.drawable.ic_notification)`. Kayıt bu yeteneği sunucuya bildirir ve sunucu düğmeli bildirimi o cihaza yalnız veriyle göndermeye başlar. Bildirmeyen cihaz bildirimi eskisi gibi, düğmesiz alır. İki şart sağlanmadan bildirirseniz düğmeli bildirim arka planda hiç görünmez. Dokunuş için yeni kod gerekmez: gövde ve her düğme başlatıcı ekranınızı açar; zaten var olan `OnePush.handleIntent(intent)` çağrısı dokunulan düğmeyi bildirir ve `onLink` kancasını düğmenin bağlantısıyla çağırır (`link.buttonId` hangisi olduğunu söyler). `smallIcon` tek renkli bir çizim kaynağı olmalıdır; verilmezse uygulamanın kendi simgesi kullanılır. Düğmesiz bildirimler etkilenmez.

Ses, ses eki ve görsel (0.6.0, cihazda henüz ölçülmedi):

- **Ses.** Bildirimin sesi panelde seçilir: varsayılan, sessiz ya da uygulamanın kendi seslerinden biri. iOS'ta sesi sistem çalar, SDK kodu gerekmez; özel ses uygulama paketinin içindeki bir dosyadır (`ding.caf`; `caf`, `aiff` ya da `wav`, en çok 30 saniye). Dosya yoksa iOS varsayılan sesi çalar. Android'de ses mesaja değil bildirim kanalına bağlıdır; bu yüzden seçim yalnız bildirimi SDK'nın çizdiği uygulamada uygulanır (`drawNotifications = true`, yukarıya bakın). Özel ses `res/raw` altındaki bir kaynaktır (`ding`); SDK her ses için bir kanal (`one_push_ses_<ad>`) ve bir sessiz kanal (`one_push_sessiz`) oluşturur. Kaynak yoksa varsayılan kanal kullanılır. Sistemin çizdiği bildirim varsayılan kanalın sesiyle çalar.
- **Hazır ve yüklenen sesler.** Panelde birkaç hazır ses vardır; ekip bir uygulama için ses de yükleyebilir. Bunlar uygulama paketinin içinde değildir. iOS'ta SDK, uygulama öne geldiğinde ses listesini alır (`GET /sounds`, en çok 12 saatte bir), eksik dosyaları uygulamanın `Library/Sounds` dizinine indirir ve listeden çıkanları siler. Yalnız adı `onepush_` ile başlayan dosyalara dokunur; uygulamanın kendi ses dosyaları yerinde kalır. Dosya inene kadar cihaz varsayılan sesi çalar. Android'de hazır sesler SDK'nın içindedir (`res/raw/onepush_hazir_*`, toplam yaklaşık 160 KB); yüklenen sesler Android'de çalınmaz (varsayılan ses). Elle eşitlemek için: `OnePush.syncSounds()`.
- **Ses eki (iOS).** Bildirim çalınabilir bir ses dosyası taşıyabilir (`data.one_audio`, https; `mp3`, `m4a`, `wav`, `aiff`; en çok 5 MB). Bildirim uzantısı dosyayı indirir ve bildirime ekler; kullanıcı bildirime basılı tutunca dinler. iOS tek ek gösterir; bir bildirim ya görsel ya ses dosyası taşır. Uzantı gerekir (yukarıya bakın). Android'de karşılığı yoktur.
- **iOS'ta görsel.** Uzantı görselin adresini `data.one_image` alanından, 0.6.0'dan itibaren ayrıca FCM'in `notification.image` için yazdığı alandan (`fcm_options.image`) okur. Önceki sürümler yalnız `one_image` alanını okuyordu.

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

### Durum (19 Eki 2026)

- iOS çekirdeği: macOS'ta derleniyor, 14 doğrulama yeşil (derleme makinesinde Xcode yok; cihaz testleri bekliyor).
- Android çekirdeği: AGP 8.5.2 / Kotlin 1.9.24 / Gradle 8.9 sarmalayıcı (JDK 17) ile derleniyor; 13 JUnit testi JVM'de yeşil (`./gradlew :onepush:testDebugUnitTest`). Cihaz testi henüz yok.
- Firebase adaptörleri: Android derleniyor (AAR); iOS firebase-ios-sdk 11.15.0 ile derleniyor (`cd ios-firebase && swift build`, ilk koşuda ~150 MB Firebase indirir).
- Flutter ve React Native köprüleri yazıldı, **derlenmedi** (bu makinede Flutter / React Native araç zinciri yok); Flutter kanal testi `flutter test` ile koşar.
- 0.1'de yok: sunucu tarafı kutu, izin ön ekranı arayüzü (yalnız kanca), Huawei HMS (K17), çekirdek için CocoaPods spec'i (depo açılana kadar yalnız SPM).
