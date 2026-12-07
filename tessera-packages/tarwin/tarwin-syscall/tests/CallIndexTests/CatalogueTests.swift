import XCTest

@testable import CallIndex

final class CatalogueTests: XCTestCase {
  func testIndexAndGeneratedTables() throws {
    let doc = try String(
      contentsOf: Driver.packages.appendingPathComponent("tessera/roadmap/16-libtessera.md"),
      encoding: .utf8)
    let publicNames = try Catalogue.publicNames(in: doc)
    XCTAssertFalse(publicNames.isEmpty)
    XCTAssertEqual(Set(publicNames).count, publicNames.count)
    XCTAssertTrue(publicNames.contains("File.read"))
    XCTAssertTrue(publicNames.contains("File.write"))
    let publicCalls = try Catalogue.number(publicNames, extensions: [])
    XCTAssertEqual(publicCalls.map(\.number), (1...UInt64(publicNames.count)).map { $0 })
    XCTAssertEqual(Set(publicCalls.map(\.symbol)).count, publicCalls.count)
    for (a, b) in [("Port (4)", "Port (5)"), ("Port.post,", "Port-post,")] {
      XCTAssertThrowsError(try Catalogue.publicNames(in: doc.replacingOccurrences(of: a, with: b)))
    }
    let source = try Driver.source()
    for output in [
      "tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift",
      "libtessera/app/Backend/Tarwin/CallNumbers.swift",
    ] {
      XCTAssertEqual(
        try String(contentsOf: Driver.packages.appendingPathComponent(output), encoding: .utf8),
        source)
    }
  }

  /// The kernel-only inventory is generated from the same call indexer. This
  /// check is deliberately independent of the LibTessera copy: it is owned by
  /// this package and must stay exact even in a workspace where that foreign
  /// copy has not been materialized.
  func testGeneratedKernelInventoryMatchesIndex() throws {
    XCTAssertEqual(
      try String(
        contentsOf: Driver.package.appendingPathComponent(
          "Sources/TarwinSyscall/CallInventory.swift"), encoding: .utf8),
      try Driver.inventorySource())
  }

  func testStableBanks() throws {
    let names = ["Z.go", "A.go"]
    let first = ["C.go", "B.go"]
    let calls = try Catalogue.number(names, extensions: first + ["@0x10100", "Device.go"])
    XCTAssertEqual(Array(calls.dropLast()), try Catalogue.number(names, extensions: first))
    XCTAssertEqual(calls.map(\.number), [1, 2, 65536, 65537, 65792])
    XCTAssertEqual(calls.map(\.symbol), ["aGo", "zGo", "bGo", "cGo", "deviceGo"])
    for ext in [
      ["Ab.cdEf"], ["AbCd.ef"], ["Z.go", "@0x10000", "A.go"],
      ["Z.go", "@0xffffffffffffffff", "A.go", "B.go"], ["Z.go", "@0x10100"],
    ] {
      XCTAssertThrowsError(try Catalogue.number(["Ab.cdEf"], extensions: ext))
    }
  }
}
