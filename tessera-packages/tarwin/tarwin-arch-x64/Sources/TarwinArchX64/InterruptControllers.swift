/// x2APIC, IOAPIC and VT-d interrupt-remapping encodings. These types are
/// architectural serializers only: MMIO/MSI ordering, interrupt-object binding,
/// interrupt-remapping invalidation and CPU placement remain composition work.
public enum X64APICBase {
  public static let bootstrapProcessor: UInt64 = 1 << 8
  public static let x2APICEnable: UInt64 = 1 << 10
  public static let apicGlobalEnable: UInt64 = 1 << 11

  /// Tarwin boots only with the local APIC globally enabled in x2APIC mode.
  /// xAPIC compatibility operation is never a fallback.
  @_semantics("tarwin.context.any")
  public static func tarwinStateValid(_ rawValue: UInt64) -> Bool {
    (rawValue & (x2APICEnable | apicGlobalEnable)) == (x2APICEnable | apicGlobalEnable)
  }
}

public enum X64InterruptDeliveryMode: UInt64, Sendable {
  case fixed = 0
  case lowestPriority = 1
  case smi = 2
  case nmi = 4
  case initDelivery = 5
  case startup = 6
  case extINT = 7
}

public enum X64InterruptDestinationShorthand: UInt64, Sendable {
  case none = 0
  case itself = 1
  case allIncludingSelf = 2
  case allExcludingSelf = 3
}

public enum X64InterruptTrigger: UInt64, Sendable {
  case edge = 0
  case level = 1
}

public enum X64InterruptPolarity: UInt64, Sendable {
  case high = 0
  case low = 1
}

/// One validated x2APIC interrupt-command register value. In x2APIC mode the
/// whole command is the single 64-bit MSR at 0x830; `high` is the destination
/// dword and is architecturally zero when a destination shorthand is used.
public struct X64InterruptCommand: Equatable, Sendable {
  public let low: UInt64
  public let high: UInt64

  @_semantics("tarwin.context.any")
  public var value: UInt64 { low | (high << 32) }

  @_semantics("tarwin.context.any")
  public init?(
    vector: UInt8,
    deliveryMode: X64InterruptDeliveryMode = .fixed,
    trigger: X64InterruptTrigger = .edge,
    levelAsserted: Bool = true,
    logicalDestination: Bool = false,
    shorthand: X64InterruptDestinationShorthand = .none,
    destination: UInt32 = 0
  ) {
    if deliveryMode == .fixed {
      guard vector >= 32 else { return nil }
    } else if deliveryMode == .nmi || deliveryMode == .initDelivery || deliveryMode == .extINT {
      guard vector == 0 else { return nil }
    } else if deliveryMode == .startup {
      // A SIPI vector is the startup frame number (address bits 12...19), not
      // an IDT vector. Vector zero would start the target CPU at physical
      // address zero rather than at kernel-selected trampoline memory.
      guard vector != 0 else { return nil }
    }
    if shorthand == .none {
      guard !logicalDestination || destination != 0 else { return nil }
    } else {
      guard destination == 0, !logicalDestination else { return nil }
    }
    if levelAsserted == false {
      // Deassert is meaningful only for the obsolete broadcast INIT form;
      // Tarwin never uses it for CPU stopping or startup.
      guard deliveryMode == .initDelivery, trigger == .level else { return nil }
    }
    var low = UInt64(vector)
    low |= deliveryMode.rawValue << 8
    low |= (logicalDestination ? UInt64(1) : 0) << 11
    // Level participates only in level-triggered commands. Fixed edge IPIs
    // leave it clear; x2APIC fixed delivery does not use the INIT assert bit.
    low |= (levelAsserted && trigger == .level ? UInt64(1) : 0) << 14
    low |= trigger.rawValue << 15
    low |= shorthand.rawValue << 18
    self.low = low
    self.high = shorthand == .none ? UInt64(destination) : 0
  }

  /// The fixed, physical, edge-triggered IPI shape used for rescheduling,
  /// remote calls and CPU stopping. Broadcast shorthand is deliberately not
  /// accepted here; stopping uses explicit per-CPU destinations so composition
  /// knows exactly which CPUs were signalled.
  @_semantics("tarwin.context.any")
  public init?(fixedPhysicalVector vector: UInt8, destination: UInt32) {
    self.init(
      vector: vector, deliveryMode: .fixed, trigger: .edge, levelAsserted: true,
      logicalDestination: false, shorthand: .none, destination: destination)
  }
}

@_semantics("tarwin.context.any")
public func x64SelfIPIVectorValid(_ vector: UInt8) -> Bool { vector >= 32 }

/// IOAPIC indirect-register window facts. `base` is the MMIO base supplied by
/// firmware; register widths and serialization are enforced by the caller's
/// ordered 32-bit MMIO primitives.
public enum X64IOAPICWindow {
  public static let registerSelect: UInt64 = 0x00
  public static let registerData: UInt64 = 0x10
  public static let eoi: UInt64 = 0x40
}

public enum X64IOAPICRegister {
  public static let identification: UInt32 = 0
  public static let version: UInt32 = 1
  public static let arbitrationID: UInt32 = 2
  public static let redirectionTableBase: UInt32 = 0x10

  @_semantics("tarwin.context.any")
  public static func redirectionLow(pin: UInt8, maximumPins: UInt8) -> UInt32? {
    guard pin < maximumPins else { return nil }
    return redirectionTableBase + UInt32(pin) * 2
  }

  @_semantics("tarwin.context.any")
  public static func redirectionHigh(pin: UInt8, maximumPins: UInt8) -> UInt32? {
    guard let low = redirectionLow(pin: pin, maximumPins: maximumPins) else { return nil }
    return low + 1
  }
}

public struct X64IOAPICVersion: Equatable, Sendable {
  public let rawValue: UInt32
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  @_semantics("tarwin.context.any")
  public var version: UInt8 { UInt8(rawValue & 0xff) }
  @_semantics("tarwin.context.any")
  public var maximumPins: UInt8 { UInt8((rawValue >> 16) & 0xff) &+ 1 }
}

/// One direct-format IOAPIC redirection-table entry. Direct entries can name
/// only the legacy 8-bit destination field; CPUs whose x2APIC IDs do not fit
/// that field are reached through interrupt remapping, which Tarwin requires
/// for devices. Runtime delivery status and remote-IRR bits are inputs zero.
public struct X64IOAPICRedirectionEntry: Equatable, Sendable {
  public let low: UInt32
  public let high: UInt32

  @_semantics("tarwin.context.any")
  public init?(
    vector: UInt8,
    deliveryMode: X64InterruptDeliveryMode = .fixed,
    logicalDestination: Bool = false,
    polarity: X64InterruptPolarity = .high,
    trigger: X64InterruptTrigger = .edge,
    masked: Bool = true,
    destination: UInt8
  ) {
    if deliveryMode == .fixed {
      guard X64DeviceVectorSpace.validDeviceVector(vector) else { return nil }
    } else if deliveryMode == .nmi || deliveryMode == .extINT {
      guard vector == 0 else { return nil }
    } else {
      // SMI, INIT and start-up are not device delivery modes.
      return nil
    }
    var low = UInt32(vector)
    low |= UInt32(deliveryMode.rawValue) << 8
    low |= (logicalDestination ? UInt32(1) : 0) << 11
    low |= UInt32(polarity.rawValue) << 13
    low |= UInt32(trigger.rawValue) << 15
    low |= (masked ? UInt32(1) : 0) << 16
    self.low = low
    self.high = UInt32(destination) << 24
  }
}

/// One interrupt-remapped IOAPIC redirection-table entry. In remappable
/// format delivery-mode is architecturally fixed, the old vector field is an
/// 8-bit subhandle, bit 11 carries bit 15 of the IRTE index, bit 48 selects
/// remappable format and bits 49...63 carry bits 0...14 of the index. The
/// interrupt's actual vector and destination live only in the referenced IRTE.
public struct X64IOAPICRemappableRedirectionEntry: Equatable, Sendable {
  public let low: UInt32
  public let high: UInt32

  @_semantics("tarwin.context.any")
  public init(
    subhandle: UInt8,
    polarity: X64InterruptPolarity = .high,
    trigger: X64InterruptTrigger = .edge,
    masked: Bool = true,
    interruptRemappingIndex index: UInt16
  ) {
    var low = UInt32(subhandle)
    low |= UInt32(index >> 15) << 11
    low |= UInt32(polarity.rawValue) << 13
    low |= UInt32(trigger.rawValue) << 15
    low |= (masked ? UInt32(1) : 0) << 16
    self.low = low
    self.high = (UInt32(1) << 16) | (UInt32(index & 0x7fff) << 17)
  }
}

/// The message-signalled interrupt write a device is programmed to perform
/// for one run of VT-d interrupt-remapping entries. In remappable format the
/// message names table entries, never a vector or CPU: those live only in the
/// IRTEs. Data is zero so a multiple-message MSI capability can add its own
/// message number as the subhandle; MSI-X programming uses the same message
/// with a count of one because each MSI-X vector owns its table slot.
public struct X64MSIRemappableMessage: Equatable, Sendable {
  public let address: UInt64
  public let data: UInt32

  /// Encode the message whose first interrupt-remapping index is `index`.
  /// `messageCount` is the consecutive entry run the device may raise through
  /// the low data bits and is architectural evidence only for the run's
  /// shape: it must be a nonzero power of two no wider than MSI's 32-message
  /// capability and entirely inside the caller-proven table capacity, which
  /// is the architectural power-of-two table size. VT-d forms the effective
  /// entry as `index + n` for message number `n`, so the index itself is not
  /// required to be aligned. The encoded address
  /// carries index bits 14...0 at bits 19...5, index bit 15
  /// at bit 2, the subhandle-valid bit at bit 3 and the remappable-format
  /// bit at bit 4 beneath the architectural 0xfee message-signalling prefix.
  @_semantics("tarwin.context.any")
  public init?(index: UInt32, messageCount: UInt32 = 1, tableEntries: UInt32) {
    guard tableEntries >= 2, tableEntries <= 65_536,
      tableEntries & (tableEntries - 1) == 0,
      messageCount != 0, messageCount <= 32,
      messageCount & (messageCount - 1) == 0,
      index < tableEntries,
      messageCount <= tableEntries - index
    else { return nil }
    let wideIndex = UInt64(index)
    address = 0xfee0_0000
      | ((wideIndex & 0x7fff) << 5)
      | (1 << 4) | (1 << 3)
      | ((wideIndex >> 15) << 2)
    data = 0
  }
}

/// One remappable-format VT-d interrupt-remapping table entry. Posted
/// interrupt descriptors and guest-mode IRTEs belong to the hypervisor
/// composition and are deliberately outside this device-interrupt form.
public struct X64InterruptRemappingEntry: Equatable, Sendable {
  public let low: UInt64
  public let high: UInt64

  /// `sourceValidationType` and `sourceValidationQualifier` are the IRTE's
  /// architectural SVT/SQ fields. A nil source identifier requires both fields
  /// to be zero (no source validation); a non-nil identifier requires nonzero
  /// validation selected by the platform's remapping policy.
  @_semantics("tarwin.context.any")
  public init?(
    vector: UInt8,
    destination: UInt32,
    deliveryMode: X64InterruptDeliveryMode = .fixed,
    trigger: X64InterruptTrigger = .edge,
    logicalDestination: Bool = false,
    redirectionHint: Bool = false,
    faultProcessingDisabled: Bool = false,
    sourceID: UInt16? = nil,
    sourceValidationType: UInt64 = 0,
    sourceValidationQualifier: UInt64 = 0
  ) {
    if deliveryMode == .fixed {
      guard X64DeviceVectorSpace.validDeviceVector(vector) else { return nil }
    } else if deliveryMode == .nmi {
      guard vector == 0 else { return nil }
    } else {
      return nil
    }
    if sourceID == nil {
      guard sourceValidationType == 0, sourceValidationQualifier == 0 else { return nil }
    } else {
      guard sourceValidationType > 0, sourceValidationType <= 3,
        sourceValidationQualifier <= 3
      else { return nil }
    }
    var low = UInt64(1)  // present
    low |= (faultProcessingDisabled ? UInt64(1) : 0) << 1
    low |= (logicalDestination ? UInt64(1) : 0) << 2
    low |= (redirectionHint ? UInt64(1) : 0) << 3
    low |= trigger.rawValue << 4
    low |= deliveryMode.rawValue << 5
    low |= UInt64(vector) << 16
    low |= UInt64(destination) << 32
    self.low = low

    var high = UInt64(sourceID ?? 0)
    high |= sourceValidationQualifier << 16
    high |= sourceValidationType << 18
    self.high = high
  }
}

/// Serialize one 16-byte IRTE at a validated table index. The table itself is
/// caller-owned contiguous physical memory and is never written while the
/// remapping unit can consume the entry.
// Invariant: The guards proved `index < capacity`, a non-nil base and that
// the table holds the 16 bytes at `index * 16`; both words are stored inside
// them. The caller owns the table and the remapping unit cannot consume the
// entry during the write.
@_semantics("tarwin.context.any")
public func x64WriteInterruptRemappingEntry(
  into table: UnsafeMutableRawBufferPointer,
  entry: X64InterruptRemappingEntry,
  index: UInt32,
  capacity: UInt32
) -> Bool {
  guard index < capacity, capacity != 0, let base = table.baseAddress else { return false }
  let byteOffset = UInt64(index) * 16
  guard byteOffset <= UInt64(Int.max), table.count >= Int(byteOffset) + 16 else { return false }
  unsafe base.storeBytes(of: entry.low.littleEndian, toByteOffset: Int(byteOffset), as: UInt64.self)
  unsafe base.storeBytes(of: entry.high.littleEndian, toByteOffset: Int(byteOffset) + 8, as: UInt64.self)
  return true
}
