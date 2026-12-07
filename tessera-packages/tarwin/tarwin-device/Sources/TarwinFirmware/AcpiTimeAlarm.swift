// The composition-side mediated firmware-service binder of an ACPI Time
// and Alarm device (Tarwin §19.2 `DeviceSlot.firmwareCall`, PD-132).
//
// The driver wire carries only service numbers and scalar words. This type
// is where trusted ACPI enumeration fixes what those numbers mean: method
// objects of exactly one namespace device, in the fixed order the native
// clock driver uses. A service table never contains a path, method name or
// memory reference supplied by the driver.

import TarwinDevice

/// One fixed entry of an ACPI Time and Alarm device's mediated service
/// table (PD-132). The raw value is the service number used on
/// `DeviceSlot.firmwareCall`.
public enum AcpiTimeAlarmService: UInt8, Equatable, Sendable {
  /// `_GCP`: capabilities.
  case capabilities = 0
  /// `_GRT`: read the real-time clock's packed sixteen-byte time buffer.
  case readTime = 1
  /// `_SRT`: write the packed sixteen-byte time buffer.
  case setTime = 2
  /// `_GWS`: read one timer's wake status.
  case wakeStatus = 3
  /// `_CWS`: clear one timer's wake status.
  case clearWakeStatus = 4
  /// `_STP`: program one timer's expired-timer policy.
  case setTimerPolicy = 5
  /// `_STV`: program one timer's seconds value.
  case setTimerValue = 6

  /// The method's four-character ACPI name.
  public var methodName: [UInt8] {
    switch self {
    case .capabilities: Array("_GCP".utf8)
    case .readTime: Array("_GRT".utf8)
    case .setTime: Array("_SRT".utf8)
    case .wakeStatus: Array("_GWS".utf8)
    case .clearWakeStatus: Array("_CWS".utf8)
    case .setTimerPolicy: Array("_STP".utf8)
    case .setTimerValue: Array("_STV".utf8)
    }
  }

  /// Scalar input words of the mediated contract.
  public var inputs: UInt8 {
    switch self {
    case .capabilities, .readTime: 0
    case .wakeStatus, .clearWakeStatus: 1
    case .setTime, .setTimerPolicy, .setTimerValue: 2
    }
  }

  /// Scalar output words of the mediated contract.
  public var outputs: UInt8 {
    switch self {
    case .readTime: 2
    default: 1
    }
  }

  /// Arguments of the ACPI method itself. This differs from the mediated
  /// scalar input count only for `_SRT`: the wire carries the fixed
  /// sixteen-byte time buffer as two words, while AML receives one buffer
  /// object.
  public var acpiArguments: UInt8 {
    switch self {
    case .capabilities, .readTime: 0
    case .setTime, .wakeStatus, .clearWakeStatus: 1
    case .setTimerPolicy, .setTimerValue: 2
    }
  }

  /// Whether ACPI requires the method of every Time and Alarm device.
  /// `_GCP` is the one unconditional method: it says whether real time and
  /// wake timers exist, so the feature-dependent methods behind those bits
  /// may be absent. Every absent method still keeps its fixed position and
  /// invoking it is unsupported.
  public var required: Bool {
    switch self {
    case .capabilities: true
    default: false
    }
  }

  /// Every service in wire order. This is a constant table, not enumeration
  /// input, so constructing it cannot fail.
  public static let all: [AcpiTimeAlarmService] = [
    .capabilities, .readTime, .setTime, .wakeStatus, .clearWakeStatus,
    .setTimerPolicy, .setTimerValue,
  ]
}

/// Why an ACPI namespace device cannot become a mediated Time and Alarm
/// service binding.
public enum AcpiTimeAlarmBindingError: Equatable, Sendable, Error {
  /// Neither `_HID` nor `_CID` is `ACPI000E`.
  case notTimeAlarmDevice
  /// The inventory entry itself is faulted, so it must not be handed to a
  /// driver at all.
  case faultedDevice
  /// A required clock method is absent.
  case missingRequiredMethod(AcpiTimeAlarmService)
  /// A method exists but is not a method object of the exact fixed arity.
  /// Invoking it anyway could give a driver control over firmware behaviour
  /// the kernel has not validated.
  case malformedMethod(AcpiTimeAlarmService)
}

/// The immutable binding of one ACPI Time and Alarm device.
///
/// `services` is exactly seven entries long and is the table trusted
/// enumeration supplies to the kernel's `DeviceFirmwareHardware`. Entries
/// remain present for optional methods firmware does not implement: the
/// service number keeps one meaning across machines, and invoking the
/// missing method answers `unsupported` rather than shifting later methods.
///
/// The binder is a small immutable value. The AML interpreter it invokes is
/// not copied into it; composition serializes invocation with the same
/// namespace/device lock discipline as every other firmware call. Method
/// lookup and shape validation happen once here, never on each driver call.
public struct AcpiTimeAlarmBinding: Equatable, Sendable {
  /// The namespace device every method belongs to.
  public let device: AcpiNodeID
  /// The exact service contracts in wire order.
  public let services: [FirmwareService]
  /// Method objects by service number; nil only for an absent optional
  /// timer method. Node identities are valid for the namespace generation
  /// whose enumeration produced this binding.
  private let methods: [AcpiNodeID?]

  private init(device: AcpiNodeID, services: [FirmwareService], methods: [AcpiNodeID?]) {
    self.device = device
    self.services = services
    self.methods = methods
  }

  /// Pack or unpack the fixed sixteen-byte ACPI time buffer as two scalar
  /// words, byte zero in the low byte of the first word (PD-132).
  public static func packTimeBuffer(_ bytes: [UInt8]) -> (UInt64, UInt64)? {
    guard bytes.count == 16 else { return nil }
    var first: UInt64 = 0
    var second: UInt64 = 0
    for index in bytes.indices {
      let value = UInt64(bytes[index]) << UInt64((index & 7) * 8)
      if index < 8 { first |= value } else { second |= value }
    }
    return (first, second)
  }

  /// Expand two packed words into the fixed sixteen-byte buffer. The
  /// inverse never fails because every pair of words denotes exactly one
  /// sixteen-byte buffer.
  public static func unpackTimeBuffer(first: UInt64, second: UInt64) -> [UInt8] {
    (0..<16).map { index in
      UInt8(truncatingIfNeeded: (index < 8 ? first : second) >> UInt64((index & 7) * 8))
    }
  }

  /// Bind the mediated service table of one ACPI inventory device. The
  /// device may identify as Time and Alarm through either `_HID` or `_CID`;
  /// both are trusted enumeration evidence already decoded by `devices()`.
  /// Method resolution is exact below the device path: a lone-name ACPI
  /// lookup is never used, so an identically named object of an ancestor
  /// cannot be adopted by accident.
  public static func bind<Host: AcpiHost>(
    device inventory: AcpiDevice, interpreter: borrowing AcpiInterpreter<Host>
  ) -> Result<AcpiTimeAlarmBinding, AcpiTimeAlarmBindingError> {
    let timeAlarmID = Array("ACPI000E".utf8)
    guard inventory.hardwareID == timeAlarmID || inventory.compatibleIDs.contains(timeAlarmID)
    else { return .failure(.notTimeAlarmDevice) }
    guard !inventory.faulted else { return .failure(.faultedDevice) }

    var services: [FirmwareService] = []
    var methods: [AcpiNodeID?] = []
    services.reserveCapacity(AcpiTimeAlarmService.all.count)
    methods.reserveCapacity(AcpiTimeAlarmService.all.count)
    for service in AcpiTimeAlarmService.all {
      guard let contract = FirmwareService(inputs: service.inputs, outputs: service.outputs)
      else { fatalError("fixed ACPI time-alarm service contract is outside the wire bound") }
      services.append(contract)

      var path = inventory.path
      path.append(0x2e)
      path.append(contentsOf: service.methodName)
      guard let node = interpreter.lookup(path) else {
        if service.required { return .failure(.missingRequiredMethod(service)) }
        methods.append(nil)
        continue
      }
      guard interpreter.argumentCount(of: node) == Int(service.acpiArguments)
      else { return .failure(.malformedMethod(service)) }
      methods.append(node)
    }
    return .success(AcpiTimeAlarmBinding(device: inventory.node, services: services, methods: methods))
  }

  /// Read the immutable service table as a borrowed buffer. Kernel
  /// composition that publishes it through `DeviceFirmwareHardware` copies
  /// or pins the bytes for the lifetime of the registry node; this closure
  /// itself does not extend the array's lifetime.
  public func withServices<R>(_ body: (UnsafeBufferPointer<FirmwareService>) -> R) -> R {
    services.withUnsafeBufferPointer(body)
  }

  private static func evaluateError(_ error: AcpiError) -> FirmwareInvocation {
    switch error {
    case .notFound, .unsupported: .unsupported
    default: .uncertain
    }
  }

  /// Invoke one bound service with exactly the mediated scalar input words.
  /// The kernel normally validates count against `services` before this is
  /// reached; mismatches are still faults here because this binder is the
  /// authoritative marshalling boundary. Optional methods absent from
  /// firmware are `unsupported` and no namespace lookup is repeated.
  ///
  /// `_SRT`'s two input words are expanded into the sixteen-byte buffer AML
  /// expects. `_GRT` accepts only an exactly sixteen-byte buffer answer and
  /// packs it into two output words. Every other method accepts integer
  /// arguments and must return exactly one integer. A buffer of another
  /// length, a package, a string or a missing return is malformed firmware
  /// evidence and writes nothing.
  public func invoke<Host: AcpiHost>(
    _ service: UInt32, input: UnsafeBufferPointer<UInt64>,
    interpreter: inout AcpiInterpreter<Host>
  ) -> FirmwareInvocation {
    guard service < UInt32(AcpiTimeAlarmService.all.count),
      let kind = AcpiTimeAlarmService(rawValue: UInt8(service)),
      input.count == Int(kind.inputs)
    else { return .fault }
    guard let method = methods[Int(service)] else { return .unsupported }

    var arguments: [AcpiValue] = []
    switch kind {
    case .capabilities, .readTime:
      break
    case .wakeStatus, .clearWakeStatus:
      arguments.append(.integer(input[0]))
    case .setTimerPolicy, .setTimerValue:
      arguments.append(.integer(input[0]))
      arguments.append(.integer(input[1]))
    case .setTime:
      let bytes = Self.unpackTimeBuffer(first: input[0], second: input[1])
      arguments.append(.buffer(AcpiBytes(bytes)))
    }

    switch interpreter.evaluate(method, arguments) {
    case .failure(let error):
      return Self.evaluateError(error)
    case .success(let value):
      switch kind {
      case .readTime:
        guard case .buffer(let buffer) = value,
          let packed = Self.packTimeBuffer(buffer.bytes)
        else { return .fault }
        var words = FirmwareWords()
        words.append(packed.0)
        words.append(packed.1)
        return .completed(words)
      default:
        guard case .integer(let word) = value else { return .fault }
        var words = FirmwareWords()
        words.append(word)
        return .completed(words)
      }
    }
  }
}
