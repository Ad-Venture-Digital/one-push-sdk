# One Push integration guide

This guide sets up One Push in an app from start to finish: the app side (SDK) and the brand's server (transactional sends). SDK version 0.4.0. Türkçe: [ENTEGRASYON.md](ENTEGRASYON.md).

Keys in this guide are placeholders (`<app key>`). Real keys come from the wizard in the One panel and are never written to this repository.

## Platform status

What has been measured on a real device, and what has only been compiled:

| Platform | Status |
|---|---|
| iOS (Swift) | Measured on a real phone in production: registration, delivery (including with the app closed), opens, action buttons, screen links, server sends, automation. The app open event (0.4.0) has not been measured on a real device yet. |
| Android (Kotlin) | Compiles, core tests pass on the JVM. Not measured on a real device. The package is not published to a repository yet; the module is added as source. Action buttons arrived in 0.5.0 and are opt-in (3.6). |
| Flutter, React Native | Bridges are written, not built. |

Plan a new integration accordingly: iOS works end to end today; on Android and the bridges your first integration is also the first measurement.

## 1. Before you start

1. **Firebase.** The app must be connected to a Firebase project and able to get an FCM token. For iOS the APNs authentication key must be uploaded to the Firebase project, and the Push Notifications capability must be enabled on the app target in Xcode.
2. **App record in the One panel.** The wizard produces and asks for:
   - **App key.** Goes into the app; it is not a secret.
   - **Server key.** Stays on the brand's server only; it is a secret. The panel shows it once. If it is lost, generate a new one in the panel; the old one stops working.
   - **Firebase service account file.** Uploaded to the panel; the panel checks the send permission with a trial request to Firebase.
   - **Package name / bundle id.** The value typed in the wizard must match the app's exactly. If it differs, the server rejects SDK requests with `403 paket_uyusmuyor`.
3. **Minimum versions.** iOS 15, Android 8 (API 26).

One Push runs next to another notification provider (OneSignal, for example). The SDK does not take over the notification delegate or the messaging service; the app calls two lines from its own handlers. A One Push notification carries a `one_push_id` field; the SDK leaves any notification without it untouched.

## 2. iOS

### 2.1 Add the package

Xcode > File > Add Package Dependencies: `https://github.com/Ad-Venture-Digital/one-push-sdk`

- `OnePush`: the core. Add it to the app target and to the notification extension target (2.6).
- `OnePushFirebase`: if the app uses Firebase. Add it to the app target only.

### 2.2 Put the key in Info.plist

Add the app key to the app's `Info.plist` under `OnePushAppKey`. The notification extension reads the key from the same place, so it lives in one spot.

### 2.3 Start the SDK

In `application(_:didFinishLaunchingWithOptions:)`, after `FirebaseApp.configure()`:

```swift
import OnePush
import OnePushFirebase

guard let key = Bundle.main.object(forInfoDictionaryKey: "OnePushAppKey") as? String, !key.isEmpty else { return true }
OnePush.start(OnePushConfig(appKey: key, screens: [
    OnePushScreen(key: "home", title: "Home", link: "myapp://home"),
    OnePushScreen(key: "product", title: "Product page", link: "myapp://product/{deger}"),
]))
OnePushFirebase.connect()
```

`OnePushFirebase.connect()` reads the FCM token, listens for refreshes and hands it to the SDK. It does not touch Firebase's messaging delegate or the notification delegate.

Without the Firebase adapter, pass the token yourself:

```swift
func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
    if let token = fcmToken { OnePush.setPushToken(token) }
}
```

If another SDK in the app wraps the notification delegate, give the APNs token to Firebase explicitly; do not rely on ordering:

```swift
func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Messaging.messaging().apnsToken = deviceToken
}
```

### 2.4 Notification delegate

Add two calls to the app's `UNUserNotificationCenterDelegate`:

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    if OnePush.handle(notification.request.content.userInfo) {   // ours: delivery is recorded
        done([.banner, .list, .sound, .badge]); return
    }
    done([.banner, .list, .sound, .badge])                       // not ours: the app's own decision
}

func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler done: @escaping () -> Void) {
    OnePush.didOpen(response)   // reports the open and the tapped button; calls the onLink hook when there is a link
    done()
}
```

If the app has no other provider you can leave the delegate to the SDK: `OnePushFirebase.installNotificationDelegate()`.

**Next to OneSignal 3.x** (measured with 3.9.1): set your own delegate **before** `OneSignal.initWithLaunchOptions`; OneSignal wraps it. For its own notification OneSignal calls your delegate and then calls the completion handler itself. So in `willPresent` do **not** call the handler for a OneSignal notification (`userInfo["custom"] != nil`); in `didReceive` always call it.

### 2.5 Notification permission

You can ask for permission through the SDK:

```swift
OnePush.requestPermission(completion: { granted in /* … */ })
```

If you ask with your own code, call `OnePush.refreshPermissionStatus()` in the request's completion handler. Dismissing the system permission prompt does not count as the app becoming active (measured on iOS 27); without this call the answer reaches the server only on the next foreground.

### 2.6 Notification extension

The extension is needed for three things: delivery receipts while the app is closed, images in notifications, and action buttons. Without it notifications still arrive; delivery is measured only while the app is in the foreground, and images and buttons are not shown.

1. Xcode > File > New > Target > Notification Service Extension.
2. Add the `OnePush` product to the extension target (Frameworks and Libraries).
3. The extension's `NotificationService.swift`:

```swift
import UserNotifications
import OnePush

final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        original = request.content
        guard let key = OnePushNotificationService.hostAppKey else {
            contentHandler(request.content); return              // no key: the SDK is not in use
        }
        if OnePushNotificationService.process(request, appKey: key, contentHandler: contentHandler) {
            return                                               // ours: the SDK delivers the content exactly once
        }
        contentHandler(request.content)                          // not ours: hand over to the other provider, or pass through
    }

    override func serviceExtensionTimeWillExpire() {
        if let handler = contentHandler, let content = original { handler(content) }
    }
}
```

An app has a single notification extension. If the other provider has one too, chain them in the same class: when `process` returns `false`, pass the request to the other provider's class.

### 2.7 Screens and links

The screens a notification can open are declared with the `screens` list in 2.3. The list is sent with the registration; a team member approves the screens in the panel, and a campaign picks its link from the approved screens instead of typing an address.

- `link` is the app's own address (a URL scheme, or the app's universal link).
- It may contain one `{deger}` placeholder. The sender supplies the value (a product id, for example); the value may only contain letters, digits and `. _ ~ -`, and is at most 120 characters.
- At most 50 screens are declared.

Route every tap in one place:

```swift
OnePush.onLink { link in
    // link.screen?.key == "product", link.value == "12345", link.url is the full link
    Router.open(screen: link.screen?.key, value: link.value)
}
```

The SDK never opens links itself. When the app is cold-started by a notification the hook can be called before the UI is ready; keep the target and apply it once the UI is on screen.

When the app has an Adjust link code set in the panel, links arrive with `adjust_t`, `adjust_campaign`, `adjust_adgroup` and `adjust_creative` appended. Pass `link.url` to the Adjust SDK (v4: `Adjust.appWillOpen(link.url)`, v5: `Adjust.processDeeplink`). Screen matching ignores those fields.

### 2.8 User id, attributes, tags

```swift
OnePush.setUserId("u-12345")                 // on sign-out: OnePush.clearUserId()
OnePush.setUserAttribute("city", "izmir")    // a nil value removes the attribute
OnePush.addTag("vip")                        // OnePush.removeTag("vip")
```

- **User id** is the address for server sends to a single user (section 6). Use the same value your server knows. Do not use a personal value such as an email address or phone number; if you have no internal id, use a digest of one (SHA-256, for example) and compute the same digest on the server.
- **Attributes** are single-valued strings. The panel uses them for audience filters and for personalisation in the text (`{name|fallback}`).
- **Tags** are multi-valued; the panel filters them with and / or / not.

Do not put sensitive data (national id, health information, email, phone) in attributes or tags.

### 2.9 Events

```swift
OnePush.track("add_to_cart", ["product": "Blue jacket", "amount": "499.90"])
```

Events serve two purposes:

- **Conversion.** An event sent within 72 hours after the user opened a notification is attributed to that notification.
- **Automation.** Rules in the panel are triggered by event name (section 7).

Field values are strings. Send a field that will carry a numeric condition with a dot as the decimal separator (`"499.90"`). Do not rename events; when a name changes, the rule bound to it stops firing.

When the app comes to the foreground the SDK sends `one_app_open` by itself (at most once every six hours). No code is needed. To turn it off use `OnePushConfig(appKey:, autoAppOpen: false)`; the panel then cannot target users who "have not opened the app for N days" in this app.

### 2.10 Consent

```swift
OnePush.setConsent(false)   // the registration is deleted on the server, no events are sent
OnePush.setConsent(true)    // the device registers again
```

Consent is on by default. If your app has a separate marketing consent, tie the SDK to it.

### 2.11 Notification inbox

Received One Push notifications are kept on the device:

```swift
let items = OnePush.inbox            // [InboxItem]: pushId, title, body, deepLink, receivedAt, read
OnePush.markInboxRead(items[0].pushId)
```

The inbox is local; it is not synchronised across devices.

## 3. Android

**Status:** compiles, not measured on a real device.

### 3.1 Add the module

The package is not published to a repository yet. Bring this repository into your project (as a git submodule, for example) and include the modules:

```kotlin
// settings.gradle.kts
include(":onepush", ":onepush-firebase")
project(":onepush").projectDir = file("one-push-sdk/android/onepush")
project(":onepush-firebase").projectDir = file("one-push-sdk/android/onepush-firebase")

// app/build.gradle.kts
dependencies {
    implementation(project(":onepush"))
    implementation(project(":onepush-firebase"))   // if the app uses Firebase
}
```

### 3.2 Start

In `Application.onCreate`:

```kotlin
OnePush.start(this, OnePushConfig(appKey = "<app key>", screens = listOf(
    OnePushScreen("home", "Home", "myapp://home"),
    OnePushScreen("product", "Product page", "myapp://product/{deger}"),
)))
OnePushFirebase.connect(this)   // reads the FCM token and the Analytics app instance id
```

### 3.3 Messaging service

In the app's existing `FirebaseMessagingService`:

```kotlin
override fun onNewToken(token: String) { OnePush.setPushToken(token) /* other provider */ }
override fun onMessageReceived(message: RemoteMessage) {
    if (OnePush.handle(message.data)) return   // ours: delivery is recorded
    /* other provider */
}
```

If the app has no other provider you can declare `OnePushMessagingService` in the manifest instead of your own service:

```xml
<service android:name="com.adventure.onepush.firebase.OnePushMessagingService" android:exported="false">
    <intent-filter><action android:name="com.google.firebase.MESSAGING_EVENT"/></intent-filter>
</service>
```

### 3.4 Opens and links

In the launcher Activity (and the one that receives the link):

```kotlin
override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    OnePush.handleIntent(intent)   // reports the open; calls the onLink hook when there is a link
}
override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); OnePush.handleIntent(intent) }

OnePush.onLink { link -> /* link.screen?.key, link.value, link.url */ }
```

### 3.5 Permission and the other calls

```kotlin
OnePush.requestPermission(activity)          // Android 13+: POST_NOTIFICATIONS
OnePush.refreshPermissionStatus(context)     // after the permission result arrives
OnePush.setUserId("u-12345")
OnePush.setUserAttribute("city", "izmir")
OnePush.addTag("vip")
OnePush.track("add_to_cart", mapOf("amount" to "499.90"))
OnePush.setConsent(false)
```

The rules are the same as on iOS (2.8–2.11). Differences: action buttons are turned on separately (3.6); delivery is reported only when the messaging service is called; a Play internal-test build cannot be told apart from the store build, so name those devices as test devices in the panel.

### 3.6 Action buttons (optional)

Android's system tray shows a notification that arrives with a `notification` payload by itself and cannot add buttons to it. So for a notification with buttons the server sends a data-only message and the SDK draws the notification, buttons and image included. This path opens only if your app declares it:

```kotlin
OnePush.start(this, OnePushConfig(
    appKey = "<app key>",
    drawNotifications = true,                 // the SDK draws notifications that have buttons
    smallIcon = R.drawable.ic_notification,   // single-colour icon; the app icon is used if omitted
))
```

Make sure two things are true before you turn it on:

1. `OnePush.start(...)` is called in `Application.onCreate`. A message can wake the app process in the background, with no screen open.
2. Every received message reaches the SDK: you use `OnePushMessagingService`, or your own service calls `OnePush.handle(message.data)` for every message (3.3).

If you turn it on without meeting both, a notification with buttons is not shown in the background at all. An app that has not turned it on keeps getting the notification as before, without buttons. Notifications without buttons are not affected.

Taps need no new code: the body and every button open your launcher activity, the `OnePush.handleIntent(intent)` call from 3.4 reports the tapped button and calls `onLink` with the button's link. `link.buttonId` tells which button it was; if the button has no link of its own you get the notification's link.

Not measured on a real Android device yet.

## 4. Flutter and React Native

**Status:** the bridges are written, not built. Setup notes: [Flutter](../flutter/onepush_flutter/README.md), [React Native](../react-native/onepush-react-native/README.md). The bridges call the native cores; on iOS the notification extension (2.6) is still added as a native target.

## 5. Verifying the integration

The wizard's "verify with a device" step measures three things in order:

1. **Device seen.** Open the app on a test device; the device appears in the panel.
2. **Test notification delivered.** Send a test notification from the panel.
3. **Open received.** Tap the notification.

The app is not moved to the first tier until all three are green. Also try:

- Send a notification with the app fully closed; if the delivery receipt arrives, the notification extension works.
- Send a notification from the other provider as well; check that the two do not break each other.
- Tap a notification with a link; check that `onLink` opens the right screen.

**Environment.** The SDK reports the build environment itself: `debug`, `test` (TestFlight) or `production`. Every send in the panel picks a target environment; a test send does not reach the production audience. A device installed through TestFlight is in the **test** environment.

## 6. Sending from your server

The brand's server sends a notification to a single user (order status, cart reminder, price drop). These sends do not go through the approval flow.

**Prerequisite:** the app must be at Tier 3. At a lower tier a request only reaches devices named as test devices in the panel; for a production device the server returns `409 kademe`.

### 6.1 Request

```bash
curl -X POST https://one.adventuredigital.com/push/v1/send \
  -H "X-One-App-Key: <app key>" \
  -H "Authorization: Bearer <server key>" \
  -H "Content-Type: application/json" \
  -d '{
    "user_id": "u-12345",
    "label": "order_shipped",
    "content": {"en": {"title": "Your order is on its way", "body": "{product|Your order} has shipped"}},
    "variables": {"product": "Blue jacket"},
    "screen": {"key": "order", "value": "98765"},
    "request_id": "order-98765-shipped"
  }'
```

| Field | Rule |
|---|---|
| `user_id` or `token` | Exactly one. `user_id` is the value the app passed to `OnePush.setUserId`; the message goes to the user's devices with permission in that environment (at most 10, newest first). |
| `label` | Required. The kind of send; it becomes a breakdown in reports. Letters, digits, underscore, hyphen; at most 40 characters. |
| `content` | Required. `{language: {title, body, image}}`. Title at most 120, body at most 400 characters. The content matching the subscriber's language is used. |
| `default_language` | Required when there is more than one language. |
| `variables` | `{name: value}`, at most 20. Written into `{name}` or `{name\|fallback}` fields in the text. A field without a value is filled from the subscriber's SDK attribute; if that is missing too, the fallback text is used. A field without a value and without a fallback makes the request fail with `400`. |
| `screen` or `link` | Exactly one. `screen`: `{key, value}`, the key of a screen approved in the panel. `link`: a full address. |
| `ttl_hours` | Optional, 1–672. If the notification has not arrived within this time it is not shown. |
| `environment` | `production` (default) or `test`. TestFlight and debug devices are in the `test` environment. |
| `request_id` | Optional, at most 64 characters (letters, digits, `. _ : -`). A second request with the same value is not sent. Use the same value when you retry. |

The body may not contain fields other than the ones in this table (`400`).

### 6.2 Response

```json
{"ok": true, "gonderilen": 1, "tekrar": 0,
 "sonuclar": [{"push_id": "…", "platform": "ios", "sinif": "ok"}]}
```

Response field names are Turkish: `gonderilen` (sent), `tekrar` (duplicates not sent again), `sonuclar` (results), `sinif` (class), `hata` (error message), `kod` (error code).

`sinif` values: `ok` (Firebase accepted it), `token_gecersiz` (the device registration was dropped), `izin_yok` (the service account has no send permission), `hata` (error).

| HTTP | `kod` | Meaning |
|---|---|---|
| 200 | | Sent to at least one device, or the request had been sent before (`tekrar`). |
| 400 | `gecersiz` | The body breaks a rule; the `hata` field says which. |
| 401 | `app_key_yok`, `sunucu_anahtari_yok` | A header is missing. |
| 403 | `app_key_gecersiz`, `sunucu_anahtari_gecersiz` | The key was not recognised. |
| 404 | `alici_yok` | The user has no registered device with notification permission in that environment. |
| 409 | `kademe` | The app is not at Tier 3 and the recipient is not a named test device. |
| 429 | `hiz_siniri` | The limit of 600 messages per minute per app was exceeded. Retry after a minute. |
| 502 | | Could not be sent to any device; `sonuclar` carries the reason for each device. |

### 6.3 Batch request

`POST /push/v1/send-batch`, same headers. At most 100 messages in one request:

```json
{
  "defaults": {"label": "price_drop", "content": {"en": {"title": "Price drop", "body": "{product|An item} is on sale"}}},
  "messages": [
    {"user_id": "u-1", "variables": {"product": "Sneakers"}, "request_id": "pd-1"},
    {"user_id": "u-2"}
  ]
}
```

- `defaults` holds the shared fields. A message's own field overrides the shared one; `variables` are merged. `user_id`, `token` and `request_id` cannot be shared.
- Every message gets its own result (`sonuclar[i].index`, `http`, and the fields of the single response). One message failing does not stop the others.
- Every message counts separately against the rate limit. Once the limit is reached the remaining messages are not sent and come back with `429 hiz_siniri`.
- HTTP status: 200 if at least one message was accepted, 422 if none was, 400 if the body structure is broken.
- Sending is synchronous: the response returns after the messages have been handed to Firebase.

## 7. Events for automation

Automation rules set up in the panel watch the events the app sends with `track`. The only work on the app side is to send events with the right names and fields.

| Rule type | What the app must send |
|---|---|
| Send when an event arrives (added to cart, no purchase within 60 minutes) | The trigger event and the cancel event (`add_to_cart`, `purchase`) |
| Condition on an event field (amount at least 500) | The field present in the event, the number written with a dot decimal |
| Writing an event field into the text (product name) | The field present in the event |
| Opening the product screen with an event field | The field value following the screen value rules (2.7) |
| Send when an event has not arrived for N days | The event sent regularly. For "has not opened the app", `one_app_open` (SDK 0.4.0 sends it by itself) |

Keep your event dictionary (names and fields) written down in one place and share it with the panel team.

## 8. Data the SDK sends

**On registration:** FCM token, platform, language, time zone, app version, OS version, device model, build environment, consent state, notification permission state, SDK version, the declared screen list. If provided: user id, attributes, tags, Firebase Analytics app instance id.

**In events:** event type (delivered, opened, dismissed, `track`), notification id, event name and fields, time, environment, tapped button.

The SDK does not read the advertising id (IDFA / GAID), location, contacts or any other data of the app. Retention and data processing terms are in the data annex of the contract.

## 9. Troubleshooting

| Symptom | Where to look |
|---|---|
| The device does not appear in the panel | Is an FCM token arriving (APNs key in Firebase, Push Notifications capability). Is the app key correct. Does the package name match the wizard (`403 paket_uyusmuyor`). |
| Notifications arrive but no delivery receipt (iOS) | Is the notification extension installed, is the extension target linked to the `OnePush` product, is `OnePushAppKey` in the app's Info.plist. |
| No image or buttons (iOS) | Same: the notification extension. |
| No buttons (Android) | Is `drawNotifications = true` set, and is that build on the device (the registration carries this). Is the SDK 0.5.0 or later. |
| A notification with buttons never arrives while the app is closed (Android) | Is `OnePush.start` in `Application.onCreate`; does the messaging service pass every message to `OnePush.handle` (3.6). |
| The permission answer reaches the panel late | Is `OnePush.refreshPermissionStatus()` called in the permission request's completion handler. |
| A screen cannot be picked in a campaign | The screen may be waiting for approval in the panel. Does that app version declare the screen. |
| Tapping a link does not open the screen | Was the `onLink` hook set after `start`. Is the target kept during a cold start. |
| Server send returns `404 alici_yok` | Did the app pass the same value to `setUserId`. If the device was installed through TestFlight, does the request carry `"environment": "test"`. The user may have turned notifications off. |
| Server send returns `409 kademe` | The app is not at Tier 3; name the recipient device as a test device in the panel. |
| An automation rule never fires | Is the event name exactly the one in the rule. Is the field used in a condition present in the event (the rule's detail shows the "condition could not be measured" count). |
