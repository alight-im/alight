import Foundation
import PlatformDevices
import XCTest

/// Memory whose data window shows one of several banks, chosen by a
/// register, plus the firmware tables the machine holds.
private final class BankedHost: AMLHost, @unchecked Sendable {
  var selected: UInt8 = 0
  var banks = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 4)
  var memory: [UInt64: UInt8] = [:]
  var tables: [String: [UInt8]] = [:]
  func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
    guard space == 0, bytes == 1 else { return nil }
    if address == 0x100 { return UInt64(selected) }
    if (0x200..<0x210).contains(address) {
      return UInt64(banks[Int(selected & 3)][Int(address - 0x200)])
    }
    return UInt64(memory[address] ?? 0)
  }
  func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
    guard space == 0, bytes == 1 else { return false }
    if address == 0x100 {
      selected = UInt8(value & 0xff)
    } else if (0x200..<0x210).contains(address) {
      banks[Int(selected & 3)][Int(address - 0x200)] = UInt8(value & 0xff)
    } else {
      memory[address] = UInt8(value & 0xff)
    }
    return true
  }
  func supportsInterface(_ name: [UInt8]) -> Bool { false }
  func table(signature: [UInt8], oemID: [UInt8], oemTableID: [UInt8]) -> [UInt8]? {
    tables[String(decoding: signature, as: UTF8.self)]
  }
}

final class FirmwareTableTests: XCTestCase {
  private func loaded(
    _ body: [AML.Code], host: any AMLHost = AMLIsolatedHost(),
    file: StaticString = #filePath, line: UInt = #line
  ) -> AMLNamespace {
    let namespace = AMLNamespace(host: host)
    if case .failure(let error) = namespace.load(table: AML.table(body)) {
      XCTFail("load failed: \(error)", file: file, line: line)
    }
    return namespace
  }
  private func integer(_ namespace: AMLNamespace, _ path: String) -> UInt64? {
    if case .success(.integer(let value)) = namespace.evaluate(path) { return value }
    return nil
  }

  func testBankFieldsSelectTheirBankBeforeEveryAccess() {
    let host = BankedHost()
    host.banks[0][0] = 0x11
    host.banks[1][0] = 0x22
    host.banks[1][1] = 0x33
    let namespace = loaded(
      [
        AML.region("SELR", space: 0, base: 0x100, length: 1),
        AML.field("SELR", flags: 0x01, [("BANK", 8)]),
        AML.region("DATA", space: 0, base: 0x200, length: 16),
        AML.bankField("DATA", "BANK", 0, flags: 0x01, [("AAA0", 8)]),
        AML.bankField("DATA", "BANK", 1, flags: 0x01, [("AAA1", 8), ("BBB1", 4), ("CCC1", 4)]),
        AML.method("SET1", arguments: 1, [AML.store(AML.argument(0), AML.call("CCC1"))]),
      ], host: host)
    XCTAssertEqual(integer(namespace, "\\AAA1"), 0x22)
    XCTAssertEqual(integer(namespace, "\\AAA0"), 0x11)
    XCTAssertEqual(integer(namespace, "\\BBB1"), 0x3)
    // Another bank is selected when the write arrives; the field's own is
    // selected first and only its bits change.
    host.selected = 2
    XCTAssertNotNil(try? namespace.evaluate("\\SET1", arguments: [.integer(0xa)]).get())
    XCTAssertEqual(host.banks[1][1], 0xa3)
    XCTAssertEqual(host.banks[0], [0x11] + [UInt8](repeating: 0, count: 15))
    XCTAssertEqual(host.banks[2], [UInt8](repeating: 0, count: 16))
  }

  func testDataTableRegionsReadTheTableAndNothingElse() {
    let host = BankedHost()
    let payload = AML.table([[0xde, 0xad, 0xbe, 0xef]], signature: "OEM1")
    host.tables["OEM1"] = payload
    let namespace = loaded(
      [
        AML.dataTableRegion("TBL0", "OEM1", "", ""),
        AML.field("TBL0", flags: 0x01, [("SIGN", 32), (nil, 32 * 8), ("BODY", 32)]),
        AML.dataTableRegion("TBL1", "OEM9", "", ""),
        AML.field("TBL1", flags: 0x01, [("NONE", 8)]),
        AML.field("TBL0", flags: 0x01, [(nil, payload.count * 8), ("PAST", 8)]),
        AML.method("POKE", [AML.store(AML.integer(1), AML.call("BODY"))]),
      ], host: host)
    XCTAssertEqual(integer(namespace, "\\SIGN"), 0x314d_454f)
    XCTAssertEqual(integer(namespace, "\\BODY"), 0xefbe_adde)
    XCTAssertEqual(namespace.kind(of: "\\TBL1"), .region)
    XCTAssertEqual(namespace.evaluate("\\NONE").failure, .regionRefused("\\TBL1"))
    XCTAssertEqual(namespace.evaluate("\\PAST").failure, .regionRefused("\\TBL0"))
    XCTAssertEqual(namespace.evaluate("\\POKE").failure, .regionRefused("\\TBL0"))
    XCTAssertEqual(integer(namespace, "\\BODY"), 0xefbe_adde)
  }

  private func extra(_ value: UInt64) -> [UInt8] {
    AML.table(
      [
        AML.scope(
          "\\_SB_",
          [AML.device("NEW0", [AML.name("_HID", AML.string("ACME0100"))])]),
        AML.name("NEWV", AML.integer(value)),
        AML.method(
          "GONE", arguments: 1,
          [AML.unload(AML.argument(0)), AML.return(AML.integer(0x55))]),
      ], signature: "SSDT")
  }

  func testLoadDefinesWhatTheBlockHoldsAndSaysWhetherItDid() {
    let host = BankedHost()
    let block = extra(0x77)
    for (offset, byte) in block.enumerated() { host.memory[0x4000 + UInt64(offset)] = byte }
    var broken = extra(0x78)
    broken[broken.count - 1] ^= 0xff
    host.tables["SUB0"] = AML.table(
      [AML.name("SUBV", AML.integer(9))], signature: "SUB0")
    let namespace = loaded(
      [
        AML.name("GOOD", AML.buffer(block)),
        AML.name("BADB", AML.buffer(broken)),
        AML.name("WORD", AML.integer(5)),
        AML.name("HNDL", AML.integer(0)),
        AML.name("HND2", AML.integer(0)),
        AML.region("HELD", space: 0, base: 0x4000, length: 0x1000),
        AML.method("LDBD", [AML.load("BADB", AML.local(0)), AML.return(AML.local(0))]),
        AML.method("LDWD", [AML.load("WORD", AML.local(0)), AML.return(AML.local(0))]),
        AML.method("LDRG", [AML.load("HELD", AML.path("HNDL")), AML.return(AML.call("HNDL"))]),
        AML.method(
          "LDGD",
          [
            AML.load("GOOD", AML.path("HNDL")),
            AML.store(AML.call("HNDL"), AML.path("HND2")),
            AML.return(AML.call("\\NEWV")),
          ]),
        AML.method("UNLD", [AML.unload(AML.integer(1))]),
        AML.method("ULDL", [AML.unload(AML.call("HNDL"))]),
        AML.method("ULD2", [AML.unload(AML.call("HND2"))]),
        AML.method(
          "LDSB",
          [AML.return(AML.loadTable("SUB0", "", "", root: "\\_SB.NEW0"))]),
        AML.method(
          "SLFU",
          [
            AML.load("GOOD", AML.path("HNDL")),
            AML.return(AML.call("\\GONE", [AML.call("HNDL")])),
          ]),
      ], host: host)
    XCTAssertNil(namespace.kind(of: "\\_SB_.NEW0"))
    // A block whose checksum is wrong loads nothing and firmware is told.
    XCTAssertEqual(integer(namespace, "\\LDBD"), 0)
    XCTAssertNil(namespace.kind(of: "\\_SB_.NEW0"))
    XCTAssertEqual(namespace.evaluate("\\LDWD").failure, .type)
    // An integer is not a DdbHandle, however it happens to be valued.
    XCTAssertEqual(namespace.evaluate("\\UNLD").failure, .type)
    // From a buffer: what was loaded outlives the method that loaded it,
    // and the method goes on to use it.
    XCTAssertEqual(integer(namespace, "\\LDGD"), 0x77)
    XCTAssertEqual(namespace.kind(of: "\\_SB_.NEW0"), .device)
    XCTAssertEqual(namespace.evaluate("\\_SB_.NEW0._HID").failure, nil)
    // Another table may be loaded below the first table's device.
    XCTAssertEqual(integer(namespace, "\\LDSB"), ~0)
    XCTAssertEqual(integer(namespace, "\\_SB_.NEW0.SUBV"), 9)
    // Unloading through that handle removes exactly what the block defined,
    // including the namespace subtree another table put below it.
    XCTAssertNil(namespace.evaluate("\\ULDL").failure)
    XCTAssertNil(namespace.kind(of: "\\_SB_.NEW0"))
    XCTAssertNil(integer(namespace, "\\NEWV"))
    // The handle is now stale, so using it again is a type error.
    XCTAssertEqual(namespace.evaluate("\\ULDL").failure, .type)
    // From a region: the header says how much of it the table is. Success is
    // a DdbHandle, not an integer success flag.
    guard case .success(.definitionBlock) = namespace.evaluate("\\LDRG") else {
      return XCTFail("Load did not return a definition-block handle: \(namespace.evaluate("\\LDRG"))")
    }
    XCTAssertEqual(namespace.kind(of: "\\_SB_.NEW0"), .device)
    XCTAssertEqual(integer(namespace, "\\NEWV"), 0x77)
    XCTAssertNil(integer(namespace, "\\_SB_.NEW0.SUBV"))
    // The copy of the first handle is stale even though the table slot it
    // came from was reused for this table.
    XCTAssertEqual(namespace.evaluate("\\ULD2").failure, .type)
    // Unloading frees a table slot for the next load; the table count is a
    // bound on live tables, not on how often firmware may replace one.
    for _ in 0..<(AMLLimits.tables + 2) {
      XCTAssertNil(namespace.evaluate("\\ULDL").failure)
      guard case .success(.definitionBlock) = namespace.evaluate("\\LDRG") else {
        return XCTFail("a load after unload did not reuse the table slot")
      }
    }
    XCTAssertNil(namespace.evaluate("\\ULDL").failure)
    // A method that unloads its own table still finishes the bytes it was
    // already running, and the table is gone when it returns.
    XCTAssertEqual(integer(namespace, "\\SLFU"), 0x55)
    XCTAssertNil(namespace.kind(of: "\\_SB_.NEW0"))
  }

  func testLoadTableFindsTheTableByItsHeaderAndPassesItsParameter() {
    let host = BankedHost()
    host.tables["OEM2"] = AML.table(
      [AML.name("VAL0", AML.integer(0)), AML.method("TWIC", [AML.return(AML.add(AML.call("VAL0"), AML.call("VAL0")))])],
      signature: "OEM2")
    let namespace = loaded(
      [
        AML.scope("\\_SB_", [AML.device("PCI0", [AML.name("_HID", AML.eisa("PNP0A08"))])]),
        AML.method(
          "LDT0",
          [
            AML.return(
              AML.loadTable(
                "OEM2", "", "", root: "\\_SB.PCI0", parameter: "VAL0", data: AML.integer(21)))
          ]),
        AML.method("LDT1", [AML.return(AML.loadTable("OEM9", "", ""))]),
      ], host: host)
    XCTAssertEqual(integer(namespace, "\\LDT1"), 0)
    XCTAssertEqual(integer(namespace, "\\LDT0"), ~0)
    XCTAssertEqual(integer(namespace, "\\_SB_.PCI0.VAL0"), 21)
    XCTAssertEqual(integer(namespace, "\\_SB_.PCI0.TWIC"), 42)
    XCTAssertNil(namespace.kind(of: "\\VAL0"))
  }

  /// A table that loads itself again is stopped by the bounds, not followed.
  func testATableThatKeepsLoadingItselfIsStopped() {
    let host = BankedHost()
    let again = AML.table(
      [AML.load("\\HELD", AML.call("\\LAST")), AML.increment(AML.call("\\DEEP"))], signature: "SSDT")
    for (offset, byte) in again.enumerated() { host.memory[0x4000 + UInt64(offset)] = byte }
    let namespace = loaded(
      [
        AML.name("LAST", AML.integer(0)), AML.name("DEEP", AML.integer(0)),
        AML.region("HELD", space: 0, base: 0x4000, length: 0x1000),
        AML.method("GO__", [AML.load("HELD", AML.local(0)), AML.return(AML.local(0))]),
      ], host: host)
    _ = namespace.evaluate("\\GO__")
    let depth = try? XCTUnwrap(integer(namespace, "\\DEEP"))
    XCTAssertLessThanOrEqual(depth ?? .max, UInt64(AMLLimits.tables))
    // The namespace still answers.
    XCTAssertEqual(namespace.kind(of: "\\GO__"), .method)
  }

  func testMatchComparesEachElementAsTheKindItIsMatchedAgainst() {
    let namespace = loaded([
      AML.name(
        "PKG0",
        AML.list([
          AML.string("alpha"), AML.integer(5), AML.buffer([1, 2]), AML.string("beta"),
          AML.integer(0x20), AML.string("5"), AML.list([AML.integer(5)]),
        ])),
      AML.method("M001", [AML.return(AML.match(AML.call("PKG0"), 1, AML.string("beta")))]),
      AML.method("M002", [AML.return(AML.match(AML.call("PKG0"), 4, AML.integer(6)))]),
      AML.method("M003", [AML.return(AML.match(AML.call("PKG0"), 1, AML.integer(5), from: 2))]),
      AML.method("M004", [AML.return(AML.match(AML.call("PKG0"), 1, AML.buffer([1, 2])))]),
      AML.method(
        "M005",
        [AML.return(AML.match(AML.call("PKG0"), 5, AML.string("alpha"), 3, AML.string("beta")))]),
      AML.method("M006", [AML.return(AML.match(AML.call("PKG0"), 1, AML.integer(5), from: 6))]),
    ])
    XCTAssertEqual(integer(namespace, "\\M001"), 3)
    XCTAssertEqual(integer(namespace, "\\M002"), 0)
    XCTAssertEqual(integer(namespace, "\\M003"), 5)
    XCTAssertEqual(integer(namespace, "\\M004"), 2)
    XCTAssertEqual(integer(namespace, "\\M005"), ~0)
    // A package inside the package is nothing a value can be matched to.
    XCTAssertEqual(integer(namespace, "\\M006"), ~0)
  }

  // MARK: Parity with ACPICA

  private func tool(_ name: String) -> String? {
    for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
      let path = String(directory) + "/" + name
      if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return nil
  }

  private func run(_ tool: String, _ arguments: [String], in directory: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = directory
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
  }

  /// The same ASL, compiled by ACPICA's compiler, evaluated by ACPICA's
  /// interpreter and by this one: every method must return the same integer.
  func testEvaluationAgreesWithACPICA() throws {
    guard let compiler = tool("iasl"), let reference = tool("acpiexec") else {
      throw XCTSkip("iasl and acpiexec (ACPICA) are not installed")
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "platform-acpica-\(ProcessInfo.processInfo.processIdentifier)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func compile(_ name: String, _ source: String) throws -> [UInt8] {
      try source.write(
        to: directory.appendingPathComponent(name + ".asl"), atomically: true, encoding: .utf8)
      _ = try run(compiler, ["-p", name, name + ".asl"], in: directory)
      guard let data = try? Data(contentsOf: directory.appendingPathComponent(name + ".aml")) else {
        throw XCTSkip("iasl did not compile the test source")
      }
      return Array(data)
    }
    let extra = try compile(
      "extra",
      """
      DefinitionBlock ("", "SSDT", 2, "TARWIN", "EXTRA", 1)
      {
          Name (NEWV, 0x1234)
          Method (NEWM, 1) { Return (Arg0 * 3) }
      }
      """)
    let bytes = extra.map { "0x" + String($0, radix: 16) }.joined(separator: ", ")
    let methods = [
      "M001", "M002", "M003", "M004", "M005", "M006", "M007", "M008", "B001", "B002", "L001",
      "L002",
    ]
    let table = try compile(
      "main",
      """
      DefinitionBlock ("", "DSDT", 2, "TARWIN", "PARITY", 1)
      {
          External (NEWV, IntObj)
          External (NEWM, MethodObj)
          Name (PKG0, Package () { "alpha", 5, Buffer () { 1, 2 }, "beta", 0x20, "5", "0x30" })
          Name (PKG1, Package () { 9, 7, 5, 3, 1, Package () { 7 }, 7 })
          Method (M001) { Return (Match (PKG0, MEQ, "beta", MTR, 0, 0)) }
          Method (M002) { Return (Match (PKG0, MGE, 6, MTR, 0, 0)) }
          Method (M003) { Return (Match (PKG0, MEQ, 5, MTR, 0, 2)) }
          Method (M004) { Return (Match (PKG0, MEQ, Buffer () { 1, 2 }, MTR, 0, 0)) }
          Method (M005) { Return (Match (PKG0, MGT, "alpha", MLT, "beta", 0)) }
          Method (M006) { Return (Match (PKG1, MLE, 7, MGT, 3, 0)) }
          Method (M007) { Return (Match (PKG1, MEQ, 7, MTR, 0, 2)) }
          Method (M008) { Return (Match (PKG0, MLT, "b", MGE, "5", 1)) }
          OperationRegion (SELR, SystemMemory, 0x100, 1)
          Field (SELR, ByteAcc, NoLock, Preserve) { BANK, 8 }
          OperationRegion (DATA, SystemMemory, 0x200, 16)
          BankField (DATA, BANK, 3, ByteAcc, NoLock, Preserve) { AAA3, 8, BBB3, 4, CCC3, 4 }
          Method (B001) { AAA3 = 0x5a  Return (BANK) }
          Method (B002) { BANK = 9  CCC3 = 0xc  BBB3 = 0x3  Return ((BANK << 8) | CCC3) }
          Name (BUF0, Buffer () { \(bytes) })
          Method (L001) { Load (BUF0, Local0)  Return (ObjectType (Local0)) }
          Method (L002) { Return (NEWM (14) + NEWV) }
      }
      """)
    let namespace = AMLNamespace(host: MemoryHost())
    XCTAssertNil(namespace.load(table: table).failure)
    let batch = methods.map { "evaluate \\" + $0 }.joined(separator: ";")
    let output = try run(reference, ["-b", batch, "main.aml"], in: directory)
    var expected: [String: UInt64] = [:]
    var current: String?
    for line in output.split(separator: "\n") {
      if let range = line.range(of: "Evaluation of \\") {
        current = String(line[range.upperBound...].prefix(4))
      } else if let range = line.range(of: "[Integer] = "), let name = current {
        expected[name] = UInt64(line[range.upperBound...].prefix(16), radix: 16)
        current = nil
      }
    }
    XCTAssertEqual(expected.count, methods.count, "ACPICA did not answer every method:\n\(output)")
    for method in methods {
      guard case .success(.integer(let value)) = namespace.evaluate("\\" + method) else {
        XCTFail("\(method) did not evaluate: \(namespace.evaluate("\\" + method))")
        continue
      }
      XCTAssertEqual(value, expected[method], method)
    }
  }
}
