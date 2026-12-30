// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DiguesBots",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "InteractiveTerminal", targets: ["InteractiveTerminal"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6")
    ],
    targets: [
        .target(
            name: "InteractiveTerminal",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ]
        )
    ]
)
