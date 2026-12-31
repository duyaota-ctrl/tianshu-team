// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TianshuTeam",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TianshuTeam", targets: ["Desktop"]),
        .executable(name: "tianshu", targets: ["CLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0")
    ],
    targets: [
        .target(name: "TianshuCore"),
        .executableTarget(name: "Desktop", dependencies: [
            "TianshuCore", .product(name: "SwiftTerm", package: "SwiftTerm")
        ]),
        .executableTarget(name: "CLI", dependencies: ["TianshuCore"]),
    ],
    swiftLanguageModes: [.v5]
)
