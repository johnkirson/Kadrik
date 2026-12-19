// swift-tools-version: 5.9
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Kadrik",
    platforms: [.iOS("17.0")],
    products: [
        .iOSApplication(
            name: "Kadrik",
            targets: ["AppModule"],
            bundleIdentifier: "studio.kadrik.playground",
            displayVersion: "1.2",
            bundleVersion: "3",
            appIcon: .placeholder(icon: .pencil),
            accentColor: .presetColor(.green),
            supportedDeviceFamilies: [.pad],
            supportedInterfaceOrientations: [
                .landscapeLeft, .landscapeRight, .portrait, .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ],
            capabilities: [
                .camera(purposeString: "Кадрик использует камеру для покадровой съёмки мультфильма.")
            ]
        )
    ],
    targets: [
        .executableTarget(name: "AppModule", path: ".", resources: [.process("Examples")])
    ],
    swiftLanguageVersions: [.v5]
)
