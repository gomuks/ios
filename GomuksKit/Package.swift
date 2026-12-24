// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "GomuksKit",
	platforms: [.iOS(.v26), .macOS(.v26)],
	products: [
		.library(name: "GomuksKit", targets: ["GomuksKit"]),
	],
	targets: [
		.target(
			name: "CZstd",
			exclude: ["LICENSE", "README.md"],
			cSettings: [.define("ZSTD_DISABLE_ASM")]
		),
		.target(name: "GomuksKit", dependencies: ["CZstd"], resources: [.process("Resources")]),
		.testTarget(name: "GomuksKitTests", dependencies: ["GomuksKit"], resources: [.copy("Resources")]),
	]
)
