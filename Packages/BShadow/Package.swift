// swift-tools-version: 5.9
// BShadow — 影子功能模块（逆向自 InPlayer/短剧之家，完全隔离于 STV 本体）
//
// 规则：
// 1. 本 Package 不 import 任何 STV 模块；需要宿主能力时一律通过 BShadowHost 协议注入。
// 2. 所有功能必须在 BShadowGate 开关开启后才生效；关闭时零注册、零网络、零副作用。
// 3. 资源（着色器等）全部走本包 bundle，不与宿主资源目录共享文件名。
import PackageDescription

let package = Package(
    name: "BShadow",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "BShadow", targets: ["BShadow"])
    ],
    targets: [
        .target(
            name: "BShadow",
            resources: [
                .process("Shaders")
            ]
        ),
        .testTarget(
            name: "BShadowTests",
            dependencies: ["BShadow"]
        )
    ]
)
