import Foundation
import Testing

@testable import Acceptance

private func tarwinFile(_ path: String) -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
    .deletingLastPathComponent()  // tarwin
    .appendingPathComponent(path)
}

private func constants(in text: String) -> [String: UInt64] {
  var result: [String: UInt64] = [:]
  for line in text.components(separatedBy: .newlines) {
    guard let start = line.range(of: "public static let "),
      let typeSeparator = line.range(of: ": UInt"),
      let equals = line.range(of: "= ")
    else { continue }
    let name = String(line[start.upperBound..<typeSeparator.lowerBound])
    var valueText = String(line[equals.upperBound...])
    if let comment = valueText.range(of: " //") { valueText = String(valueText[..<comment.lowerBound]) }
    if valueText.hasPrefix("1 << "), let bit = UInt64(valueText.dropFirst(5)) {
      result[name] = 1 << bit
    } else if let value = UInt64(valueText) {
      result[name] = value
    }
  }
  return result
}

private func lowerFirst(_ name: String) -> String {
  name.prefix(1).lowercased() + name.dropFirst()
}

@Test func objectTypeDefinitionsMatchTarwinKindConstantsAndReserve17And18() throws {
  let text = try String(
    contentsOf: tarwinFile("tarwin-object/Sources/TarwinObject/ObjectKind.swift"), encoding: .utf8)
  let values = constants(in: text)
  #expect(objectTypeDefinitions.count == 32)
  #expect(Set(objectTypeDefinitions.map(\.code)).count == 32)
  for type in objectTypeDefinitions where type.disposition == "defined" {
    #expect(values[lowerFirst(type.name)] == UInt64(type.code), Comment(rawValue: type.name))
  }
  #expect(values["interrupt"] == 19)
  #expect(values["performanceSession"] == 31)
  #expect(objectTypeDefinitions.first { $0.code == 17 }?.disposition == "reserved-rejection")
  #expect(objectTypeDefinitions.first { $0.code == 18 }?.disposition == "reserved-rejection")
  // fence is Tarwin-private and deliberately outside the public normative
  // object-type definitions whose user-visible range ends at 31.
  #expect(values["fence"] == 32)
  #expect(!objectTypeDefinitions.contains { $0.code == 32 })
}

@Test func objectRightAndSignalDefinitionsAreSpecComplete() throws {
  let text = try String(
    contentsOf: tarwinFile("tarwin-object/Sources/TarwinObject/Rights.swift"), encoding: .utf8)
  let values = constants(in: text)
  #expect(objectRightDefinitions.count == 16)
  #expect(objectRightDefinitions.map(\.bit) == Array(0..<16))
  for right in objectRightDefinitions {
    #expect(values[lowerFirst(right.name)] == UInt64(1) << UInt64(right.bit), Comment(rawValue: right.name))
  }
  #expect(objectSignalDefinitions.map(\.bit) == [0, 1, 2, 3, 4, 5, 6, 24, 25, 26, 27, 28, 29, 30, 31])
  #expect(objectSignalDefinitions.map(\.name) == [
    "READABLE", "WRITABLE", "PEER_CLOSED", "SIGNALED", "TERMINATED", "ERROR", "OVERRUN",
    "USER_0", "USER_1", "USER_2", "USER_3", "USER_4", "USER_5", "USER_6", "USER_7",
  ])
  #expect(values["readable"] == 1)
  #expect(values["peerClosed"] == 4)
  #expect(values["user0"] == 1 << 24)
}

@Test func acceptanceDefinitionsEnumerateObjectTypesRightsAndSignals() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tyes\tno"))
  let rows = requiredDefinitions(ref, run: UUID()).components(separatedBy: "\n")
  #expect(rows.filter { $0.hasPrefix("object-type\t") }.count == objectTypeDefinitions.count)
  #expect(rows.filter { $0.hasPrefix("object-right\t") }.count == objectRightDefinitions.count)
  #expect(rows.filter { $0.hasPrefix("object-signal\t") }.count == objectSignalDefinitions.count)
  #expect(rows.contains("object-type\t17\tReserved17\treserved-rejection"))
  #expect(rows.contains("object-type\t31\tPerformanceSession\tdefined"))
  #expect(rows.contains("object-right\t15\tGrant\tenforce"))
  #expect(rows.contains("object-signal\t31\tUSER_7\tenforce"))
}
