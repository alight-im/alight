/// The standardized transport selected by the architecture implementation.
/// x64 has two spec-permitted transports; inventory alone does not choose one.
public enum CPUStartupTransport {
  case psciCPUOn
  case x64InitSipiSipi
  case x64AcpiWakeupMailbox
  case sbiHartStart

  func supports(_ family: ProcessorFamily) -> Bool {
    switch (self, family) {
    case (.psciCPUOn, .arm64), (.x64InitSipiSipi, .x64), (.x64AcpiWakeupMailbox, .x64),
      (.sbiHartStart, .rv64):
      return true
    default: return false
    }
  }
}

/// A security feature named by Tarwin §6.7 for secondary-CPU startup.
public enum CPUStartupSecurityFeature: UInt8 {
  case pan = 0
  case bti = 1
  case pacKeys = 2
  case cet = 3
  case zicfiss = 4
  case zicfilp = 5
  case smep = 6
  case smap = 7
  case umip = 8

  fileprivate var bit: UInt32 { UInt32(1) << UInt32(rawValue) }
}

/// A small, non-allocating set of security features reported by one CPU's
/// architecture entry code. This is software evidence, not a wire encoding.
public struct CPUStartupSecurityFeatureSet: Equatable {
  public private(set) var rawValue: UInt32 = 0

  public init() {}

  public mutating func insert(_ feature: CPUStartupSecurityFeature) {
    rawValue |= feature.bit
  }

  public func contains(_ feature: CPUStartupSecurityFeature) -> Bool {
    rawValue & feature.bit != 0
  }

  /// The feature evidence §6.7 requires before ordinary kernel code runs on
  /// a CPU of this architecture. Tarwin does not support a CPU that cannot
  /// provide the architecture's mandatory security features.
  public static func required(for family: ProcessorFamily) -> Self {
    var features = Self()
    switch family {
    case .arm64:
      features.insert(.pan)
      features.insert(.bti)
      features.insert(.pacKeys)
    case .x64:
      features.insert(.cet)
      features.insert(.smep)
      features.insert(.smap)
      features.insert(.umip)
    case .rv64:
      features.insert(.zicfiss)
      features.insert(.zicfilp)
    }
    return features
  }
}

/// A validated startup command for one non-boot CPU. Architecture code uses
/// the identities to encode its privileged PSCI, IPI/mailbox or SBI operation.
public struct CPUStartupRequest {
  public let inventoryIndex: Int
  public let hardwareID: UInt64
  public let acpiUID: UInt32?

  public init(inventoryIndex: Int, hardwareID: UInt64, acpiUID: UInt32?) {
    self.inventoryIndex = inventoryIndex
    self.hardwareID = hardwareID
    self.acpiUID = acpiUID
  }
}

private func cpuStartupExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard let base, bytes >= 0 else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

/// Validated secondary-CPU startup order and security-first admission state.
///
/// The controller does not issue a PSCI call, x64 IPI/mailbox write or SBI
/// call; those privileged transports belong to architecture code. It validates
/// the immutable firmware inventory, emits every non-boot CPU exactly once in
/// inventory order, and enforces the software transition started → security
/// features ready → kernel entered. The secondary entry trampoline must enable
/// the architecture's required security features before reporting readiness;
/// reporting readiness is evidence that those instructions have already run.
/// `states` is private caller-owned storage, one byte per inventory entry, and
/// must remain disjoint from the inventory for the controller's lifetime.
public struct CPUStartupController {
  private let processors: UnsafeBufferPointer<FirmwareProcessor>
  private let states: UnsafeMutableBufferPointer<UInt8>
  public let transport: CPUStartupTransport
  public let requiredSecurityFeatures: CPUStartupSecurityFeatureSet
  public let bootIndex: Int
  public private(set) var issued = 0
  private var scan = 0

  public var processorCount: Int { processors.count }
  public var issueComplete: Bool { scan == processors.count }

  public init?(
    family: ProcessorFamily, transport: CPUStartupTransport,
    processors: UnsafeBufferPointer<FirmwareProcessor>,
    states: UnsafeMutableBufferPointer<UInt8>, bootHardwareID: UInt64
  ) {
    guard transport.supports(family), processors.count > 0,
      processors.count <= FirmwareProcessor.maximumCount, states.count >= processors.count,
      processors.count <= Int.max / MemoryLayout<FirmwareProcessor>.stride,
      let processorMemory = cpuStartupExtent(
        UnsafeRawPointer(processors.baseAddress),
        processors.count * MemoryLayout<FirmwareProcessor>.stride),
      let stateMemory = cpuStartupExtent(
        UnsafeRawPointer(states.baseAddress),
        states.count * MemoryLayout<UInt8>.stride),
      !processorMemory.overlaps(stateMemory),
      let processorBase = processors.baseAddress,
      UInt(bitPattern: processorBase) % UInt(MemoryLayout<FirmwareProcessor>.alignment) == 0
    else { return nil }
    var boot: Int?
    for i in processors.indices {
      let processor = processors[i]
      switch family {
      case .arm64: guard processor.hardwareID & ~UInt64(0xff00_ffffff) == 0 else { return nil }
      case .x64: guard processor.hardwareID < UInt32.max else { return nil }
      case .rv64: guard processor.hardwareID != .max else { return nil }
      }
      for j in 0..<i
      where processors[j].hardwareID == processor.hardwareID
        || (processor.acpiUID != nil && processor.acpiUID == processors[j].acpiUID)
      {
        return nil
      }
      if processor.hardwareID == bootHardwareID {
        guard boot == nil else { return nil }
        boot = i
      }
    }
    guard let boot else { return nil }
    for i in 0..<processors.count { states[i] = 0 }
    self.processors = processors
    self.states = states
    self.transport = transport
    requiredSecurityFeatures = .required(for: family)
    bootIndex = boot
  }

  /// Issue the next secondary in immutable inventory order. Nil means no
  /// validated secondary remains; `issueComplete` distinguishes completion
  /// from a not-yet-drained controller.
  public mutating func nextStartup() -> CPUStartupRequest? {
    while scan < processors.count {
      let index = scan
      scan += 1
      if index == bootIndex { continue }
      guard states[index] == 0 else { return nil }
      states[index] = 1
      issued += 1
      let processor = processors[index]
      return CPUStartupRequest(
        inventoryIndex: index, hardwareID: processor.hardwareID, acpiUID: processor.acpiUID)
    }
    return nil
  }

  /// Publish that the started CPU has already enabled its required security
  /// features. Incomplete or incorrect evidence leaves the CPU outside the
  /// kernel; valid evidence is consumed by this one-shot transition.
  public mutating func securityFeaturesReady(
    _ request: CPUStartupRequest, features: CPUStartupSecurityFeatureSet
  ) -> Bool {
    guard request.inventoryIndex >= 0, request.inventoryIndex < processors.count,
      processors[request.inventoryIndex].hardwareID == request.hardwareID,
      processors[request.inventoryIndex].acpiUID == request.acpiUID,
      features == requiredSecurityFeatures,
      states[request.inventoryIndex] == 1
    else { return false }
    states[request.inventoryIndex] = 2
    return true
  }

  /// Admit the CPU to ordinary kernel code only after its security-ready
  /// transition. This does not represent scheduler admission.
  public mutating func enterKernel(_ request: CPUStartupRequest) -> Bool {
    guard request.inventoryIndex >= 0, request.inventoryIndex < processors.count,
      processors[request.inventoryIndex].hardwareID == request.hardwareID,
      processors[request.inventoryIndex].acpiUID == request.acpiUID,
      states[request.inventoryIndex] == 2
    else { return false }
    states[request.inventoryIndex] = 3
    return true
  }

  /// True only when every firmware-enabled secondary has entered the kernel.
  /// A single-processor inventory satisfies this before any startup request.
  public func allSecondaryKernelsEntered() -> Bool {
    for i in processors.indices where i != bootIndex && states[i] != 3 { return false }
    return true
  }
}
