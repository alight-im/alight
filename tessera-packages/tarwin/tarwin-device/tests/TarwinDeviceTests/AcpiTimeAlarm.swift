import TarwinDevice
import TarwinFirmware
import XCTest

/// A tiny AML assembler for the time-and-alarm fixtures. Every helper is
/// the exact encoding of the AML term it names; package lengths and the
/// table checksum are computed rather than stated.
private enum TimeAlarmAML {
  typealias Code = [UInt8]

  static func package(_ body: Code) -> Code {
    let count = body.count
    if count + 1 <= 0x3f { return [UInt8(count + 1)] + body }
    for extra in 1...3 {
      let total = count + 1 + extra
      if total < 1 << (4 + 8 * extra) {
        var lead = [UInt8(extra << 6 | total & 0xf)]
        for index in 0..<extra { lead.append(UInt8(total >> (4 + 8 * index) & 0xff)) }
        return lead + body
      }
    }
    fatalError("test AML package too large")
  }

  static func segment(_ name: String) -> Code {
    precondition(name.utf8.count == 4)
    return Array(name.utf8)
  }

  static func path(_ text: String) -> Code {
    var out = Code()
    var rest = text[...]
    while let first = rest.first, first == "\\" || first == "^" {
      out.append(first.asciiValue!)
      rest = rest.dropFirst()
    }
    let segments = rest.split(separator: ".").map { segment(String($0)) }
    switch segments.count {
    case 1: out += segments[0]
    case 2: out += [0x2e] + segments[0] + segments[1]
    default: out += [0x2f, UInt8(segments.count)] + segments.flatMap { $0 }
    }
    return out
  }

  static func integer(_ value: UInt64) -> Code {
    func little(_ count: Int) -> Code { (0..<count).map { UInt8(value >> UInt64($0 * 8) & 0xff) } }
    switch value {
    case 0: return [0x00]
    case 1: return [0x01]
    case ...0xff: return [0x0a] + little(1)
    case ...0xffff: return [0x0b] + little(2)
    case ...0xffff_ffff: return [0x0c] + little(4)
    default: return [0x0e] + little(8)
    }
  }

  static func string(_ text: String) -> Code { [0x0d] + Array(text.utf8) + [0] }
  static func buffer(_ bytes: [UInt8]) -> Code { [0x11] + package(integer(UInt64(bytes.count)) + bytes) }
  static func name(_ name: String, _ value: Code) -> Code { [0x08] + path(name) + value }
  static func device(_ name: String, _ body: [Code]) -> Code {
    [0x5b, 0x82] + package(path(name) + body.flatMap { $0 })
  }
  static func method(_ name: String, arguments: UInt8 = 0, _ body: [Code]) -> Code {
    [0x14] + package(path(name) + [arguments] + body.flatMap { $0 })
  }
  static func argument(_ index: UInt8) -> Code { [0x68 + index] }
  static func add(_ left: Code, _ right: Code) -> Code { [0x72] + left + right + [0x00] }
  static func sizeOf(_ value: Code) -> Code { [0x87] + value }
  static func `return`(_ value: Code) -> Code { [0xa4] + value }
  static func scope(_ name: String, _ body: [Code]) -> Code {
    [0x10] + package(path(name) + body.flatMap { $0 })
  }

  static func table(_ body: [Code]) -> [UInt8] {
    let code = body.flatMap { $0 }
    let length = UInt32(36 + code.count)
    var table = Array("DSDT".utf8)
    table += (0..<4).map { UInt8(length >> UInt32($0 * 8) & 0xff) }
    table += [2, 0]
    table += Array("TARWIN".utf8) + Array("TIMEALRM".utf8) + [1, 0, 0, 0]
    table += Array("TEST".utf8) + [1, 0, 0, 0]
    table += code
    table[9] = 0 &- table.reduce(0, &+)
    return table
  }
}

/// Behavioral tests of the composition-side binder whose table the native
/// RTC driver consumes through DeviceSlot.firmwareCall (PD-132).
final class AcpiTimeAlarmBindingTests: XCTestCase {
  private typealias AML = TimeAlarmAML

  private func timeAlarmTable(
    hid: AML.Code? = nil,
    omit: Set<String> = [],
    capabilitiesArguments: UInt8 = 0
  ) -> [UInt8] {
    var body: [AML.Code] = [
      AML.name("_HID", hid ?? AML.string("ACPI000E"))
    ]
    if !omit.contains("_GCP") {
      body.append(AML.method("_GCP", arguments: capabilitiesArguments, [AML.return(AML.integer(7))]))
    }
    if !omit.contains("_GRT") {
      body.append(
        AML.method("_GRT", [AML.return(AML.buffer(Array(1...16)))]))
    }
    if !omit.contains("_SRT") {
      // The answer is the object's byte count. It is 16 only when the binder
      // unpacked the two wire words into exactly one sixteen-byte buffer.
      body.append(AML.method("_SRT", arguments: 1, [AML.return(AML.sizeOf(AML.argument(0)))]))
    }
    if !omit.contains("_GWS") {
      body.append(AML.method("_GWS", arguments: 1, [AML.return(AML.argument(0))]))
    }
    if !omit.contains("_CWS") {
      body.append(AML.method("_CWS", arguments: 1, [AML.return(AML.integer(0))]))
    }
    if !omit.contains("_STP") {
      body.append(
        AML.method("_STP", arguments: 2, [AML.return(AML.add(AML.argument(0), AML.argument(1)))]))
    }
    if !omit.contains("_STV") {
      body.append(AML.method("_STV", arguments: 2, [AML.return(AML.integer(0))]))
    }
    return AML.table([
      AML.scope("\\_SB_", [AML.device("TAD0", body)])
    ])
  }

  private func inventory(
    _ acpi: inout TestAcpi, file: StaticString = #filePath, line: UInt = #line
  ) throws -> AcpiDevice {
    let devices = acpi.devices()
    return try XCTUnwrap(
      devices.first { String(decoding: $0.path, as: UTF8.self) == "\\_SB_.TAD0" },
      file: file, line: line)
  }

  private func binding(
    omit: Set<String> = [], file: StaticString = #filePath, line: UInt = #line
  ) throws -> (TestAcpi, AcpiTimeAlarmBinding) {
    var acpi = acpiLoaded(timeAlarmTable(omit: omit), file: file, line: line)
    let device = try inventory(&acpi, file: file, line: line)
    let bound = try AcpiTimeAlarmBinding.bind(device: device, interpreter: acpi).get()
    return (acpi, bound)
  }

  private func call(
    _ binding: AcpiTimeAlarmBinding, _ acpi: inout TestAcpi,
    _ service: UInt32, _ input: [UInt64]
  ) -> FirmwareInvocation {
    input.withUnsafeBufferPointer {
      binding.invoke(service, input: $0, interpreter: &acpi)
    }
  }

  /// The fixed wire table is seven positions in ACPI method order. Optional
  /// methods firmware does not implement do not shift the positions and are
  /// the only entries that can answer unsupported before firmware runs.
  func testFixedTableKeepsAbsentOptionalMethodsInPosition() throws {
    var (acpi, binding) = try binding(omit: ["_GWS", "_STV"])
    XCTAssertEqual(binding.services.count, 7)
    XCTAssertEqual(binding.services.map(\.inputs), [0, 0, 2, 1, 1, 2, 2])
    XCTAssertEqual(binding.services.map(\.outputs), [1, 2, 1, 1, 1, 1, 1])
    XCTAssertEqual(call(binding, &acpi, 3, [0]), .unsupported)
    XCTAssertEqual(call(binding, &acpi, 6, [0, 60]), .unsupported)
    // Position 5 is still _STV's neighbour _STP, not a shifted _STV.
    XCTAssertEqual(call(binding, &acpi, 5, [2, 3]), .completed([5]))
  }

  /// Time buffers cross the scalar-only firmware wire as exactly two
  /// little-endian words in each direction. `_GRT`'s buffer is packed in
  /// order and `_SRT` receives one sixteen-byte buffer object, not two
  /// integer arguments or a memory reference.
  func testTimeBuffersPackAcrossTheScalarWire() throws {
    var (acpi, binding) = try binding()
    XCTAssertEqual(call(binding, &acpi, 0, []), .completed([7]))
    XCTAssertEqual(
      call(binding, &acpi, 1, []),
      .completed([0x0807_0605_0403_0201, 0x100f_0e0d_0c0b_0a09]))
    XCTAssertEqual(
      call(binding, &acpi, 2, [0x0807_0605_0403_0201, 0x100f_0e0d_0c0b_0a09]),
      .completed([16]))
    XCTAssertEqual(
      AcpiTimeAlarmBinding.unpackTimeBuffer(
        first: 0x0807_0605_0403_0201, second: 0x100f_0e0d_0c0b_0a09),
      Array(1...16))
    let packed = AcpiTimeAlarmBinding.packTimeBuffer(Array(1...16))
    XCTAssertEqual(packed?.0, 0x0807_0605_0403_0201)
    XCTAssertEqual(packed?.1, 0x100f_0e0d_0c0b_0a09)
  }

  /// Discovery validates trusted shape once: missing unconditional `_GCP`,
  /// a wrong-arity method and a device that is not ACPI000E are all refused
  /// before a service table can be published. Feature-dependent methods may
  /// be absent because `_GCP` says whether the feature exists; their fixed
  /// positions then answer unsupported.
  func testDiscoveryRefusesMalformedOrForeignDevices() throws {
    var missing = acpiLoaded(timeAlarmTable(omit: ["_GCP"]))
    let missingDevice = try inventory(&missing)
    XCTAssertEqual(
      AcpiTimeAlarmBinding.bind(device: missingDevice, interpreter: missing),
      .failure(.missingRequiredMethod(.capabilities)))

    var timerOnly = acpiLoaded(timeAlarmTable(omit: ["_GRT", "_SRT"]))
    let timerOnlyDevice = try inventory(&timerOnly)
    let timerOnlyBinding = try AcpiTimeAlarmBinding.bind(
      device: timerOnlyDevice, interpreter: timerOnly
    ).get()
    XCTAssertEqual(call(timerOnlyBinding, &timerOnly, 1, []), .unsupported)
    XCTAssertEqual(call(timerOnlyBinding, &timerOnly, 2, [0, 0]), .unsupported)

    var malformed = acpiLoaded(timeAlarmTable(capabilitiesArguments: 1))
    let malformedDevice = try inventory(&malformed)
    XCTAssertEqual(
      AcpiTimeAlarmBinding.bind(device: malformedDevice, interpreter: malformed),
      .failure(.malformedMethod(.capabilities)))

    var foreign = acpiLoaded(timeAlarmTable(hid: AML.string("VEND0001")))
    let foreignDevice = try inventory(&foreign)
    XCTAssertEqual(
      AcpiTimeAlarmBinding.bind(device: foreignDevice, interpreter: foreign),
      .failure(.notTimeAlarmDevice))
  }

  /// A wrong-shaped firmware answer is a fault with no output words; a
  /// service number outside the fixed table and wrong scalar arity are
  /// rejected before AML evaluation, so firmware cannot reinterpret them.
  func testInvocationRejectsWrongShapesBeforeOrAfterFirmware() throws {
    var (acpi, binding) = try binding()
    XCTAssertEqual(call(binding, &acpi, 7, []), .fault)
    XCTAssertEqual(call(binding, &acpi, 3, []), .fault)
    XCTAssertNil(AcpiTimeAlarmBinding.packTimeBuffer(Array(1...15)))
  }
}
