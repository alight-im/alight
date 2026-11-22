import TarwinFirmware
import TarwinDevice
import XCTest

/// The AML interpreter against ACPICA: every method of the corpus in
/// tests/AcpiFixtures returns what acpiexec returned for the same byte code,
/// in the same order (methods share named objects and region contents).
final class AcpiParityTests: XCTestCase {
  private func check(
    _ table: [UInt8], _ expected: [(method: String, result: String)], initialize: Bool = false
  ) {
    var acpi = acpiLoaded(table)
    // acpiexec initializes the namespace before it evaluates anything.
    if initialize { _ = acpi.initialize() }
    var differences: [String] = []
    for (method, result) in expected {
      guard let node = acpi.lookup(acpiText("\\" + method)) else {
        differences.append("\(method): not in the namespace")
        continue
      }
      let ours = acpiRender(&acpi, acpi.evaluate(node))
      if ours != result { differences.append("\(method): ACPICA \(result), ours \(ours)") }
    }
    XCTAssertEqual(differences, [])
  }

  func testMatchesAcpicaOnSixtyFourBitTable() { check(acpiParity64Table, acpiParity64Expected) }
  func testMatchesAcpicaOnThirtyTwoBitTable() { check(acpiParity32Table, acpiParity32Expected) }
  func testMatchesAcpicaOnMachineDescription() {
    check(acpiMachineTable, acpiMachineExpected, initialize: true)
  }
  func testMatchesAcpicaOnInterruptRouting() {
    check(acpiRoutingTable, acpiRoutingExpected, initialize: true)
  }
  func testMatchesAcpicaOnInterruptLinks() {
    check(acpiLinksTable, acpiLinksExpected, initialize: true)
  }
}
