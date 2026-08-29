// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Friday",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SMCKit", path: "Sources/SMCKit"),
        .target(name: "FridayMetrics", dependencies: ["SMCKit"], path: "Sources/FridayMetrics"),
        .target(
            name: "FridayCore",
            dependencies: ["SMCKit", "FridayMetrics"],
            path: "Sources/FridayCore"
        ),
        .executableTarget(
            name: "Friday",
            dependencies: ["SMCKit", "FridayMetrics", "FridayCore"],
            path: "Sources/Friday"
        ),
        .executableTarget(
            name: "FridayFanHelper",
            dependencies: ["SMCKit"],
            path: "Sources/FridayFanHelper"
        ),
        .executableTarget(
            name: "FridayProbe",
            dependencies: ["SMCKit", "FridayMetrics", "FridayCore"],
            path: "Sources/FridayProbe"
        )
    ]
)
