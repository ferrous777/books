// swift-tools-version: 6.2
// Temporary: compiles and tests the search code against the real SwiftUIKit, with stand-ins
// for the app types it uses. Removed before merging.
import PackageDescription

let package = Package(
    name: "SearchCheck",
    platforms: [.iOS(.v26)],
    dependencies: [.package(url: "https://github.com/ferrous777/SwiftUIKit.git", branch: "master")],
    targets: [
        .target(name: "Books", dependencies: ["SwiftUIKit"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "BooksTests", dependencies: ["Books"], swiftSettings: [.swiftLanguageMode(.v6)])
    ]
)
