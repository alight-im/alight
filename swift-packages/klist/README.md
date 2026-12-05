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

## Read a klist

```swift
import Klist

let manifest = try Klist.dictionary(at: URL(filePath: "App.klist"))
let bundleIdentifier = manifest["BundleIdentifier"] as? String
```

`Klist.dictionary` produces the same value shapes as property-list
deserialization: strings, numbers, booleans, dates, data, arrays and
dictionaries. The reader enforces the format rather than accepting whatever
XML the platform parser happens to decode: a `<klist version="1">` document
contains exactly one value, dictionary entries have unique keys, arrays do not
carry keys, numbers and dates use their specified spellings and booleans are
empty elements.

## Decode a typed manifest

```swift
struct AppManifest: Decodable {
  var bundleIdentifier: String
  var buildNumber: Int

  enum CodingKeys: String, CodingKey {
    case bundleIdentifier = "BundleIdentifier"
    case buildNumber = "BuildNumber"
  }
}

let data = try Data(contentsOf: URL(filePath: "App.klist"))
let manifest = try KlistDecoder().decode(AppManifest.self, from: data)
```

`KlistDecoder` decodes through Swift's `Codable` machinery. Missing keys decode
optional properties as nil, whole numbers decode into integer types they fit,
malformed input fails as a `KlistError` and type mismatches report the key
path that failed.

## Write a klist

```swift
let data = try Klist.data(from: [
  "BundleIdentifier": "com.example.app",
  "BuildNumber": 412,
  "SupportsMultipleWindows": true,
])
try Klist.write([
  "BundleIdentifier": "com.example.app",
  "BuildNumber": 412,
], to: URL(filePath: "App.klist"))
```

The writer emits canonical XML: dictionary keys sort, the five format entities
are escaped, numbers use positional decimal rather than exponent notation and
booleans are empty elements. `write` atomically replaces the destination so an
interrupted package build cannot leave half a settings document behind. Values
outside the format — nil, nonfinite numbers, fractional-second dates and types
other than strings, numbers, booleans, dates, data, arrays and dictionaries —
fail rather than being lossily converted.

## Encode a typed manifest

```swift
struct SDKSettings: Codable {
  var canonicalName: String
  var moduleOverlay: Bool

  enum CodingKeys: String, CodingKey {
    case canonicalName = "CanonicalName"
    case moduleOverlay = "KiosModuleOverlay"
  }
}

let data = try KlistEncoder().encode(SDKSettings(
  canonicalName: "kios",
  moduleOverlay: true
))
```

`KlistEncoder` uses the same value elements as the reader. `Date` and `Data`
retain their native element types, integer widths keep their exact values and
the keyed root matches the manifests KCode and packaging consume.
