/// One decoded x64 IDT gate.  Tarwin uses interrupt gates for exceptions and
/// device interrupts so entry begins with IF clear; trap gates would make the
/// nesting discipline depend on the causing vector and are not used.
public struct X64InterruptDescriptor: Equatable, Sendable {
  public var low: UInt64
  public var high: UInt64

  /// Encode a present 64-bit interrupt gate.  `ist` is zero for the common
  /// per-CPU exception stack and nonzero only for the composition's dedicated
  /// NMI/double-fault/machine-check stacks.  Tarwin's kernel image is in the
  /// upper half, so low-half input is never a valid runtime gate target even
  /// though it is canonical on x64.
  @_semantics("tarwin.context.any")
  public init?(
    offset: UInt64, selector: UInt64 = X64SegmentLayout.kernelCode, ist: UInt8 = 0,
    la57: Bool = false
  ) {
    guard selector == X64SegmentLayout.kernelCode, ist <= 7,
      x64CanonicalKernelAddress(offset, la57: la57)
    else { return nil }
    let attributes: UInt64 = 0x8e
    low = (offset & 0xffff) | (selector << 16) | (UInt64(ist) << 32) | (attributes << 40)
      | (((offset >> 16) & 0xffff) << 48)
    high = offset >> 32
  }

  @_semantics("tarwin.context.any")
  public var offset: UInt64 {
    (low & 0xffff) | (((low >> 48) & 0xffff) << 16) | ((high & 0xffff_ffff) << 32)
  }

  @_semantics("tarwin.context.any")
  public var ist: UInt8 { UInt8((low >> 32) & 7) }
  @_semantics("tarwin.context.any")
  public var isPresentInterruptGate: Bool { (low >> 40) & 0xff == 0x8e }

  /// Byte offsets within a table of 16-byte entries.
  @_semantics("tarwin.context.any")
  public static func entryAddress(base: UInt64, vector: UInt16) -> UInt64? {
    guard base & 7 == 0 else { return nil }
    return base + UInt64(vector) * 16
  }
}

/// Encode the pseudodescriptor consumed by LIDT: limit first, then the 64-bit
/// table base.  The storage itself is the caller's pinned kernel memory.
// Invariant: The guard proved at least ten bytes at a non-nil base; the two
// stores cover bytes 0...9 and `storeBytes` makes no alignment demand.
@_semantics("tarwin.context.any")
public func x64WriteIDTPointer(into bytes: UnsafeMutableRawBufferPointer, base: UInt64, entries: Int) -> Bool {
  guard entries > 0, entries <= 256, bytes.count >= 10, base != 0,
    let p = bytes.baseAddress, UInt(bitPattern: p) & 1 == 0
  else { return false }
  unsafe p.storeBytes(of: UInt16(entries * 16 - 1).littleEndian, toByteOffset: 0, as: UInt16.self)
  unsafe p.storeBytes(of: base.littleEndian, toByteOffset: 2, as: UInt64.self)
  return true
}

/// x2APIC MSR numbers used by the architecture port.  Interaction itself is
/// serialized by the interrupt composition; these constants avoid spreading
/// architectural numbers through policy code.
public enum X64X2APICMSR {
  public static let apicBase: UInt32 = 0x1b
  public static let apicID: UInt32 = 0x802
  public static let version: UInt32 = 0x803
  public static let taskPriority: UInt32 = 0x808
  public static let processorPriority: UInt32 = 0x80a
  public static let eoi: UInt32 = 0x80b
  public static let logicalDestination: UInt32 = 0x80d
  public static let errorStatus: UInt32 = 0x828
  public static let spuriousVector: UInt32 = 0x80f
  /// In x2APIC mode this is one 64-bit interrupt-command MSR, not the xAPIC
  /// low half of a pair.
  public static let interruptCommand: UInt32 = 0x830
  public static let interruptCommandLow: UInt32 = interruptCommand
  public static let lvtTimer: UInt32 = 0x832
  public static let lvtThermal: UInt32 = 0x833
  public static let lvtPerformance: UInt32 = 0x834
  public static let lvtLINT0: UInt32 = 0x835
  public static let lvtLINT1: UInt32 = 0x836
  public static let lvtError: UInt32 = 0x837
  public static let timerInitialCount: UInt32 = 0x838
  public static let timerCurrentCount: UInt32 = 0x839
  public static let timerDivide: UInt32 = 0x83e
  public static let tscDeadline: UInt32 = 0x6e0
  public static let selfIPI: UInt32 = 0x83f
}

/// Validate an x2APIC ICR low-half value for the fixed, physical, edge IPIs
/// Tarwin uses for reschedule, remote calls and CPU stopping.  Level/deassert
/// forms, logical destinations and broadcast shorthand are composition errors.
@_semantics("tarwin.context.any")
public func x64FixedPhysicalIPI(vector: UInt8, destinationShorthand: UInt8 = 0) -> UInt64? {
  guard vector >= 32, destinationShorthand == 0 else { return nil }
  return UInt64(vector)
}
