// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "healthrModel",
    products: [.library(name: "healthr", targets: ["healthr"])],
    targets: [
        .target(name: "healthr", path: "healthr", exclude: ["healthrApp.swift"]),
        .testTarget(name: "healthrTests", dependencies: ["healthr"], path: "healthrTests")
    ]
)
