import KCore
import TarwinFirmware
import TarwinDevice
import XCTest

struct AcpiTable: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ p: UInt64) -> UInt8 { bytes[Int(p)] }
}

/// A machine for AML to run against: byte-addressed spaces that read zero
/// until written, as acpiexec's are, plus a log of what the firmware did.
struct AcpiTestHost: AcpiHost {
  struct Cell: Hashable {
    let space: UInt8
    let function: UInt32
    let address: UInt64
  }
  var cells: [Cell: UInt8] = [:]
  var accesses: [AcpiRegionAccess] = []
  var notifications: [(AcpiNodeID, UInt64)] = []
  var fatals = 0
  var slept: UInt64 = 0
  var refuseRegions = false
  var abortOnFatal = false

  private func cell(_ access: AcpiRegionAccess, _ offset: UInt64) -> Cell {
    var function: UInt32 = 0
    if let pci = access.pci {
      function =
        UInt32(pci.segment) << 16 | UInt32(pci.bus) << 8 | UInt32(pci.device) << 3
        | UInt32(pci.function)
    }
    return Cell(space: access.space, function: function, address: access.address + offset)
  }

  mutating func poke(space: UInt8, function: UInt32 = 0, _ address: UInt64, _ value: UInt8) {
    cells[Cell(space: space, function: function, address: address)] = value
  }

  mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64? {
    if refuseRegions { return nil }
    accesses.append(access)
    var value: UInt64 = 0
    for i in 0..<UInt64(access.width) {
      value |= UInt64(cells[cell(access, i)] ?? 0) << (8 * i)
    }
    return value
  }

  mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool {
    if refuseRegions { return false }
    accesses.append(access)
    for i in 0..<UInt64(access.width) {
      cells[cell(access, i)] = UInt8(truncatingIfNeeded: value >> (8 * i))
    }
    return true
  }

  mutating func stall(microseconds: UInt64) {}
  mutating func sleep(milliseconds: UInt64) { slept += milliseconds }
  mutating func timer() -> UInt64 { 0 }
  mutating func notify(_ node: AcpiNodeID, _ value: UInt64) { notifications.append((node, value)) }
  func supportsInterface(_ name: [UInt8]) -> Bool { name.starts(with: Array("Windows".utf8)) }
  mutating func globalLock(acquire: Bool) -> Bool { true }
  mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool {
    fatals += 1
    return abortOnFatal
  }
}

typealias TestAcpi = AcpiInterpreter<AcpiTestHost>

/// A result in the notation of the parity fixtures.
func acpiRender(_ acpi: inout TestAcpi, _ result: Result<AcpiValue, AcpiError>) -> String {
  switch result {
  case .failure: return "e"
  case .success(.uninitialized): return "n"
  case .success(let value): return acpiRender(&acpi, value)
  }
}

func acpiRender(_ acpi: inout TestAcpi, _ value: AcpiValue) -> String {
  switch value {
  case .uninitialized: return "u"
  case .integer(let integer): return "i" + String(integer, radix: 16)
  case .string(let text):
    var out = "s"
    for byte in text.bytes {
      if byte >= 0x20, byte < 0x7f {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else {
        out += "\\x" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
      }
    }
    return out
  case .buffer(let buffer):
    return "b" + buffer.bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
  case .package(let package):
    var parts: [String] = []
    for element in package.elements { parts.append(acpiRender(&acpi, element)) }
    return "p(" + parts.joined(separator: ",") + ")"
  case .reference(.node(let node)):
    // A name in a package: ACPICA hands back the named data object.
    switch acpi.kind(of: node) {
    case .integer?, .string?, .buffer?, .package?:
      if case .success(let named) = acpi.evaluate(node) { return acpiRender(&acpi, named) }
      return "r"
    default: return "r"
    }
  case .reference: return "r"
  }
}

func acpiLoaded(_ table: [UInt8], file: StaticString = #filePath, line: UInt = #line) -> TestAcpi {
  var acpi = TestAcpi(host: AcpiTestHost())
  XCTAssertNil(acpi.load(AcpiTable(bytes: table)), file: file, line: line)
  return acpi
}

func acpiText(_ text: String) -> [UInt8] { Array(text.utf8) }
