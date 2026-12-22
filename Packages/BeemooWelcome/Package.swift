// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BeemooWelcome",
    platforms: [.iOS(.v18)],
    products: [.library(name: "BeemooWelcome", targets: ["BeemooWelcome"])],
    targets: [
        .target(
            name: "BeemooWelcome",
            path: "iOS",
            resources: [
                .copy("Beemoo.usdz"),
                .copy("Idle.json"),
                .copy("IdleFrames"),
                .copy("Skeleton.json"),
                .copy("Welcome.json"),
                .copy("Welcome.wav"),
                .copy("WelcomeFrames"),
                .copy("WelcomePoster.png")
            ]
        )
    ]
)
