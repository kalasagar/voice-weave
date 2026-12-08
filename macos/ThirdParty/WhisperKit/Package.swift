// swift-tools-version: 5.10
// Sources are pinned to argmax-oss-swift revision 9f99b5cb6a907730543823ad271b82532782a899.
import PackageDescription

let package = Package(
  name: "VoiceWeaveWhisperKit",
  platforms: [.macOS(.v14)],
  products: [.library(name: "WhisperKit", targets: ["WhisperKit"])],
  targets: [
    .target(name: "ArgmaxCore"),
    .target(name: "WhisperKit", dependencies: ["ArgmaxCore"]),
  ],
  swiftLanguageVersions: [.v5]
)
