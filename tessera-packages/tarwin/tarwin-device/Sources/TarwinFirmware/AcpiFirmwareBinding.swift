// Generic machine-owned ACPI firmware-service table assembly (Tarwin.md §19.2).
//
// `firmwareService` can evaluate one scalar ACPI method, but that primitive is
// not the publication contract: a driver must receive fixed service indexes
// whose meaning comes from trusted enumeration, never from data it supplies.
// This file turns machine-owned method definitions into that immutable table.

import TarwinDevice

/// One trusted machine definition of a scalar ACPI firmware service.
///
/// `name` is the exact four-byte ACPI method name of a direct child of the
/// device. Keeping the definition in bytes rather than `String` avoids any
/// Unicode or case folding at the firmware boundary: ACPI names are uppercase
/// ASCII/underscore bytes and only that exact spelling resolves. `inputs` is
/// the method's exact AML argument count. `outputs` is the service contract
/// the machine owner declares for the method; invocation accepts a completed
/// answer only when its scalar count matches it exactly. `required` controls
/// whether absence makes the device malformed or merely leaves this fixed
/// index permanently `unsupported`; indexes never shift.
///
/// Power and reset control methods are not valid generic services. `_PS0`
/// through `_PS3`, `_PSC`, `_PSW` and `_RST` belong to the kernel's
/// serialized power/reset authority, so publication refuses them before any
/// namespace lookup. A machine contract that hides power or reset behind a
/// generic name such as `_DSM` is invalid machine evidence and must not be
/// published by its owner.
public struct AcpiFirmwareServiceDefinition: Equatable, Sendable {
  public let name: [UInt8]
  public let inputs: UInt8
  public let outputs: UInt8
  public let required: Bool

  public init?(name: [UInt8], inputs: UInt8, outputs: UInt8, required: Bool = true) {
    guard name.count == 4,
      name[0] == 0x5f || (0x41...0x5a).contains(name[0]),
      name.allSatisfy({ $0 == 0x5f || (0x41...0x5a).contains($0) || (0x30...0x39).contains($0) }),
      FirmwareService(inputs: inputs, outputs: outputs) != nil
    else { return nil }
    self.name = name
    self.inputs = inputs
    self.outputs = outputs
    self.required = required
  }
}

/// Why one machine-owned ACPI service table could not be trusted.
public enum AcpiFirmwareBindingError: Error, Equatable, Sendable {
  /// The device was already marked faulted by trusted ACPI enumeration.
  case faultedDevice
  /// A table without services publishes no useful authority; its absence
  /// should have been represented by not constructing this binding.
  case emptyServiceTable
  /// More than the wire format's 256 services were offered.
  case tooManyServices(Int)
  /// Two table entries named the same method. Duplicate evidence cannot make
  /// indexes independently meaningful and hides machine-composition mistakes.
  case duplicateMethod([UInt8])
  /// The service tried to take over a method owned by kernel power/reset
  /// serialization.
  case powerOrResetMethod([UInt8])
  /// A required method is absent below the exact device. Ancestor objects are
  /// never adopted in its place.
  case missingRequiredMethod(Int, [UInt8])
  /// The method exists but is not an AML method of the declared input arity.
  case malformedMethod(Int, [UInt8])
}

/// The immutable scalar-service table of one ACPI device.
///
/// Construction resolves every method once, exactly below the inventory
/// device's own namespace path. Invocation later uses the fixed index and the
/// resolved node only: it never repeats a lookup, never accepts a method name
/// or arity from the driver, and never lets an absent optional method change
/// the positions of later services. This is the ACPI half of PD-132's
/// fixed-table publication rule; devices with buffer-carrying contracts (the
/// Time and Alarm device's `_GRT`/`_SRT`, for example) need a purpose-built
/// marshalling binder rather than this scalar-only implementation.
public struct AcpiFirmwareServiceBinding: Equatable, Sendable {
  public let device: AcpiNodeID
  public let services: [FirmwareService]
  private let methods: [AcpiNodeID?]

  private init(device: AcpiNodeID, services: [FirmwareService], methods: [AcpiNodeID?]) {
    self.device = device
    self.services = services
    self.methods = methods
  }

  private static func isPowerOrReset(_ name: [UInt8]) -> Bool {
    let powerOrReset: [[UInt8]] = [
      Array("_PS0".utf8), Array("_PS1".utf8), Array("_PS2".utf8), Array("_PS3".utf8),
      Array("_PSC".utf8), Array("_PSW".utf8), Array("_RST".utf8),
    ]
    return powerOrReset.contains(name)
  }

  /// Bind `definitions` below one trusted ACPI inventory device. Binding is
  /// intentionally strict because this table becomes driver-visible machine
  /// truth: malformed or ambiguous firmware evidence is a publication refusal,
  /// not a best-effort service.
  public static func bind<Host: AcpiHost>(
    device inventory: AcpiDevice, definitions: [AcpiFirmwareServiceDefinition],
    interpreter: borrowing AcpiInterpreter<Host>
  ) -> Result<AcpiFirmwareServiceBinding, AcpiFirmwareBindingError> {
    guard !inventory.faulted else { return .failure(.faultedDevice) }
    guard !definitions.isEmpty else { return .failure(.emptyServiceTable) }
    guard definitions.count <= 256 else { return .failure(.tooManyServices(definitions.count)) }

    var seen: [[UInt8]] = []
    seen.reserveCapacity(definitions.count)
    var services: [FirmwareService] = []
    var methods: [AcpiNodeID?] = []
    services.reserveCapacity(definitions.count)
    methods.reserveCapacity(definitions.count)

    for (index, definition) in definitions.enumerated() {
      guard !seen.contains(definition.name) else { return .failure(.duplicateMethod(definition.name)) }
      seen.append(definition.name)
      guard !isPowerOrReset(definition.name)
      else { return .failure(.powerOrResetMethod(definition.name)) }
      guard let service = FirmwareService(inputs: definition.inputs, outputs: definition.outputs)
      else { return .failure(.malformedMethod(index, definition.name)) }
      services.append(service)

      var path = inventory.path
      path.append(0x2e)
      path.append(contentsOf: definition.name)
      guard let node = interpreter.lookup(path) else {
        if definition.required {
          return .failure(.missingRequiredMethod(index, definition.name))
        }
        methods.append(nil)
        continue
      }
      guard interpreter.argumentCount(of: node) == Int(definition.inputs)
      else { return .failure(.malformedMethod(index, definition.name)) }
      methods.append(node)
    }
    return .success(AcpiFirmwareServiceBinding(device: inventory.node, services: services, methods: methods))
  }

  /// Read the immutable service table as a borrowed buffer. Kernel
  /// composition copies or pins the entries for the registry node's lifetime;
  /// this closure does not extend the array's lifetime by itself.
  public func withServices<R>(_ body: (UnsafeBufferPointer<FirmwareService>) -> R) -> R {
    services.withUnsafeBufferPointer(body)
  }

  /// Invoke one fixed table entry. The index and input count must already have
  /// passed the kernel's table check, but this marshalling boundary validates
  /// them again because the table is authoritative wherever it is used.
  ///
  /// Scalar input words become AML Integer arguments. Completion is accepted
  /// only when the generic ACPI scalar adapter returns exactly the declared
  /// number of output words: fewer, more, a non-integer value, or an internal
  /// overflow is malformed evidence and reports `.fault` without inventing
  /// padding. ACPI evaluation failure keeps `firmwareService`'s `unsupported`
  /// versus `uncertain` distinction; invocation never retries evaluation.
  public func invoke<Host: AcpiHost>(
    _ service: UInt32, input: UnsafeBufferPointer<UInt64>,
    interpreter: inout AcpiInterpreter<Host>
  ) -> FirmwareInvocation {
    guard service < UInt32(services.count) else { return .fault }
    let entry = services[Int(service)]
    guard input.count == Int(entry.inputs) else { return .fault }
    guard let method = methods[Int(service)] else { return .unsupported }
    let result = interpreter.firmwareService(method, input)
    guard case .completed(let words) = result else { return result }
    guard !words.overflowed, words.count == Int(entry.outputs) else { return .fault }
    return .completed(words)
  }
}
