// swift-tools-version: 6.2
import PackageDescription

let appInfoPlistPath = "Sources/LocalScreenAgentApp/Info.plist"

func embedInfoPlist(_ path: String) -> LinkerSetting {
    .unsafeFlags(
        [
            "-Xlinker",
            "-sectcreate",
            "-Xlinker",
            "__TEXT",
            "-Xlinker",
            "__info_plist",
            "-Xlinker",
            path,
        ],
        .when(platforms: [.macOS])
    )
}

let package = Package(
    name: "local-screen-agent",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(
            name: "local-screen-agent",
            targets: ["LocalScreenAgentApp"]
        ),
    ],
    targets: [
        .target(
            name: "LocalScreenAgentCore"
        ),
        .executableTarget(
            name: "LocalScreenAgentApp",
            dependencies: ["LocalScreenAgentCore"],
            exclude: ["Info.plist"],
            linkerSettings: [
                embedInfoPlist(appInfoPlistPath),
            ]
        ),
    ]
)
