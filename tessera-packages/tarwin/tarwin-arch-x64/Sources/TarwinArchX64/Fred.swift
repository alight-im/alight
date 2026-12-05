/// Flexible Return and Event Delivery (FRED), the optional x64 event-delivery
/// mechanism Tarwin uses when the processor enumerates it (Tarwin §5.1).
///
/// These types decode only architectural facts. They deliberately do not map
/// an event onto Tarwin's vector-independent software frame: that is the entry
/// assembly's work, and no event metadata is discarded here before that work.

/// CR4.FRED, the control that makes event delivery use FRED rather than the
/// legacy interrupt-descriptor table.
public enum X64FREDControl {
  public static let cr4Bit: UInt64 = UInt64(1) << 32
}

/// FRED's model-specific registers. `pl0ShadowStack` is the same MSR CET
/// already uses for ring zero; the others are FRED's new register range.
public enum X64FREDMSR {
  public static let rsp0: UInt32 = 0x1cc
  public static let rsp1: UInt32 = 0x1cd
  public static let rsp2: UInt32 = 0x1ce
  public static let rsp3: UInt32 = 0x1cf
  public static let stackLevels: UInt32 = 0x1d0
  public static let ssp1: UInt32 = 0x1d1
  public static let ssp2: UInt32 = 0x1d2
  public static let ssp3: UInt32 = 0x1d3
  public static let config: UInt32 = 0x1d4
  public static let pl0ShadowStack: UInt32 = 0x6a4
}

/// The architectural event-type field of a FRED SS word. Value one and values
/// above seven are reserved, so they have no case and never decode as another
/// event kind.
public enum X64FREDEventType: UInt8, Equatable, Sendable {
  case externalInterrupt = 0
  case nonMaskableInterrupt = 2
  case hardwareException = 3
  case softwareInterrupt = 4
  case privilegedSoftwareException = 5
  case softwareException = 6
  case other = 7
}

/// The CS word of a FRED frame: the interrupted code selector, the FRED stack
/// level at which the event arrived, and whether the processor was waiting for
/// an event.
public struct X64FREDCS: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~UInt64(0x7ffff) == 0 else { return nil }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public init?(selector: UInt16, stackLevel: UInt8, waitingForEvent: Bool) {
    guard stackLevel < 4 else { return nil }
    rawValue = UInt64(selector)
      | UInt64(stackLevel) << 16
      | (waitingForEvent ? UInt64(1) << 18 : 0)
  }

  @_semantics("tarwin.context.any")
  public var selector: UInt16 { UInt16(rawValue & 0xffff) }
  @_semantics("tarwin.context.any")
  public var stackLevel: UInt8 { UInt8((rawValue >> 16) & 3) }
  @_semantics("tarwin.context.any")
  public var waitingForEvent: Bool { rawValue & (UInt64(1) << 18) != 0 }
}

/// The SS word of a FRED frame. As well as the interrupted stack selector it
/// carries the event vector, type and instruction length that the IDT frame
/// cannot represent uniformly. Reserved bits must be zero and the duplicated
/// NMI fact must agree with the event type; otherwise the word is not
/// architectural evidence and dispatch must fail closed.
public struct X64FREDEventInfo: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    let reserved = (UInt64(0x1fff) << 19)
      | (UInt64(0xff) << 40)
      | (UInt64(0xf) << 52)
      | (UInt64(1) << 59)
    guard rawValue & reserved == 0 else { return nil }
    let typeBits = UInt8((rawValue >> 48) & 0xf)
    guard let type = X64FREDEventType(rawValue: typeBits) else { return nil }
    let nmiBit = rawValue & (UInt64(1) << 18) != 0
    guard nmiBit == (type == .nonMaskableInterrupt) else { return nil }
    let vector = UInt8((rawValue >> 32) & 0xff)
    let nested = rawValue & (UInt64(1) << 58) != 0
    guard !(nested && vector == X64ExceptionVector.doubleFault.rawValue) else { return nil }
    let instructionLength = UInt8((rawValue >> 60) & 0xf)
    switch type {
    case .externalInterrupt, .nonMaskableInterrupt, .hardwareException:
      guard instructionLength == 0 else { return nil }
    case .softwareInterrupt, .privilegedSoftwareException, .softwareException, .other:
      break
    }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public init?(
    selector: UInt16, stiState: Bool, softwareEvent: Bool, vector: UInt8,
    type: X64FREDEventType, inEnclave: Bool, longMode: Bool, nested: Bool,
    instructionLength: UInt8
  ) {
    guard instructionLength < 16 else { return nil }
    var value = UInt64(selector)
    if stiState { value |= UInt64(1) << 16 }
    if softwareEvent { value |= UInt64(1) << 17 }
    if type == .nonMaskableInterrupt { value |= UInt64(1) << 18 }
    value |= UInt64(vector) << 32
    value |= UInt64(type.rawValue) << 48
    if inEnclave { value |= UInt64(1) << 56 }
    if longMode { value |= UInt64(1) << 57 }
    if nested { value |= UInt64(1) << 58 }
    value |= UInt64(instructionLength) << 60
    self.init(rawValue: value)
  }

  @_semantics("tarwin.context.any")
  public var selector: UInt16 { UInt16(rawValue & 0xffff) }
  @_semantics("tarwin.context.any")
  public var stiState: Bool { rawValue & (UInt64(1) << 16) != 0 }
  @_semantics("tarwin.context.any")
  public var softwareEvent: Bool { rawValue & (UInt64(1) << 17) != 0 }
  @_semantics("tarwin.context.any")
  public var vector: UInt8 { UInt8((rawValue >> 32) & 0xff) }
  @_semantics("tarwin.context.any")
  public var type: X64FREDEventType {
    // The initializer rejects reserved values, so this never fails.
    X64FREDEventType(rawValue: UInt8((rawValue >> 48) & 0xf)) ?? .externalInterrupt
  }
  @_semantics("tarwin.context.any")
  public var inEnclave: Bool { rawValue & (UInt64(1) << 56) != 0 }
  @_semantics("tarwin.context.any")
  public var longMode: Bool { rawValue & (UInt64(1) << 57) != 0 }
  @_semantics("tarwin.context.any")
  public var nested: Bool { rawValue & (UInt64(1) << 58) != 0 }
  @_semantics("tarwin.context.any")
  public var instructionLength: UInt8 { UInt8((rawValue >> 60) & 0xf) }
}

/// IA32_FRED_CONFIG as Tarwin programs it. The low twelve bits are shared
/// between control fields and the page-aligned entry point: bits [1:0] are
/// the live current stack level, bit 3 requests the eight-byte shadow-stack
/// decrement when delivery does not change stacks, bits [8:6] reserve
/// redzone frames of 64 bytes, and bits [10:9] are the stack level of events
/// that have no vector-specific level. Bit 2, bits [5:4] and bit 11 are
/// reserved. The architectural user entry is the 4 KiB-aligned address in
/// the upper bits; the kernel entry is exactly 256 bytes later.
public struct X64FREDConfiguration: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64, la57: Bool = false) {
    guard rawValue & 0x834 == 0 else { return nil }
    let entry = rawValue & ~UInt64(0xfff)
    guard entry != 0, x64CanonicalKernelAddress(entry, la57: la57),
      x64CanonicalKernelAddress(entry + 256, la57: la57)
    else { return nil }
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public init?(
    entryPoint: UInt64, redzone64ByteFrames: UInt8, interruptStackLevel: UInt8,
    la57: Bool = false
  ) {
    guard redzone64ByteFrames < 8, interruptStackLevel < 4,
      entryPoint != 0, entryPoint & 0xfff == 0
    else { return nil }
    self.init(
      rawValue: entryPoint
        | UInt64(redzone64ByteFrames) << 6
        | UInt64(interruptStackLevel) << 9,
      la57: la57)
  }

  @_semantics("tarwin.context.any")
  public var userEntryPoint: UInt64 { rawValue & ~UInt64(0xfff) }
  @_semantics("tarwin.context.any")
  public var kernelEntryPoint: UInt64 { userEntryPoint + 256 }
  @_semantics("tarwin.context.any")
  public var currentStackLevel: UInt8 { UInt8(rawValue & 3) }
  @_semantics("tarwin.context.any")
  public var decrementsShadowStack: Bool { rawValue & 8 != 0 }
  @_semantics("tarwin.context.any")
  public var redzoneBytes: UInt64 { ((rawValue >> 6) & 7) * 64 }
  @_semantics("tarwin.context.any")
  public var interruptStackLevel: UInt8 { UInt8((rawValue >> 9) & 3) }
}

/// IA32_FRED_STKLVLS: two stack-level bits for each of exception vectors
/// 0...31. Every bit is architectural encoding space, so the raw value needs
/// no reserved-bit validation; vectors outside the first architected thirty-
/// two are not representable here and take IA32_FRED_CONFIG's interrupt level.
public struct X64FREDExceptionStackLevels: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64 = 0) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public func level(vector: UInt8) -> UInt8? {
    guard vector < 32 else { return nil }
    return UInt8((rawValue >> (UInt64(vector) * 2)) & 3)
  }

  /// Return the image with one vector's level replaced. Levels above three
  /// and vectors above 31 are architecturally unrepresentable.
  @_semantics("tarwin.context.any")
  public func setting(vector: UInt8, level: UInt8) -> Self? {
    guard vector < 32, level < 4 else { return nil }
    let shift = UInt64(vector) * 2
    return Self(rawValue: (rawValue & ~(UInt64(3) << shift)) | UInt64(level) << shift)
  }
}

/// Offsets of the eight quadwords of one architected FRED frame, in byte
/// order from its base. The final quadword is reserved and must be zero.
public enum X64FREDFrameLayout {
  public static let errorCode = 0
  public static let rip = 8
  public static let cs = 16
  public static let rflags = 24
  public static let rsp = 32
  public static let ssAndEvent = 40
  public static let eventData = 48
  public static let reserved = 56
  public static let bytes = 64
  public static let alignment = 64
}

/// One decoded architected FRED frame. Unlike an IDT frame it always has an
/// error-code word; for an event without one the processor writes zero.
public struct X64FREDFrame: Equatable, Sendable {
  public let errorCode: UInt64
  public let rip: UInt64
  public let cs: X64FREDCS
  public let rflags: UInt64
  public let rsp: UInt64
  public let eventInfo: X64FREDEventInfo
  public let eventData: UInt64

  @_semantics("tarwin.context.any")
  public init(
    errorCode: UInt64, rip: UInt64, cs: X64FREDCS, rflags: UInt64, rsp: UInt64,
    eventInfo: X64FREDEventInfo, eventData: UInt64
  ) {
    self.errorCode = errorCode
    self.rip = rip
    self.cs = cs
    self.rflags = rflags
    self.rsp = rsp
    self.eventInfo = eventInfo
    self.eventData = eventData
  }

  @_semantics("tarwin.context.any")
  public init?(
    errorCode: UInt64, rip: UInt64, csRaw: UInt64, rflags: UInt64, rsp: UInt64,
    eventInfoRaw: UInt64, eventData: UInt64, reserved: UInt64
  ) {
    guard reserved == 0, let cs = X64FREDCS(rawValue: csRaw),
      let eventInfo = X64FREDEventInfo(rawValue: eventInfoRaw)
    else { return nil }
    self.init(
      errorCode: errorCode, rip: rip, cs: cs, rflags: rflags, rsp: rsp,
      eventInfo: eventInfo, eventData: eventData)
  }

  /// The architectural quadword at a frame word index, or nil outside 0...7.
  /// Index seven is zero: decoding rejected a nonzero reserved word.
  @_semantics("tarwin.context.any")
  public func word(_ index: Int) -> UInt64? {
    switch index {
    case 0: errorCode
    case 1: rip
    case 2: cs.rawValue
    case 3: rflags
    case 4: rsp
    case 5: eventInfo.rawValue
    case 6: eventData
    case 7: 0
    default: nil
    }
  }
}
