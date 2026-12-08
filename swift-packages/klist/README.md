# Klist

Klist is a Swift 6 package that reads and writes `.klist` files, the typed XML
settings format used by KCode and application packaging. It has no dependencies
beyond Foundation and uses FoundationXML on Linux.

## Add Klist to a package

```swift
dependencies: [
  .package(path: "../klist")
],
targets: [
  .target(dependencies: [.product(name: "Klist", package: "klist")])
]
```

The complete guide is `../../docs/swift-packages/Sources/SwiftPackagesDocumentation/KlistGuide.swift`.
