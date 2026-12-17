// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "zdraft",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ZDraftCore", targets: ["ZDraftCore"]),
        .executable(name: "zdraft", targets: ["ZDraft"]),
        .executable(name: "ZDraftSmokeTests", targets: ["ZDraftSmokeTests"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21")
    ],
    targets: [
        .target(
            name: "ZDraftCore",
            dependencies: ["ZIPFoundation"],
            path: "Sources/ZDraftCore",
            resources: [.copy("../../writing-prompts.json")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "EvaluationSupport",
            dependencies: ["ZDraftCore"],
            path: "Tests/EvaluationSupport"
        ),
        .executableTarget(
            name: "ZDraft",
            dependencies: ["ZDraftCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/ZDraft",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(
            name: "ZDraftInlineTests",
            dependencies: ["ZDraft"],
            path: "Tests/ZDraftInlineTests"
        ),
        .executableTarget(
            name: "ZDraftSmokeTests",
            dependencies: ["ZDraftCore", "EvaluationSupport"],
            path: "Tests/ZDraftSmokeTests"
        ),
        .testTarget(
            name: "ZDraftAppTests",
            dependencies: ["ZDraft", "ZIPFoundation"],
            path: "Tests/ZDraftAppTests"
        )
    ]
)
