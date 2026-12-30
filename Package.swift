// swift-tools-version:5.6
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "TransloaditKit",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "TransloaditKit",
            targets: ["TransloaditKit"]),
    ],
    dependencies: [
        // Dependencies declare other packages that this package depends on.
        .package(url: "https://github.com/tus/TUSKit", exact: "3.6.0")
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages this package depends on.
        .target(
            name: "TransloaditKit",
            dependencies: ["TUSKit"],
            resources: [.copy("PrivacyInfo.xcprivacy")]),
        .testTarget(
            name: "TransloaditKitTests",
            dependencies: ["TransloaditKit"]),
    ]
)
