/// AMD-Vi control and status register images (Tarwin §18.1). These types
/// carry the architectural bit positions needed to start Tarwin's supported
/// unit profile, stop and restart individual logs during recovery and decode
/// write-one-to-clear interrupt or overflow evidence. They do not perform
/// MMIO, prove register extent, quiesce devices or make recovery policy.

/// Architectural invalidation-timeout field values in control bits 7...5.
/// Field value seven is reserved evidence and has no case here.
public enum X64AmdViInvalidationTimeout: UInt8, Equatable, Sendable {
  case none = 0
  case oneMillisecond = 1
  case tenMilliseconds = 2
  case oneHundredMilliseconds = 3
  case oneSecond = 4
  case tenSeconds = 5
  case oneHundredSeconds = 6
}

/// An exact AMD-Vi control-register image. The static bit values are the
/// ownership-significant architectural fields composition programs. The
/// architectural bits Tarwin manages are cleared and then rewritten as one
/// complete image so a firmware-left enable cannot become ownership by
/// accident; unmanaged bits outside a narrow platform-configuration mask are
/// rejected as unsupported machine state rather than silently adopted.
public struct X64AmdViControl: Equatable, Sendable {
  public let rawValue: UInt64

  public static let unitEnable: UInt64 = 1
  public static let hyperTransportTunnelEnable: UInt64 = 1 << 1
  public static let eventLogEnable: UInt64 = 1 << 2
  public static let eventInterruptEnable: UInt64 = 1 << 3
  public static let completionWaitInterruptEnable: UInt64 = 1 << 4
  public static let commandBufferEnable: UInt64 = 1 << 12
  public static let pageRequestLogEnable: UInt64 = 1 << 13
  public static let pageRequestInterruptEnable: UInt64 = 1 << 14
  public static let pageRequestsEnable: UInt64 = 1 << 15
  public static let guestTranslationEnable: UInt64 = 1 << 16
  public static let guestAPICFormatEnable: UInt64 = 1 << 17
  /// Architectural control-field value one in bits 43...44, selecting the
  /// 2,048-entry interrupt-remap table mode. Field values two and three are
  /// reserved machine evidence and are never generated here.
  public static let interruptTables2KMode: UInt64 = UInt64(1) << 43
  public static let interruptTableModeMask: UInt64 = UInt64(3) << 43
  public static let enhancedPageRequestHandlingEnable: UInt64 = UInt64(1) << 45
  public static let interruptTableX2APICDestinations: UInt64 = UInt64(1) << 50
  public static let timeoutMask: UInt64 = 7 << 5
  /// Architectural timeout encoding for a one-second device invalidation
  /// answer budget in the composition using this package.
  public static let timeoutOneSecond: UInt64 = 4 << 5

  /// Dynamic state firmware may have left enabled. Tarwin never adopts such
  /// state because it cannot prove ownership of the memory it names.
  public static let firmwareDynamicState: UInt64 = unitEnable | eventLogEnable
    | commandBufferEnable | pageRequestLogEnable | pageRequestInterruptEnable
    | pageRequestsEnable | guestTranslationEnable


  /// HyperTransport routing and ordering configuration bits. Unlike optional
  /// logging, virtualization, dual-ring or automatic-response controls, these
  /// bits can describe how the platform wires the unit and are the only
  /// unmanaged control bits the supported-profile constructor preserves.
  public static let preservablePlatformConfiguration: UInt64 = hyperTransportTunnelEnable
    | (0xf << 8)

  /// Both controls required for x2APIC-capable 128-bit interrupt entries.
  public static let wideInterruptEntries: UInt64 = guestAPICFormatEnable
    | interruptTableX2APICDestinations

  private static let profileMask = unitEnable | eventLogEnable | eventInterruptEnable
    | completionWaitInterruptEnable
    | timeoutMask | commandBufferEnable | pageRequestLogEnable | pageRequestInterruptEnable
    | pageRequestsEnable | guestTranslationEnable | guestAPICFormatEnable
    | interruptTableModeMask
    | enhancedPageRequestHandlingEnable | interruptTableX2APICDestinations

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  private func setting(_ bit: UInt64, to enabled: Bool) -> Self {
    Self(rawValue: enabled ? rawValue | bit : rawValue & ~bit)
  }

  /// The architectural timeout field, or nil for reserved field value seven.
  @_semantics("tarwin.context.any")
  public var invalidationTimeout: X64AmdViInvalidationTimeout? {
    X64AmdViInvalidationTimeout(rawValue: UInt8((rawValue >> 5) & 7))
  }

  @_semantics("tarwin.context.any")
  public var unitEnabled: Bool { rawValue & Self.unitEnable != 0 }

  @_semantics("tarwin.context.any")
  public var eventLogEnabled: Bool { rawValue & Self.eventLogEnable != 0 }

  @_semantics("tarwin.context.any")
  public var eventInterruptEnabled: Bool { rawValue & Self.eventInterruptEnable != 0 }

  @_semantics("tarwin.context.any")
  public var completionWaitInterruptEnabled: Bool {
    rawValue & Self.completionWaitInterruptEnable != 0
  }

  @_semantics("tarwin.context.any")
  public var commandBufferEnabled: Bool { rawValue & Self.commandBufferEnable != 0 }

  @_semantics("tarwin.context.any")
  public var pageRequestLogEnabled: Bool { rawValue & Self.pageRequestLogEnable != 0 }

  @_semantics("tarwin.context.any")
  public var pageRequestInterruptEnabled: Bool {
    rawValue & Self.pageRequestInterruptEnable != 0
  }

  @_semantics("tarwin.context.any")
  public var pageRequestsEnabled: Bool { rawValue & Self.pageRequestsEnable != 0 }

  @_semantics("tarwin.context.any")
  public var guestTranslationEnabled: Bool { rawValue & Self.guestTranslationEnable != 0 }

  @_semantics("tarwin.context.any")
  public var guestAPICFormatEnabled: Bool { rawValue & Self.guestAPICFormatEnable != 0 }

  @_semantics("tarwin.context.any")
  public var x2APICInterruptsEnabled: Bool {
    rawValue & Self.interruptTableX2APICDestinations != 0
  }

  /// The raw architectural interrupt-table mode field in control bits
  /// 43...44. Zero is legacy 512-entry geometry, one is 2K geometry and two
  /// or three are reserved machine evidence.
  @_semantics("tarwin.context.any")
  public var interruptTableModeField: UInt8 {
    UInt8((rawValue & Self.interruptTableModeMask) >> 43)
  }

  /// Whether the architectural interrupt-table mode field is exactly the
  /// 2K value. Reserved values are false rather than capability evidence.
  @_semantics("tarwin.context.any")
  public var interruptTables2KModeEnabled: Bool {
    rawValue & Self.interruptTableModeMask == Self.interruptTables2KMode
  }

  @_semantics("tarwin.context.any")
  public var enhancedPageRequestHandlingEnabled: Bool {
    rawValue & Self.enhancedPageRequestHandlingEnable != 0
  }

  /// Construct the not-yet-unit-enabled control image of Tarwin's supported
  /// profile. The image deliberately manages only the architectural bits named
  /// by the inputs. Outside those bits it preserves only the narrow HyperTransport
  /// platform configuration named by `preservablePlatformConfiguration` and
  /// rejects every other unmanaged bit as unsupported machine state.
  /// x2APIC interrupt remapping is conjunctive guest-APIC-format plus XT
  /// control because Tarwin's entries are the 128-bit form with 32-bit
  /// destinations. Enhanced page-request handling is meaningful only when the
  /// page-request service itself is enabled; requesting it otherwise is
  /// contradictory composition evidence, not a bit to set speculatively.
  /// `interruptTables2K` is admitted only after composition intersects EFR2
  /// machine evidence; the control image is the machine mode selection, not
  /// proof that the unit supports it.
  @_semantics("tarwin.context.any")
  public static func supportedRunningImage(
    preserving preserved: UInt64,
    invalidationTimeout: X64AmdViInvalidationTimeout,
    eventInterrupt: Bool,
    completionWaitInterrupt: Bool,
    pageRequestService: Bool,
    guestTranslation: Bool,
    x2APICInterruptRemapping: Bool,
    enhancedPageRequests: Bool,
    interruptTables2K: Bool = false
  ) -> Self? {
    guard !enhancedPageRequests || pageRequestService else { return nil }
    // Fail closed on any unmanaged bit outside narrow platform wiring and
    // ordering configuration. In particular, dual-log mode, guest-APIC logging,
    // automatic page responses, virtual-IOMMU controls, device-table
    // segmentation and must-be-zero high bits are never silently preserved as
    // if the supported single-ring profile owned them.
    guard preserved & ~(profileMask | Self.preservablePlatformConfiguration) == 0
    else { return nil }
    var value = preserved & Self.preservablePlatformConfiguration
    value |= UInt64(invalidationTimeout.rawValue) << 5
    value |= Self.eventLogEnable | Self.commandBufferEnable
    if eventInterrupt { value |= Self.eventInterruptEnable }
    if completionWaitInterrupt { value |= Self.completionWaitInterruptEnable }
    if pageRequestService {
      value |= Self.pageRequestLogEnable | Self.pageRequestInterruptEnable | Self.pageRequestsEnable
    }
    if guestTranslation { value |= Self.guestTranslationEnable }
    if x2APICInterruptRemapping { value |= Self.wideInterruptEntries }
    if interruptTables2K { value |= Self.interruptTables2KMode }
    if enhancedPageRequests { value |= Self.enhancedPageRequestHandlingEnable }
    return Self(rawValue: value)
  }

  /// The same image with the unit-enable bit set. AMD-Vi requires the table
  /// and ring setup image to be written before this separate enable step.
  @_semantics("tarwin.context.any")
  public func withUnitEnabled() -> Self { setting(Self.unitEnable, to: true) }

  /// Stop or restart command-buffer execution without touching any other
  /// control bit. A stopped buffer makes already queued execution uncertain;
  /// composition owns draining, ring reset and retry policy.
  @_semantics("tarwin.context.any")
  public func withCommandBufferEnabled(_ enabled: Bool) -> Self {
    setting(Self.commandBufferEnable, to: enabled)
  }

  /// Stop or restart event logging without touching any other control bit.
  @_semantics("tarwin.context.any")
  public func withEventLogEnabled(_ enabled: Bool) -> Self {
    setting(Self.eventLogEnable, to: enabled)
  }

  /// Enable or suppress event-log interrupt publication without touching any
  /// other control bit. During overflow recovery this transition is separate
  /// from restarting the log so the interrupt edge cannot precede ownership
  /// of the control image that enables production again.
  @_semantics("tarwin.context.any")
  public func withEventInterruptEnabled(_ enabled: Bool) -> Self {
    setting(Self.eventInterruptEnable, to: enabled)
  }

  /// Stop or restart the page-request log without touching any other control
  /// bit. Overflow restart requires composition to drain every present record
  /// and clear the status overflow evidence first; this method is only the
  /// exact control-bit transition.
  @_semantics("tarwin.context.any")
  public func withPageRequestLogEnabled(_ enabled: Bool) -> Self {
    setting(Self.pageRequestLogEnable, to: enabled)
  }

  /// Enable or suppress page-request interrupt publication without touching
  /// any other control bit. The interrupt is restored before the log control
  /// during overflow recovery, never after new records may already have been
  /// produced.
  @_semantics("tarwin.context.any")
  public func withPageRequestInterruptEnabled(_ enabled: Bool) -> Self {
    setting(Self.pageRequestInterruptEnable, to: enabled)
  }
}

/// Decoded AMD-Vi status-register evidence. Interrupt and overflow bits are
/// write-one-to-clear machine evidence; the running bits are not cleared by
/// those writes. A value of all ones is not represented as a special object
/// here because register access and all-ones fault evidence belong to the
/// MMIO owner.
public struct X64AmdViStatus: Equatable, Sendable {
  public let rawValue: UInt64

  public static let eventLogOverflow: UInt64 = 1
  public static let eventInterruptStatus: UInt64 = 1 << 1
  public static let completionWaitInterruptStatus: UInt64 = 1 << 2
  public static let eventLogRunning: UInt64 = 1 << 3
  public static let commandBufferRunning: UInt64 = 1 << 4
  public static let pageRequestOverflow: UInt64 = 1 << 5
  public static let pageRequestInterruptStatus: UInt64 = 1 << 6
  public static let pageRequestsRunning: UInt64 = 1 << 7
  public static let guestAPICLogRunning: UInt64 = 1 << 8
  public static let guestAPICLogOverflow: UInt64 = 1 << 9
  public static let guestAPICLogInterrupt: UInt64 = 1 << 10

  /// Status value that acknowledges only the event-overflow bit.
  public static let clearEventOverflow = Self(rawValue: eventLogOverflow)
  /// Status value that acknowledges only the event-log interrupt bit.
  public static let clearEventInterrupt = Self(rawValue: eventInterruptStatus)
  /// Status value that acknowledges only the completion-wait interrupt bit.
  public static let clearCompletionWaitInterrupt = Self(rawValue: completionWaitInterruptStatus)
  /// Status value that acknowledges only the page-request overflow bit.
  public static let clearPageRequestOverflow = Self(rawValue: pageRequestOverflow)
  /// Status value that acknowledges only the page-request interrupt bit.
  public static let clearPageRequestInterrupt = Self(rawValue: pageRequestInterruptStatus)

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var eventOverflow: Bool { rawValue & Self.eventLogOverflow != 0 }

  @_semantics("tarwin.context.any")
  public var eventInterrupt: Bool { rawValue & Self.eventInterruptStatus != 0 }

  @_semantics("tarwin.context.any")
  public var completionWaitInterrupt: Bool {
    rawValue & Self.completionWaitInterruptStatus != 0
  }

  @_semantics("tarwin.context.any")
  public var eventLogIsRunning: Bool { rawValue & Self.eventLogRunning != 0 }

  @_semantics("tarwin.context.any")
  public var commandBufferIsRunning: Bool { rawValue & Self.commandBufferRunning != 0 }

  @_semantics("tarwin.context.any")
  public var pageRequestOverflowed: Bool { rawValue & Self.pageRequestOverflow != 0 }

  @_semantics("tarwin.context.any")
  public var pageRequestInterrupt: Bool { rawValue & Self.pageRequestInterruptStatus != 0 }

  @_semantics("tarwin.context.any")
  public var pageRequestLogRunning: Bool { rawValue & Self.pageRequestsRunning != 0 }

  @_semantics("tarwin.context.any")
  public var guestAPICLogIsRunning: Bool { rawValue & Self.guestAPICLogRunning != 0 }

  @_semantics("tarwin.context.any")
  public var guestAPICLogOverflowed: Bool { rawValue & Self.guestAPICLogOverflow != 0 }

  @_semantics("tarwin.context.any")
  public var guestAPICLogInterrupt: Bool { rawValue & Self.guestAPICLogInterrupt != 0 }

  /// Whether every log Tarwin enabled for the selected profile reports its
  /// running bit. A stopped command buffer or log after enablement is machine
  /// failure evidence, never simply a quiet unit.
  @_semantics("tarwin.context.any")
  public func running(pageRequestService: Bool) -> Bool {
    eventLogIsRunning && commandBufferIsRunning && (!pageRequestService || pageRequestLogRunning)
  }
}
