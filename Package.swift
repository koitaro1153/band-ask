// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BandAsk",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "AskCore", targets: ["AskCore"]),
        .library(name: "AskLink", targets: ["AskLink"])
    ],
    dependencies: [
        // 認証と通信は turnbitmoto-band のパッケージを使う（Apache-2.0）。版は固定する。
        .package(url: "https://github.com/koitaro1153/turnbitmoto-band.git",
                 revision: "bba826595adad3a392aa0f850bb55b840f6868c1")
    ],
    targets: [
        .target(name: "AskCore"),
        .target(name: "AskLink", dependencies: [
            "AskCore",
            .product(name: "TurnBitMotoBand", package: "turnbitmoto-band")
        ]),
        .testTarget(name: "AskCoreTests", dependencies: ["AskCore"]),
        .testTarget(name: "AskLinkTests", dependencies: [
            "AskLink", "AskCore",
            .product(name: "TurnBitMotoBand", package: "turnbitmoto-band")
        ])
    ]
)
