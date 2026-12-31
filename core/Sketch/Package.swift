// swift-tools-version:5.10
// GeoSketch 图形和配图互相转换。单独成包：几何内核由 GeoSketch 维护，还用着完整的 Foundation，不让它牵连核心
import PackageDescription

let package = Package(
    name: "EduSketch",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "EduCore", path: "..")],
    targets: [
        // 从 GeoSketch 原样复制，只在那边改，版本见 几何内核版本.txt
        .target(name: "GeoKernel"),
        .target(name: "EduSketch", dependencies: ["GeoKernel", .product(name: "EduModel", package: "EduCore")]),
        .testTarget(name: "EduSketchTests", dependencies: ["EduSketch", "GeoKernel", .product(name: "EduModel", package: "EduCore"), .product(name: "HostMac", package: "EduCore")]),
    ]
)
