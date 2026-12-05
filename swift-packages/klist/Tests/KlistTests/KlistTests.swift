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

  /// Wraps one top-level value in the document root.
  private static func document(_ value: String) -> Data {
    Data("<klist version=\"1\">\(value)</klist>".utf8)
  }

  @Test func rejectsAnEmptyDocumentAndRepeatedTopLevelValues() {
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Data("<klist version=\"1\"></klist>".utf8))
    }
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("<dict/><dict/>"))
    }
  }

  @Test func rejectsATopLevelArrayForTheDictionaryAPI() {
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("<array><string>one</string></array>"))
    }
  }

  @Test func rejectsDuplicateKeysInOneDictionary() {
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("""
        <dict><string key="Name">first</string><string key="Name">second</string></dict>
        """))
    }
  }

  @Test func allowsTheSameKeyInSeparateDictionaries() throws {
    let dict = try Klist.dictionary(data: Self.document("""
      <dict>
        <dict key="First"><string key="Name">first</string></dict>
        <dict key="Second"><string key="Name">second</string></dict>
      </dict>
      """))
    let first = try #require(dict["First"] as? [String: Any])
    let second = try #require(dict["Second"] as? [String: Any])
    #expect(first["Name"] as? String == "first" && second["Name"] as? String == "second")
  }

  @Test func acceptsTheFormatsNumberSpellings() throws {
    let dict = try Klist.dictionary(data: Self.document("""
      <dict>
        <number key="Decimal">-412</number>
        <number key="Signed">+412</number>
        <number key="Fraction">-0.75</number>
        <number key="Hex">0xff00FF</number>
      </dict>
      """))
    #expect(dict["Decimal"] as? NSNumber == -412
      && dict["Signed"] as? NSNumber == 412
      && dict["Fraction"] as? NSNumber == -0.75
      && dict["Hex"] as? NSNumber == 0xff00FF)
  }

  @Test func rejectsNumbersOutsideTheFormatsGrammar() {
    for spelling in ["1e3", "0XFF", "0x", "0x123456789abcdef00", "1.", ".5", "-", "+", "1.2.3"] {
      #expect(throws: KlistError.self) {
        try Klist.dictionary(data: Self.document("<dict><number key=\"Number\">\(spelling)</number></dict>"))
      }
    }
  }

  @Test func rejectsTextInEmptyBooleanElements() {
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("<dict><true key=\"Flag\"> </true></dict>"))
    }
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("<dict><false key=\"Flag\">false</false></dict>"))
    }
  }

  @Test func acceptsARealLeapDay() throws {
    let dict = try Klist.dictionary(data: Self.document(
      "<dict><date key=\"Date\">2028-02-29T14:30:00Z</date></dict>"))
    #expect(dict["Date"] as? Date == ISO8601DateFormatter().date(from: "2028-02-29T14:30:00Z"))
  }

  @Test func rejectsNonUTCOrImpossibleDates() {
    for spelling in [
      "2026-10-05T14:30:00+01:00", "2026-10-05T14:30:00.000Z", "2026-02-30T14:30:00Z",
      "2026-10-05T24:30:00Z", "2026-10-05T14:30:60Z",
    ] {
      #expect(throws: KlistError.self) {
        try Klist.dictionary(data: Self.document("<dict><date key=\"Date\">\(spelling)</date></dict>"))
      }
    }
  }

  @Test func acceptsPaddedUnpaddedAndEmptyData() throws {
    let dict = try Klist.dictionary(data: Self.document("""
      <dict>
        <data key="Padded">3q2+7w==</data>
        <data key="Unpadded">AQID</data>
        <data key="Empty"></data>
      </dict>
      """))
    #expect(dict["Padded"] as? Data == Data([0xDE, 0xAD, 0xBE, 0xEF])
      && dict["Unpadded"] as? Data == Data([1, 2, 3])
      && dict["Empty"] as? Data == Data())
  }

  @Test func rejectsMalformedBase64Data() {
    for spelling in ["3q2+7w", "3q2+7w===", "3q2+ 7w==", "3q2+7w==00"] {
      #expect(throws: KlistError.self) {
        try Klist.dictionary(data: Self.document("<dict><data key=\"Data\">\(spelling)</data></dict>"))
      }
    }
  }

  @Test func rejectsBareTextAndUnknownAttributes() {
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("<dict>bare<string key=\"Name\">value</string></dict>"))
    }
    #expect(throws: KlistError.self) {
      try Klist.dictionary(data: Self.document("<dict><string key=\"Name\" extra=\"yes\">value</string></dict>"))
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

  @Test func booleansDoNotDecodeAsNumbers() {
    struct IntegerProbe: Decodable {
      var value: Int

      enum CodingKeys: String, CodingKey {
        case value = "Value"
      }
    }
    struct RealProbe: Decodable {
      var value: Double

      enum CodingKeys: String, CodingKey {
        case value = "Value"
      }
    }
    let trueData = Data("""
      <klist version="1"><dict><true key="Value"/></dict></klist>
      """.utf8)
    let falseData = Data("""
      <klist version="1"><dict><false key="Value"/></dict></klist>
      """.utf8)
    #expect(throws: DecodingError.self) {
      try KlistDecoder().decode(IntegerProbe.self, from: trueData)
    }
    #expect(throws: DecodingError.self) {
      try KlistDecoder().decode(RealProbe.self, from: falseData)
    }
  }

  @Test func numbersDoNotDecodeAsBooleans() {
    struct BooleanProbe: Decodable {
      var flag: Bool

      enum CodingKeys: String, CodingKey {
        case flag = "Flag"
      }
    }
    let data = Data("""
      <klist version="1"><dict><number key="Flag">1</number></dict></klist>
      """.utf8)
    #expect(throws: DecodingError.self) {
      try KlistDecoder().decode(BooleanProbe.self, from: data)
    }
  }
}

/// Writing property-list-shaped dictionaries as canonical klist documents.
@Suite("Klist writing")
struct KlistWriterTests {
  @Test func escapesTextAndKeysThroughARoundTrip() throws {
    let key = "Key & \"quotes\" 'apostrophe' <tag>"
    let value = "Value & \"quotes\" 'apostrophe' <tag>"
    let written = try Klist.data(from: [key: value])
    let decoded = try Klist.dictionary(data: written)
    #expect(decoded[key] as? String == value)
  }

  @Test func expandsExponentNotationIntoTheNumberGrammar() throws {
    let written = try Klist.data(from: ["Small": NSNumber(value: 0.0000001)])
    let text = String(decoding: written, as: UTF8.self)
    #expect(text.contains("<number key=\"Small\">0.0000001</number>"))
  }

  @Test func preservesFoundationBooleanObjects() throws {
    let written = try Klist.data(from: ["Flag": NSNumber(value: true)])
    let decoded = try Klist.dictionary(data: written)
    #expect(decoded["Flag"] as? Bool == true)
  }

  @Test func refusesAFractionalSecond() {
    #expect(throws: KlistError.self) {
      try Klist.data(from: ["Date": Date(timeIntervalSince1970: 1.5)])
    }
  }

  @Test func refusesAKeyThatXMLAttributeNormalizationWouldRewrite() {
    #expect(throws: KlistError.self) {
      try Klist.data(from: ["Line\nBreak": "value"])
    }
  }

  @Test func refusesAStringThatXMLLineEndNormalizationWouldRewrite() {
    #expect(throws: KlistError.self) {
      try Klist.data(from: ["Text": "line\r\nbreak"])
    }
  }
}

/// Typed encoding through Swift's Codable machinery.
@Suite("Klist typed encoding")
struct KlistEncoderTests {
  struct Nested: Codable, Equatable {
    var flags: [Bool]
    var byte: Int8
  }

  struct Manifest: Codable, Equatable {
    var name: String
    var build: UInt64
    var scale: Double
    var exact: Decimal
    var date: Date
    var digest: Data
    var nested: Nested

    enum CodingKeys: String, CodingKey {
      case name = "BundleIdentifier"
      case build = "BuildNumber"
      case scale = "Scale"
      case exact = "Exact"
      case date = "BuildDate"
      case digest = "IconHash"
      case nested = "Nested"
    }
  }

  @Test func typedEncodingRoundTripsEveryNativeValueType() throws {
    let exact = try #require(Decimal(string: "12345678901234567890.0625"))
    let manifest = Manifest(
      name: "com.kira-lang.harmony",
      build: 412,
      scale: 0.75,
      exact: exact,
      date: Date(timeIntervalSince1970: 1_782_653_400),
      digest: Data([0xDE, 0xAD, 0xBE, 0xEF]),
      nested: Nested(flags: [true, false], byte: -12)
    )
    let written = try KlistEncoder().encode(manifest)
    #expect(try KlistDecoder().decode(Manifest.self, from: written) == manifest)
  }

  @Test func stringKeyedDictionariesEncodeAsDictionaries() throws {
    let written = try KlistEncoder().encode(["Name": "value"])
    let decoded = try Klist.dictionary(data: written)
    #expect(decoded["Name"] as? String == "value")
  }

  @Test func typedEncodingRefusesANonfiniteNumber() {
    #expect(throws: EncodingError.self) {
      try KlistEncoder().encode(["Scale": Double.infinity])
    }
  }

  @Test func typedEncodingRefusesAFractionalSecondDate() {
    #expect(throws: EncodingError.self) {
      try KlistEncoder().encode(["BuildDate": Date(timeIntervalSince1970: 1.5)])
    }
  }
}
