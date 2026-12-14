// swift-tools-version: 6.0
// Runtime proof for Copy as Rich Text (scrub-callers-01): the system HTML importer must make no request
// for anything RichCopyHTML produced. Separate package so the app's Package.swift is untouched; its
// CedricCore is a symlink to the app's Sources/CedricCore. See README.md here.
import PackageDescription
let package = Package(
    name: "Probe",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "CedricCore"),
        .target(name: "ProbeKit", dependencies: ["CedricCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "probe-mac", dependencies: ["ProbeKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "ProbeTests", dependencies: ["ProbeKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
