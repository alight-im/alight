import Foundation
import Testing
@testable import Klist

@Suite("Klist decoding")
struct KlistTests {
  /// The format's specimen: every value type, nesting and comments.
  static let specimen = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <klist version="1">
    <dict>
        <string key="BundleIdentifier">com.kira-lang.harmony</string>
        <number key="BuildNumber">412</number>
        <number key="Mask">0xFF000000</number>
        <number key="Scale">0.75</number>
        <true key="SupportsMultipleWindows"/>
        <false key="Hidden"/>
        <date key="BuildDate">2026-10-05T14:30:00Z</date>
        <!-- Comments may stand between elements. -->
        <array key="SupportedPlatforms">
            <string>iOS</string>
            <string>Tessera &amp; co</string>
        </array>
        <array key="DocumentTypes">
            <dict>
                <string key="Extension">klist</string>
            </dict>
        </array>
        <data key="IconHash">3q2+7w==</data>
    </dict>
    </klist>
    """.utf8)

  @Test func decodesEveryValueType() throws {
    let dict = try Klist.dictionary(data: Self.specimen)
    #expect(dict["BundleIdentifier"] as? String == "com.kira-lang.harmony")
    #expect(dict["BuildNumber"] as? NSNumber == 412)
    #expect(dict["Mask"] as? NSNumber == 0xFF000000)
    #expect(dict["Scale"] as? NSNumber == 0.75)
    #expect(dict["SupportsMultipleWindows"] as? Bool == true)
    #expect(dict["Hidden"] as? Bool == false)
    #expect(dict["BuildDate"] as? Date
            == ISO8601DateFormatter().date(from: "2026-10-05T14:30:00Z"))
    #expect(dict["SupportedPlatforms"] as? [String] == ["iOS", "Tessera & co"])
    #expect(dict["IconHash"] as? Data == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    let documents = try #require(dict["DocumentTypes"] as? [[String: Any]])
    #expect(documents.first?["Extension"] as? String == "klist")
  }

  @Test func rejectsMalformedInput() {
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Data("<notxml/>".utf8))
    }
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Data("""
        <klist version="1"><dict><string>keyless</string></dict></klist>
        """.utf8))
    }
  }
}

/// Typed decoding over the same reader.
@Suite("Klist typed decoding")
struct KlistDecoderTests {
  struct Manifest: Decodable, Equatable {
    var name: String
    var build: Int
    var scale: Double
    var platforms: [String]
    var hidden: Bool
    var missing: String?

    enum CodingKeys: String, CodingKey {
      case name = "BundleIdentifier", build = "BuildNumber", scale = "Scale", platforms = "SupportedPlatforms"
      case hidden = "Hidden", missing = "Missing"
    }
  }

  @Test func decodesTypesFromTheSpecimen() throws {
    let manifest = try KlistDecoder().decode(Manifest.self, from: KlistTests.specimen)
    #expect(manifest == Manifest(
      name: "com.kira-lang.harmony", build: 412, scale: 0.75, platforms: ["iOS", "Tessera & co"], hidden: false,
      missing: nil))
  }
}
