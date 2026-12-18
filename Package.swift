// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "AIConnect",
  platforms: [.iOS("17.4"), .macOS("14.4")],
  products: [.library(name: "AIConnect", targets: ["AIConnect"])],
  targets: [
    .target(name: "AIConnect"),
    .testTarget(name: "AIConnectTests", dependencies: ["AIConnect"]),
  ]
)
