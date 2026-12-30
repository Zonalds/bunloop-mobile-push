// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BunloopMobilePush",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "BunloopMobilePush", targets: ["BunloopMobilePush"])],
    targets: [.target(name: "BunloopMobilePush", resources: [.process("PrivacyInfo.xcprivacy")])]
)
