// swift-tools-version:5.9
// Ad Venture One Push — KÖK paket. Uygulama SDK'yı depo adresiyle ekler
// (Xcode > Add Package Dependencies > https://github.com/Ad-Venture-Digital/one-push-sdk).
// Swift Package Manager uzak depoda Package.swift'i yalnız KÖKTE arar; ios/ ve
// ios-firebase/ altındaki paketler geliştirme içindir (çekirdek orada Firebase'siz,
// Xcode'suz derlenip sınanır) ve adresle eklenemez. Bu dosya aynı kaynakları iki
// ürün olarak sunar; kaynak kopyası yoktur.
//
//   OnePush          çekirdek (Firebase'e bağlı değil)
//   OnePushFirebase  FCM token + GA4 köprüsü (uygulamada Firebase zaten varsa)
import PackageDescription

let package = Package(
    name: "one-push-sdk",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "OnePush", targets: ["OnePush"]),
        .library(name: "OnePushFirebase", targets: ["OnePushFirebase"]),
    ],
    dependencies: [
        .package(url: "https://github.com/firebase/firebase-ios-sdk.git", from: "11.0.0"),
    ],
    targets: [
        .target(name: "OnePush", path: "ios/Sources/OnePush"),
        .target(
            name: "OnePushFirebase",
            dependencies: [
                "OnePush",
                .product(name: "FirebaseMessaging", package: "firebase-ios-sdk"),
                .product(name: "FirebaseAnalytics", package: "firebase-ios-sdk"),
            ],
            path: "ios-firebase/Sources/OnePushFirebase"),
    ],
    swiftLanguageVersions: [.v5]
)
