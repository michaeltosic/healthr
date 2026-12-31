// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "healthrModel",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "healthr", targets: ["healthr"])],
    targets: [
        .target(name: "healthr", path: "healthr", exclude: ["healthrApp.swift", "HostViews.swift", "AgentViews.swift", "ProfileViews.swift", "NumberViews.swift", "healthr.entitlements", "GoalViews.swift", "BlockViews.swift", "WidgetShared.swift", "WidgetFeed.swift", "MealViews.swift", "Camera.swift", "GrabShortcut.swift", "MealReminders.swift", "Info.plist", "SampleMeal.jpg", "Assets.xcassets", "PrivacyInfo.xcprivacy"], resources: [.copy("bls.tsv"), .copy("food_rules.json")]),
        .testTarget(name: "healthrTests", dependencies: ["healthr"], path: "healthrTests")
    ]
)
