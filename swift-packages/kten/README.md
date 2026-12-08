# Kten

Kten is a Swift 6 package for typed binary values and `Codable` persistence. It
encodes Swift models directly through `Encoder` and `Decoder`; it does not use
JSON as an intermediate representation.

## Add Kten to a package

```swift
dependencies: [
  .package(path: "../kten")
],
targets: [
  .target(dependencies: [.product(name: "Kten", package: "kten")])
]
```

The complete guide is `../../docs/swift-packages/Sources/SwiftPackagesDocumentation/KtenGuide.swift`.
