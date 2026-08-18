// swift-tools-version:6.1

import PackageDescription

let package = Package(
    name: "AShellSSHServerHarness",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ashell-ssh-harness", targets: ["AShellSSHServerHarness"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.101.3"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.13.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1"),
    ],
    targets: [
        .executableTarget(
            name: "AShellSSHServerHarness",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
