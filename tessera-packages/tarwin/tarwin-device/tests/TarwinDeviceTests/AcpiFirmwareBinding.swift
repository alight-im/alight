import TarwinDevice
import TarwinFirmware
import XCTest

/// AML terms used only by the generic firmware-service fixtures. The bytes
/// are generated so package lengths and the table checksum remain correct.
private enum FirmwareBindingAML {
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

  static func path(_ text: String) -> Code {
    var out = Code()
    var rest = text[...]
    while rest.first == "\\" || rest.first == "^" {
      out.append(rest.first!.asciiValue!)
      rest = rest.dropFirst()
    }
    let segments = rest.split(separator: ".").map { Array($0.utf8) }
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

  static func packageObject(_ elements: [Code]) -> Code {
    [0x12] + package([UInt8(elements.count)] + elements.flatMap { $0 })
  }
  static func buffer(_ bytes: [UInt8]) -> Code { [0x11] + package(integer(UInt64(bytes.count)) + bytes) }
  static func string(_ text: String) -> Code { [0x0d] + Array(text.utf8) + [0] }
  static func name(_ name: String, _ value: Code) -> Code { [0x08] + path(name) + value }
  static func method(_ name: String, arguments: UInt8 = 0, _ body: [Code]) -> Code {
    [0x14] + package(path(name) + [arguments] + body.flatMap { $0 })
  }
  static func device(_ name: String, _ body: [Code]) -> Code {
    [0x5b, 0x82] + package(path(name) + body.flatMap { $0 })
  }
  static func scope(_ name: String, _ body: [Code]) -> Code {
    [0x10] + package(path(name) + body.flatMap { $0 })
  }
  static func argument(_ index: UInt8) -> Code { [0x68 + index] }
  static func add(_ left: Code, _ right: Code) -> Code { [0x72] + left + right + [0x00] }
  static func `return`(_ value: Code) -> Code { [0xa4] + value }

  static func table(_ body: [Code]) -> [UInt8] {
    let code = body.flatMap { $0 }
    let length = UInt32(36 + code.count)
    var table = Array("DSDT".utf8)
    table += (0..<4).map { UInt8(length >> UInt32($0 * 8) & 0xff) }
    table += [2, 0]
    table += Array("TARWIN".utf8) + Array("FWBINDTB".utf8) + [1, 0, 0, 0]
    table += Array("TEST".utf8) + [1, 0, 0, 0]
    table += code
    table[9] = 0 &- table.reduce(0, &+)
    return table
  }
}

/// Behavioral tests of machine-owned scalar ACPI service-table assembly.
final class AcpiFirmwareServiceBindingTests: XCTestCase {
  private typealias AML = FirmwareBindingAML

  private func definition(
    _ name: String, inputs: UInt8, outputs: UInt8, required: Bool = true,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> AcpiFirmwareServiceDefinition {
    try XCTUnwrap(
      AcpiFirmwareServiceDefinition(
        name: Array(name.utf8), inputs: inputs, outputs: outputs, required: required),
      file: file, line: line)
  }

  private func table(extraDeviceTerms: [AML.Code] = [], ancestorTerms: [AML.Code] = []) -> [UInt8] {
    AML.table([
      AML.scope("\\_SB_", ancestorTerms + [
        AML.device("GEN0", [
          AML.name("_HID", AML.string("VEND0001")),
          AML.method("CALC", arguments: 2, [AML.return(AML.add(AML.argument(0), AML.argument(1)))]),
          AML.method("ZERO", [AML.return(AML.integer(0))]),
          AML.method("PAIR", [AML.return(AML.packageObject([AML.integer(4), AML.integer(5)]))]),
          AML.method("BUFF", [AML.return(AML.buffer([1, 2, 3, 4]))]),
        ] + extraDeviceTerms)
      ])
    ])
  }

  private func inventory(
    _ acpi: inout TestAcpi, file: StaticString = #filePath, line: UInt = #line
  ) throws -> AcpiDevice {
    try XCTUnwrap(
      acpi.devices().first { String(decoding: $0.path, as: UTF8.self) == "\\_SB_.GEN0" },
      file: file, line: line)
  }

  private func bind(
    _ definitions: [AcpiFirmwareServiceDefinition], aml: [UInt8]? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Result<(TestAcpi, AcpiFirmwareServiceBinding), AcpiFirmwareBindingError> {
    var acpi = acpiLoaded(aml ?? table(), file: file, line: line)
    let device = try inventory(&acpi, file: file, line: line)
    switch AcpiFirmwareServiceBinding.bind(
      device: device, definitions: definitions, interpreter: acpi)
    {
    case .failure(let error): return .failure(error)
    case .success(let binding): return .success((acpi, binding))
    }
  }

  private func call(
    _ binding: AcpiFirmwareServiceBinding, _ acpi: inout TestAcpi,
    _ service: UInt32, _ input: [UInt64]
  ) -> FirmwareInvocation {
    input.withUnsafeBufferPointer { binding.invoke(service, input: $0, interpreter: &acpi) }
  }

  /// Table positions are machine truth: an absent optional method stays in
  /// position as unsupported while neighboring entries still invoke their own
  /// exact methods and scalar contracts.
  func testFixedIndexesAndScalarInvocation() throws {
    let definitions = try [
      definition("CALC", inputs: 2, outputs: 1),
      definition("MISS", inputs: 1, outputs: 1, required: false),
      definition("ZERO", inputs: 0, outputs: 1),
    ]
    var (acpi, binding) = try bind(definitions).get()
    XCTAssertEqual(binding.services.map(\.inputs), [2, 1, 0])
    XCTAssertEqual(binding.services.map(\.outputs), [1, 1, 1])
    XCTAssertEqual(call(binding, &acpi, 0, [19, 23]), .completed([42]))
    XCTAssertEqual(call(binding, &acpi, 1, [1]), .unsupported)
    XCTAssertEqual(call(binding, &acpi, 2, []), .completed([0]))
  }

  /// Binding is strict machine evidence: required methods must exist exactly
  /// below the device, duplicate names cannot form independent indexes, AML
  /// arity must match the declared scalar inputs, and kernel-owned power or
  /// reset methods are refused before lookup.
  func testBindingRefusesAmbiguousMalformedAndKernelOwnedMethods() throws {
    let calc = try definition("CALC", inputs: 2, outputs: 1)
    var acpi = acpiLoaded(table())
    let device = try inventory(&acpi)
    XCTAssertEqual(
      AcpiFirmwareServiceBinding.bind(device: device, definitions: [], interpreter: acpi),
      .failure(.emptyServiceTable))
    XCTAssertEqual(
      AcpiFirmwareServiceBinding.bind(device: device, definitions: [calc, calc], interpreter: acpi),
      .failure(.duplicateMethod(Array("CALC".utf8))))
    let wrongArity = try definition("CALC", inputs: 1, outputs: 1)
    XCTAssertEqual(
      AcpiFirmwareServiceBinding.bind(device: device, definitions: [wrongArity], interpreter: acpi),
      .failure(.malformedMethod(0, Array("CALC".utf8))))
    let reset = try definition("_RST", inputs: 0, outputs: 0)
    XCTAssertEqual(
      AcpiFirmwareServiceBinding.bind(device: device, definitions: [reset], interpreter: acpi),
      .failure(.powerOrResetMethod(Array("_RST".utf8))))
  }

  /// An identically named ancestor method is never adopted. Exact-device
  /// lookup is the difference between machine evidence and an accidental
  /// platform-scope method becoming driver callable.
  func testAncestorMethodsAreNotAdopted() throws {
    let ancestor = AML.method("XFER", arguments: 0, [AML.return(AML.integer(1))])
    let xfer = try definition("XFER", inputs: 0, outputs: 1)
    var acpi = acpiLoaded(table(ancestorTerms: [ancestor]))
    let device = try inventory(&acpi)
    XCTAssertEqual(
      AcpiFirmwareServiceBinding.bind(device: device, definitions: [xfer], interpreter: acpi),
      .failure(.missingRequiredMethod(0, Array("XFER".utf8))))
  }

  /// Invocation validates shapes on both sides of AML evaluation: the driver
  /// cannot call outside the table or pass the wrong scalar arity, and
  /// firmware cannot substitute a different scalar count or a buffer for the
  /// machine-declared answer.
  func testInvocationRejectsWrongServiceInputAndFirmwareAnswerShapes() throws {
    let definitions = try [
      definition("CALC", inputs: 2, outputs: 1),
      definition("PAIR", inputs: 0, outputs: 1),
      definition("BUFF", inputs: 0, outputs: 1),
    ]
    var (acpi, binding) = try bind(definitions).get()
    XCTAssertEqual(call(binding, &acpi, 3, []), .fault)
    XCTAssertEqual(call(binding, &acpi, 0, [1]), .fault)
    XCTAssertEqual(call(binding, &acpi, 1, []), .fault)
    XCTAssertEqual(call(binding, &acpi, 2, []), .fault)
  }

  /// Dispatch is indexed, not a scan of the service table. The benchmark uses
  /// 128 identical zero-argument methods so AML evaluation cost is constant;
  /// what changes is only the service index being dispatched.
  func testInvocationDispatchBenchmarkIsFlatAcrossServiceIndex() throws {
    let count = 128
    var terms: [AML.Code] = []
    var definitions: [AcpiFirmwareServiceDefinition] = []
    for index in 0..<count {
      let name = "M\(index / 100)\(index / 10 % 10)\(index % 10)"
      terms.append(AML.method(name, [AML.return(AML.integer(UInt64(index)))]))
      definitions.append(try definition(name, inputs: 0, outputs: 1))
    }
    var acpi = acpiLoaded(table(extraDeviceTerms: terms))
    let device = try inventory(&acpi)
    var binding = try AcpiFirmwareServiceBinding.bind(
      device: device, definitions: definitions, interpreter: acpi
    ).get()

    func measure(_ service: UInt32) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for _ in 0..<20 {
          guard case .completed = call(binding, &acpi, service, []) else {
            XCTFail("benchmark service did not complete")
            return UInt64.max
          }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return best / 20
    }
    let first = measure(0)
    let last = measure(UInt32(count - 1))
    print("ACPI service indexed dispatch: \(first) ns at index 0, \(last) ns at index \(count - 1)")
    XCTAssertLessThan(last, first * 5)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }
}
