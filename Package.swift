// swift-tools-version: 6.0
import PackageDescription

let sherpaLibDir = "\(Context.packageDirectory)/Vendor/sherpa-onnx-v1.13.8-osx-arm64-shared-no-tts-lib/lib"

let sharedFrameworks: [LinkerSetting] = [
    .linkedFramework("AppKit"),
    .linkedFramework("SwiftUI"),
    .linkedFramework("QuartzCore"),
    .linkedFramework("CoreGraphics"),
    .linkedFramework("AVFoundation"),
    .linkedFramework("CoreAudio"),
    .linkedFramework("AudioToolbox"),
    .linkedFramework("IOKit"),
    .linkedFramework("Speech"),
    .linkedFramework("ApplicationServices"),
    .linkedFramework("Carbon"),
    .linkedFramework("Security"),
    .linkedFramework("Vision"),
    .linkedFramework("CoreImage"),
    .linkedFramework("ImageIO")
]

let package = Package(
    name: "TypeZero",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "TypeZero", targets: ["TypeZero"])
    ],
    targets: [
        .target(
            name: "CSherpaOnnx",
            path: "Sources/CSherpaOnnx",
            publicHeadersPath: "include"
        ),
        .target(
            name: "TypeZeroKit",
            dependencies: ["CSherpaOnnx"],
            path: "Sources/TypeZero",
            resources: [
                .copy("Resources/Localization")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-warnings-as-errors"])
            ],
            linkerSettings: sharedFrameworks
        ),
        .executableTarget(
            name: "TypeZero",
            dependencies: ["TypeZeroKit", "CSherpaOnnx"],
            path: "Sources/TypeZeroAppMain",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-warnings-as-errors"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(sherpaLibDir)",
                    "-lsherpa-onnx-c-api",
                    "-lonnxruntime",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"
                ])
            ] + sharedFrameworks
        ),
        .testTarget(
            name: "TypeZeroTests",
            dependencies: ["TypeZeroKit", "CSherpaOnnx"],
            path: "Tests/TypeZeroTests",
            exclude: ["__Snapshots__"],
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(["-warnings-as-errors"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(sherpaLibDir)",
                    "-lsherpa-onnx-c-api",
                    "-lonnxruntime",
                    "-Xlinker", "-rpath", "-Xlinker", sherpaLibDir
                ])
            ] + sharedFrameworks
        )
    ]
)
