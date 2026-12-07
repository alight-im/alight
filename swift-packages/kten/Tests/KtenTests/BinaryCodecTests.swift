import Foundation
import Kten
import Testing

@Suite("Kten binary codec")
struct BinaryCodecTests {
  private struct Record: Codable, Equatable {
    enum Kind: Codable, Equatable {
      case note(String)
      case count(Int, label: String?)
    }

    var name: String
    var tags: [String]
    var kind: Kind
    var bytes: Data
    var ratio: Double
    var flag: Bool
  }

  @Test func aRecordWithStringsArraysObjectsAndBytesRoundTrips() throws {
    let record = Record(
      name: "héllo", tags: ["a", "bb", ""], kind: .count(3, label: "three"), bytes: Data([0, 1, 255]), ratio: -0.25, flag: true)
    let data = try KtenEncoder().encode(record)
    #expect(try KtenDecoder().decode(Record.self, from: data) == record)
  }

  private class Base: Codable {
    let id: Int
    init(id: Int) { self.id = id }
  }

  /// Encodes its superclass through `superEncoder()`, under keys that have
  /// no `super` case — the shape synthesized `CodingKeys` always have.
  private final class Derived: Base {
    let name: String
    enum CodingKeys: String, CodingKey { case name }

    init(id: Int, name: String) {
      self.name = name
      super.init(id: id)
    }

    required init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      name = try container.decode(String.self, forKey: .name)
      try super.init(from: container.superDecoder())
    }

    override func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(name, forKey: .name)
      try super.encode(to: container.superEncoder())
    }
  }

  @Test func aSuperclassRoundTripsThroughTheSuperDecoder() throws {
    let data = try KtenEncoder().encode(Derived(id: 7, name: "seven"))
    let decoded = try KtenDecoder().decode(Derived.self, from: data)
    #expect(decoded.id == 7)
    #expect(decoded.name == "seven")
  }

  @Test func lengthsOfEveryVarintWidthRoundTrip() throws {
    for count in [0, 1, 127, 128, 300, 16_383, 16_384, 70_000] {
      let value = KtenValue.string(String(repeating: "x", count: count))
      #expect(try KtenBinaryCodec.decode(KtenBinaryCodec.encode(value)) == value)
    }
  }

  @Test func aLengthIsOneVarintByteBelow128() throws {
    let data = try KtenBinaryCodec.encode(.string("abc"))
    // Magic and version, the string tag, one length byte, three UTF-8 bytes.
    #expect(Array(data) == [0x4b, 0x54, 0x45, 0x4e, 1, 6, 3, 0x61, 0x62, 0x63])
  }

  /// A volume's file index holds hundreds of thousands of entries: a long
  /// array of objects and an object of as many members both come back whole
  /// and in order.
  @Test func aDocumentOfManyMembersRoundTrips() throws {
    var entries: [KtenValue] = []
    var byPath: [String: KtenValue] = [:]
    for index in 0 ..< 50_000 {
      let entry = KtenValue.object(["path": .string("files/\(index)"), "size": .unsigned(UInt64(index)), "chunks": .array([.string("c\(index)")])])
      entries.append(entry)
      byPath["files/\(index)"] = entry
    }
    let document = KtenValue.object(["entries": .array(entries), "byPath": .object(byPath)])
    #expect(try KtenBinaryCodec.decode(KtenBinaryCodec.encode(document)) == document)
  }
}
