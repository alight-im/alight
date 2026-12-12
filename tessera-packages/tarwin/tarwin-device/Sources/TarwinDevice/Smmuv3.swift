/// Kernel-private SMMUv3 structure memory: stream tables, context
/// descriptors, queues and translation tables. Every allocation is
/// contiguous, pinned, exclusively owned, 4 KiB aligned and zero-filled
/// before it returns. publish stores one aligned little-endian word
/// atomically and makes it visible to the unit (including cache maintenance
/// when the unit is not coherent) before return.
public protocol Smmuv3Memory: ~Copyable {
  mutating func allocate(pages: UInt32) -> UInt64?
  mutating func word(_ physical: UInt64) -> UInt64?
  mutating func publish(_ physical: UInt64, _ value: UInt64) -> Bool
}

/// Ordered Device-nGnRE access to both 64 KiB register pages. expired is
/// relative to a platform monotonic deadline, not a poll count.
public protocol Smmuv3Registers: ~Copyable {
  mutating func read32(_ offset: UInt32) -> UInt32
  mutating func read64(_ offset: UInt32) -> UInt64
  mutating func write32(_ offset: UInt32, _ value: UInt32)
  mutating func write64(_ offset: UInt32, _ value: UInt64)
  mutating func expired() -> Bool
}

enum Smmuv3Reg {
  static let idr0: UInt32 = 0x00, idr1: UInt32 = 0x04, idr5: UInt32 = 0x14
  static let cr0: UInt32 = 0x20, cr0Ack: UInt32 = 0x24, cr1: UInt32 = 0x28, cr2: UInt32 = 0x2c
  static let gbpa: UInt32 = 0x44, irqCtrl: UInt32 = 0x50, irqCtrlAck: UInt32 = 0x54
  static let gerror: UInt32 = 0x60, gerrorN: UInt32 = 0x64
  static let gerrorIrqAddress: UInt32 = 0x68, gerrorIrqData: UInt32 = 0x70
  static let gerrorIrqAttributes: UInt32 = 0x74
  static let streamBase: UInt32 = 0x80, streamConfig: UInt32 = 0x88
  static let commandBase: UInt32 = 0x90, commandProd: UInt32 = 0x98, commandCons: UInt32 = 0x9c
  static let eventBase: UInt32 = 0xa0, eventProd: UInt32 = 0x100a8, eventCons: UInt32 = 0x100ac
  static let eventIrqAddress: UInt32 = 0xb0, eventIrqData: UInt32 = 0xb8
  static let eventIrqAttributes: UInt32 = 0xbc
  static let pageRequestBase: UInt32 = 0xc0, pageRequestProd: UInt32 = 0x100c8
  static let pageRequestCons: UInt32 = 0x100cc
  static let pageRequestIrqAddress: UInt32 = 0xd0, pageRequestIrqData: UInt32 = 0xd8
  static let pageRequestIrqAttributes: UInt32 = 0xdc
  static let extent: UInt32 = 0x20000
}

struct Smmuv3Command {
  let low: UInt64, high: UInt64
  static let sync = Smmuv3Command(low: 0x46, high: 0)
  static let allConfiguration = Smmuv3Command(low: 0x04, high: 31)
  static let allNonSecureTranslations = Smmuv3Command(low: 0x30, high: 0)
  static let allHypervisorTranslations = Smmuv3Command(low: 0x20, high: 0)
  static func streamConfiguration(_ stream: UInt32) -> Smmuv3Command {
    Smmuv3Command(low: 0x03 | UInt64(stream) << 32, high: 1)
  }
  static func contextConfiguration(_ stream: UInt32, _ substream: UInt32) -> Smmuv3Command {
    Smmuv3Command(low: 0x05 | UInt64(substream) << 12 | UInt64(stream) << 32, high: 1)
  }
  static func address(_ asid: UInt16, _ address: UInt64) -> Smmuv3Command {
    Smmuv3Command(low: 0x12 | UInt64(asid) << 48, high: 1 | address & ~UInt64(4095))
  }
  static func addressSpace(_ asid: UInt16) -> Smmuv3Command {
    Smmuv3Command(low: 0x11 | UInt64(asid) << 48, high: 0)
  }
  static func deviceCache(
    _ stream: UInt32, _ substream: UInt32?, _ address: UInt64, _ span: UInt8
  ) -> Smmuv3Command {
    var low = 0x40 | UInt64(stream) << 32
    if let substream { low |= 1 << 11 | UInt64(substream) << 12 }
    return Smmuv3Command(low: low, high: UInt64(span) | address & ~UInt64(4095))
  }
  static func pageResponse(
    _ stream: UInt32, _ substream: UInt32?, _ group: UInt16, _ status: UInt64
  ) -> Smmuv3Command {
    var low = 0x41 | UInt64(stream) << 32
    if let substream { low |= 1 << 11 | UInt64(substream) << 12 }
    return Smmuv3Command(low: low, high: UInt64(group) | status << 12)
  }
}

/// One SMMUv3 architectural interrupt source that can use a message-signalled
/// doorbell. The command queue has no such interrupt; command completion is
/// consumed through its queue position.
public enum Smmuv3Interrupt: Equatable, Sendable {
  case globalError
  case eventQueue
  case pageRequestQueue
}

/// Why a stream transaction was terminated. Only `outsideDomain` and
/// `unassigned` describe device behaviour; `integrity` means the unit could
/// not use its own structures and is never attributed to a driver.
public enum Smmuv3EventKind: Equatable, Sendable {
  case outsideDomain
  case unassigned
  case integrity
}
public struct Smmuv3Event: Equatable, Sendable {
  public let kind: Smmuv3EventKind
  /// Architectural event number, for diagnostics only.
  public let code: UInt8
  public let stream: UInt32
  public let substream: UInt32?
  /// Input address and direction; meaningful for `outsideDomain` only.
  public let address: UInt64
  public let write: Bool
}
public enum Smmuv3EventPoll: Equatable, Sendable {
  case empty
  /// lost: the unit dropped at least one earlier record because the queue
  /// was full. The fenced set is then unknown; treat every stream as suspect.
  case event(Smmuv3Event, lost: Bool)
  case lost
  /// Impossible queue state or unreadable memory. Nothing was consumed.
  case fault
}

/// One SMMUv3 with stage 1 translation, AArch64 4 KiB tables, software-owned
/// little-endian structures and terminate-on-fault. The caller serializes all
/// use under the unit lock. No bypass configuration is ever written.
public struct Smmuv3Unit {
  public let streamBits: UInt8, substreamBits: UInt8, outputBits: UInt8
  public let maxAsid: UInt16
  public let coherent: Bool, ats: Bool, pageRequests: Bool
  public let messageSignalledInterrupts: Bool
  public let granule16K: Bool, granule64K: Bool
  let twoLevelContexts: Bool, stallSelectable: Bool, hypervisor: Bool
  let streams: UInt64, twoLevelStreams: Bool
  let commands: UInt64, commandBits: UInt8
  let events: UInt64, eventBits: UInt8
  let pageRequestQueue: UInt64, pageRequestBits: UInt8
  static let split: UInt8 = 8

  /// Whether this unit has a kernel-owned page-request queue to service.
  public var servicesPageRequests: Bool { pageRequestQueue != 0 }

  /// streamBits is the width the trusted platform routes (for example 16
  /// for one PCI segment); it never exceeds what the unit implements.
  public init?<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    registerBytes: UInt32, streamBits: UInt8, registers r: inout R, memory: inout M
  ) {
    guard registerBytes >= Smmuv3Reg.extent else { return nil }
    let idr0 = r.read32(Smmuv3Reg.idr0)
    let idr1 = r.read32(Smmuv3Reg.idr1)
    let idr5 = r.read32(Smmuv3Reg.idr5)
    guard idr0 != .max, idr1 != .max, idr5 != .max else { return nil }
    let stall = (idr0 >> 24) & 3
    // Stage 1, AArch64 tables, little-endian or mixed structures, a stall
    // model that can terminate, 4 KiB granule, software-placed tables/queues.
    guard idr0 & 2 != 0, idr0 & 8 != 0, (idr0 >> 21) & 3 != 3, stall < 2, idr5 & 16 != 0,
      idr1 & (3 << 29) == 0
    else { return nil }
    let output: UInt8
    switch idr5 & 7 {
    case 0: output = 32
    case 1: output = 36
    case 2: output = 40
    case 3: output = 42
    case 4: output = 44
    case 5, 6: output = 48  // 52-bit output needs LPA descriptors; use 48.
    default: return nil
    }
    let implemented = UInt8(idr1 & 63)
    let commandBits = min(UInt8((idr1 >> 21) & 31), 8)
    let eventBits = min(UInt8((idr1 >> 16) & 31), 7)
    let wantsPageRequests = idr0 & (1 << 16) != 0
    // Sixteen-byte entries, capped at one 4 KiB structure page exactly as
    // the command queue is. The register encodes a base-two logarithm, so
    // zero is one valid entry rather than absence of a queue.
    let pageRequestBits = min(UInt8((idr1 >> 11) & 31), 8)
    guard streamBits > 0, streamBits <= implemented, implemented <= 32, commandBits >= 2,
      eventBits >= 1
    else { return nil }
    let twoLevel = (idr0 >> 27) & 3 == 1 && streamBits > Self.split
    let bytes: UInt64 =
      twoLevel ? (UInt64(1) << (streamBits - Self.split)) * 8 : (UInt64(1) << streamBits) * 64
    guard twoLevel ? streamBits <= 28 : streamBits <= 16 else { return nil }
    let limit = (UInt64(1) << output) - 1
    guard let streams = memory.allocate(pages: UInt32((bytes + 4095) / 4096)),
      Self.aligned(streams, limit, bytes),
      let commands = memory.allocate(pages: 1), Self.aligned(commands, limit, 4096),
      let events = memory.allocate(pages: 1), Self.aligned(events, limit, 4096),
      streams != commands, streams != events, commands != events
    else { return nil }
    var pageRequestQueue: UInt64 = 0
    if wantsPageRequests {
      guard let queue = memory.allocate(pages: 1), Self.aligned(queue, limit, 4096),
        queue != streams, queue != commands, queue != events
      else { return nil }
      pageRequestQueue = queue
    }
    self.streamBits = streamBits
    substreamBits = min(UInt8((idr1 >> 6) & 31), 20)
    outputBits = output
    maxAsid = idr0 & (1 << 12) != 0 ? .max : 255
    coherent = idr0 & 16 != 0
    ats = idr0 & (1 << 10) != 0
    pageRequests = wantsPageRequests
    messageSignalledInterrupts = idr0 & (1 << 13) != 0
    granule16K = idr5 & 32 != 0
    granule64K = idr5 & 64 != 0
    twoLevelContexts = idr0 & (1 << 19) != 0
    stallSelectable = stall == 0
    hypervisor = idr0 & (1 << 9) != 0
    self.streams = streams
    twoLevelStreams = twoLevel
    self.commands = commands
    self.commandBits = commandBits
    self.events = events
    self.eventBits = eventBits
    self.pageRequestQueue = pageRequestQueue
    self.pageRequestBits = pageRequestBits
  }
  static func aligned(_ p: UInt64, _ limit: UInt64, _ bytes: UInt64) -> Bool {
    p != 0 && p & 4095 == 0 && bytes != 0 && p <= limit && bytes - 1 <= limit - p
  }
  var limit: UInt64 { (UInt64(1) << outputBits) - 1 }
  func page(_ p: UInt64) -> Bool { Self.aligned(p, limit, 4096) }

  private func acknowledged<R: Smmuv3Registers & ~Copyable>(
    _ offset: UInt32, _ value: UInt32, _ r: inout R
  ) -> Bool {
    while true {
      let now = r.read32(offset)
      if now == .max { return false }
      if now == value { return true }
      if r.expired() { return false }
    }
  }

  /// The boot fence of a unit firmware left disabled: make it abort every
  /// untranslated transaction, so no requester reaches memory between here
  /// and `start`. Reset leaves a unit bypassing, which `start` refuses.
  /// Only an idle unit is fenced (translation, queues and interrupts off, no
  /// latched global error); a unit already aborting is left untouched. The
  /// other bypass attributes keep their reset values. False means the unit
  /// was in use or did not take the update: keep every requester's bus
  /// mastering off and do not start it.
  public static func abortUntranslated<R: Smmuv3Registers & ~Copyable>(registers r: inout R)
    -> Bool
  {
    let before = r.read32(Smmuv3Reg.gbpa)
    guard before != .max, before & (1 << 31) == 0, r.read32(Smmuv3Reg.cr0) == 0,
      r.read32(Smmuv3Reg.cr0Ack) == 0, r.read32(Smmuv3Reg.irqCtrl) == 0, r.read32(Smmuv3Reg.irqCtrlAck) == 0,
      r.read32(Smmuv3Reg.gerror) == r.read32(Smmuv3Reg.gerrorN)
    else { return false }
    if before & (1 << 20) != 0 { return true }
    let wanted = before | 1 << 20
    r.write32(Smmuv3Reg.gbpa, wanted | 1 << 31)
    while true {
      let now = r.read32(Smmuv3Reg.gbpa)
      if now == wanted { return r.read32(Smmuv3Reg.cr0) == 0 }
      if now == .max || now & (1 << 31) == 0 || r.expired() { return false }
    }
  }

  /// Cold start only. The unit must be disabled with untranslated traffic
  /// aborted and no latched global error; an active or bypassing unit is
  /// never taken over. On failure keep every requester blocked: the abort
  /// policy is left in place and nothing is re-enabled.
  public func start<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    allRequestersBlocked: Bool, registers r: inout R, memory: inout M
  ) -> Bool {
    let gbpa = r.read32(Smmuv3Reg.gbpa)
    guard allRequestersBlocked, r.read32(Smmuv3Reg.cr0) == 0, r.read32(Smmuv3Reg.cr0Ack) == 0, gbpa != .max,
      gbpa & (1 << 20) != 0, gbpa & (1 << 31) == 0,
      r.read32(Smmuv3Reg.gerror) == r.read32(Smmuv3Reg.gerrorN), r.read32(Smmuv3Reg.irqCtrl) == 0
    else { return false }
    // Inner-shareable write-back for table and queue access.
    r.write32(Smmuv3Reg.cr1, 3 << 10 | 1 << 8 | 1 << 6 | 3 << 4 | 1 << 2 | 1)
    // Record invalid stream IDs; ignore CPU broadcast TLB maintenance.
    r.write32(Smmuv3Reg.cr2, 2 | 4)
    // Firmware may have left MSI doorbells aimed while generation was off.
    // Cold start clears every implemented doorbell before `enableInterrupts`
    // can expose it; platform composition then programs exact replacements.
    if messageSignalledInterrupts {
      guard disableInterrupt(.globalError, registers: &r),
        disableInterrupt(.eventQueue, registers: &r),
        !servicesPageRequests || disableInterrupt(.pageRequestQueue, registers: &r)
      else { return false }
    }
    let streamBase = streams | 1 << 62
    let streamConfig: UInt32 =
      UInt32(streamBits) | (twoLevelStreams ? 1 << 16 | UInt32(Self.split) << 6 : 0)
    r.write64(Smmuv3Reg.streamBase, streamBase)
    r.write32(Smmuv3Reg.streamConfig, streamConfig)
    let commandBase = commands | 1 << 62 | UInt64(commandBits)
    r.write64(Smmuv3Reg.commandBase, commandBase)
    r.write32(Smmuv3Reg.commandProd, 0)
    r.write32(Smmuv3Reg.commandCons, 0)
    guard r.read64(Smmuv3Reg.streamBase) == streamBase, r.read32(Smmuv3Reg.streamConfig) == streamConfig,
      r.read64(Smmuv3Reg.commandBase) == commandBase
    else { return false }
    var control: UInt32 = 1 << 3
    r.write32(Smmuv3Reg.cr0, control)
    guard acknowledged(Smmuv3Reg.cr0Ack, control, &r),
      execute(.allConfiguration, nil, registers: &r, memory: &memory),
      execute(
        .allNonSecureTranslations, hypervisor ? .allHypervisorTranslations : nil, registers: &r,
        memory: &memory)
    else { return false }
    let eventBase = events | 1 << 62 | UInt64(eventBits)
    r.write64(Smmuv3Reg.eventBase, eventBase)
    r.write32(Smmuv3Reg.eventProd, 0)
    r.write32(Smmuv3Reg.eventCons, 0)
    guard r.read64(Smmuv3Reg.eventBase) == eventBase else { return false }
    control |= 1 << 2
    r.write32(Smmuv3Reg.cr0, control)
    guard acknowledged(Smmuv3Reg.cr0Ack, control, &r) else { return false }
    if servicesPageRequests {
      let requestBase = pageRequestQueue | 1 << 62 | UInt64(pageRequestBits)
      r.write64(Smmuv3Reg.pageRequestBase, requestBase)
      r.write32(Smmuv3Reg.pageRequestProd, 0)
      r.write32(Smmuv3Reg.pageRequestCons, 0)
      guard r.read64(Smmuv3Reg.pageRequestBase) == requestBase else { return false }
      control |= 1 << 1
      r.write32(Smmuv3Reg.cr0, control)
      guard acknowledged(Smmuv3Reg.cr0Ack, control, &r) else { return false }
    }
    // Translated (ATS) requests are checked against each stream's setting.
    control |= 1 | (ats ? 1 << 4 : 0)
    r.write32(Smmuv3Reg.cr0, control)
    return acknowledged(Smmuv3Reg.cr0Ack, control, &r)
  }

  /// Route global-error, event-queue and implemented page-request-queue
  /// interrupts once the platform has wired them. Polling `nextEvent`,
  /// `nextPageRequest` and command results stays correct without them.
  public func enableInterrupts<R: Smmuv3Registers & ~Copyable>(registers r: inout R) -> Bool {
    let value: UInt32 = 1 | 4 | (servicesPageRequests ? 2 : 0)
    r.write32(Smmuv3Reg.irqCtrl, value)
    return acknowledged(Smmuv3Reg.irqCtrlAck, value, &r)
  }

  private func interruptOffsets(
    _ interrupt: Smmuv3Interrupt
  ) -> (address: UInt32, data: UInt32, attributes: UInt32, enable: UInt32) {
    switch interrupt {
    case .globalError:
      return (
        Smmuv3Reg.gerrorIrqAddress, Smmuv3Reg.gerrorIrqData,
        Smmuv3Reg.gerrorIrqAttributes, 1)
    case .eventQueue:
      return (
        Smmuv3Reg.eventIrqAddress, Smmuv3Reg.eventIrqData,
        Smmuv3Reg.eventIrqAttributes, 4)
    case .pageRequestQueue:
      return (
        Smmuv3Reg.pageRequestIrqAddress, Smmuv3Reg.pageRequestIrqData,
        Smmuv3Reg.pageRequestIrqAttributes, 2)
    }
  }

  /// Program one message-signalled interrupt doorbell while that interrupt
  /// is generation-disabled and its acknowledgement is clear. `address` is
  /// the physical MSI doorbell in the unit's output address width, four-byte
  /// aligned and nonzero; `data` is the exact payload the platform interrupt
  /// controller expects. The architectural attributes are device-nGnRE with
  /// non-shareable scope. false means the unit does not implement MSI or this
  /// interrupt source, the input cannot be represented, the source is already
  /// enabled, or the complete register triple did not read back. Because the
  /// source remains generation-disabled and quiescent throughout, retrying
  /// the same complete triple after false is safe even if an earlier partial
  /// write reached the unit.
  public func programInterrupt<R: Smmuv3Registers & ~Copyable>(
    _ interrupt: Smmuv3Interrupt, address: UInt64, data: UInt32, registers r: inout R
  ) -> Bool {
    guard messageSignalledInterrupts, address != 0, address & 3 == 0, address <= limit,
      interrupt != .pageRequestQueue || servicesPageRequests
    else { return false }
    let offsets = interruptOffsets(interrupt)
    guard r.read32(Smmuv3Reg.irqCtrl) & offsets.enable == 0,
      r.read32(Smmuv3Reg.irqCtrlAck) & offsets.enable == 0
    else { return false }
    r.write64(offsets.address, address)
    r.write32(offsets.data, data)
    r.write32(offsets.attributes, 1)
    return r.read64(offsets.address) == address && r.read32(offsets.data) == data
      && r.read32(offsets.attributes) == 1
  }

  /// Disable one message-signalled doorbell while its interrupt generation
  /// is off and its acknowledgement is clear. This is a register ownership
  /// operation only: the platform must independently withdraw or reuse the
  /// vector it had assigned to the old doorbell before enabling any
  /// replacement.
  public func disableInterrupt<R: Smmuv3Registers & ~Copyable>(
    _ interrupt: Smmuv3Interrupt, registers r: inout R
  ) -> Bool {
    guard messageSignalledInterrupts,
      interrupt != .pageRequestQueue || servicesPageRequests
    else { return false }
    let offsets = interruptOffsets(interrupt)
    guard r.read32(Smmuv3Reg.irqCtrl) & offsets.enable == 0,
      r.read32(Smmuv3Reg.irqCtrlAck) & offsets.enable == 0
    else { return false }
    r.write64(offsets.address, 0)
    r.write32(offsets.data, 0)
    r.write32(offsets.attributes, 0)
    return r.read64(offsets.address) == 0 && r.read32(offsets.data) == 0
      && r.read32(offsets.attributes) == 0
  }

  private var commandMask: UInt32 { (UInt32(2) << commandBits) - 1 }
  private func put<M: Smmuv3Memory & ~Copyable>(
    _ command: Smmuv3Command, at producer: inout UInt32, memory: inout M
  ) -> Bool {
    let slot = commands + UInt64(producer & (commandMask >> 1)) * 16
    guard memory.publish(slot, command.low), memory.publish(slot + 8, command.high) else {
      return false
    }
    producer = (producer + 1) & commandMask
    return true
  }
  /// Acknowledge a latched command error so consumption resumes. An illegal
  /// entry is replaced by a no-op sync first. The failed batch stays failed.
  private func recover<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    _ consumer: UInt32, _ r: inout R, _ memory: inout M
  ) {
    let reason = (consumer >> 24) & 0x7f
    if reason != 0 && reason != 2 && reason != 3 {
      var at = consumer & commandMask
      guard put(.sync, at: &at, memory: &memory) else { return }
    }
    r.write32(Smmuv3Reg.gerrorN, r.read32(Smmuv3Reg.gerrorN) ^ 1)
  }
  /// Run up to two commands and a sync to completion. false is uncertain:
  /// the commands may still execute later, so every caller keeps what it
  /// was invalidating quarantined and retries the same idempotent batch.
  func execute<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    _ first: Smmuv3Command, _ second: Smmuv3Command?, registers r: inout R, memory: inout M
  ) -> Bool {
    var producer = r.read32(Smmuv3Reg.commandProd)
    guard producer != .max, producer & ~commandMask == 0 else { return false }
    // The serialized owner starts from a drained, error-free queue.
    while true {
      let consumer = r.read32(Smmuv3Reg.commandCons)
      let error = (r.read32(Smmuv3Reg.gerror) ^ r.read32(Smmuv3Reg.gerrorN)) & 1
      guard consumer != .max else { return false }
      if error != 0 {
        recover(consumer, &r, &memory)
        return false
      }
      if consumer & commandMask == producer { break }
      if r.expired() { return false }
    }
    guard put(first, at: &producer, memory: &memory) else { return false }
    if let second { guard put(second, at: &producer, memory: &memory) else { return false } }
    guard put(.sync, at: &producer, memory: &memory) else { return false }
    r.write32(Smmuv3Reg.commandProd, producer)
    while true {
      let consumer = r.read32(Smmuv3Reg.commandCons)
      let error = (r.read32(Smmuv3Reg.gerror) ^ r.read32(Smmuv3Reg.gerrorN)) & 1
      guard consumer != .max else { return false }
      if error != 0 {
        recover(consumer, &r, &memory)
        return false
      }
      if consumer & commandMask == producer { return true }
      if r.expired() { return false }
    }
  }

  /// Invalidate a device's address translation cache for 2^span pages at an
  /// address aligned to that span (span 52 with address 0 is everything).
  /// Completion means the device answered; a timeout is reported as false
  /// and the pages stay quarantined.
  public func invalidateDeviceCache<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    stream: UInt32, substream: UInt32? = nil, address: UInt64, span: UInt8, registers r: inout R,
    memory: inout M
  ) -> Bool {
    guard ats, valid(stream), span <= 52, address & 4095 == 0,
      span == 52 ? address == 0 : (address >> 12) & ((UInt64(1) << span) - 1) == 0
    else { return false }
    if let substream {
      guard substream != 0, substream >> substreamBits == 0 else { return false }
    }
    return execute(
      .deviceCache(stream, substream, address, span), nil, registers: &r, memory: &memory)
  }

  func valid(_ stream: UInt32) -> Bool { UInt64(stream) >> streamBits == 0 }
  /// Physical address of a stream's entry. A fresh second-level table is all
  /// invalid entries, which abort, so publishing it needs no invalidation.
  func entry<M: Smmuv3Memory & ~Copyable>(_ stream: UInt32, memory: inout M) -> UInt64? {
    guard valid(stream) else { return nil }
    guard twoLevelStreams else { return streams + UInt64(stream) * 64 }
    let slot = streams + UInt64(stream >> Self.split) * 8
    let span = UInt64(Self.split) + 1
    let bytes = UInt64(64) << Self.split
    guard let old = memory.word(slot) else { return nil }
    let table: UInt64
    if old == 0 {
      guard let fresh = memory.allocate(pages: UInt32(bytes / 4096)),
        Self.aligned(fresh, limit, bytes), memory.publish(slot, fresh | span)
      else { return nil }
      table = fresh
    } else {
      table = old & ~UInt64(63)
      guard old & 63 == span, old >> 52 == 0, Self.aligned(table, limit, bytes) else { return nil }
    }
    return table + UInt64(stream & ((1 << Self.split) - 1)) * 64
  }

  /// Consume one event record. The caller turns `outsideDomain` into the
  /// §19.6 restart of the stream's group; this never blocks or allocates.
  public func nextEvent<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    registers r: inout R, memory: inout M
  ) -> Smmuv3EventPoll {
    let producer = r.read32(Smmuv3Reg.eventProd)
    let consumer = r.read32(Smmuv3Reg.eventCons)
    guard producer != .max, consumer != .max else { return .fault }
    let mask = (UInt32(2) << eventBits) - 1
    let overflow = (producer ^ consumer) >> 31 != 0
    let producerOverflow = producer & (1 << 31)
    let consumerOverflow = consumer & (1 << 31)
    let fill = (producer &- consumer) & mask
    guard fill <= UInt32(1) << eventBits else { return .fault }
    if fill == 0 {
      guard overflow else { return .empty }
      r.write32(Smmuv3Reg.eventCons, consumer & mask | producerOverflow)
      return .lost
    }
    let slot = events + UInt64(consumer & (mask >> 1)) * 32
    guard let head = memory.word(slot), let detail = memory.word(slot + 8),
      let address = memory.word(slot + 16)
    else { return .fault }
    let code = UInt8(truncatingIfNeeded: head)
    let tagged = head & (1 << 11) != 0 && (head >> 12) & 0xfffff != 0
    let kind: Smmuv3EventKind
    switch code {
    case 0x05, 0x06, 0x07, 0x08, 0x10, 0x11, 0x12, 0x13: kind = .outsideDomain
    // A device naming a substream nothing is bound to finds a zero context.
    // The kernel writes contexts valid or zero, so on context 0 this code is
    // the unit's own structure failing instead.
    case 0x0a where tagged: kind = .outsideDomain
    case 0x02, 0x04: kind = .unassigned
    default: kind = .integrity
    }
    let event = Smmuv3Event(
      kind: kind, code: code, stream: UInt32(truncatingIfNeeded: head >> 32),
      substream: head & (1 << 11) != 0 ? UInt32(truncatingIfNeeded: head >> 12) & 0xfffff : nil,
      address: kind == .outsideDomain ? address : 0,
      write: kind == .outsideDomain && detail & (1 << 35) == 0)
    // Preserve the consumer overflow bit while entries drain. Copying the
    // producer's bit is the empty-queue acknowledgement, not ordinary
    // consumption, so every record in one overflow drain carries the loss.
    r.write32(Smmuv3Reg.eventCons, (consumer &+ 1) & mask | consumerOverflow)
    return .event(event, lost: overflow)
  }
}

/// A process address space a device reaches through one substream (PASID),
/// for shared virtual addressing. The tables are the process's own CPU
/// stage 1 tables, pinned by the caller for the life of the context.
public struct Smmuv3ProcessTables: Equatable, Sendable {
  public enum Granule: Equatable, Sendable { case k4, k16, k64 }
  public let table: UInt64, asid: UInt16, inputBits: UInt8, granule: Granule
  public let topByteIgnored: Bool, attributes: UInt64
  public init(
    table: UInt64, asid: UInt16, inputBits: UInt8, granule: Granule, topByteIgnored: Bool,
    attributes: UInt64
  ) {
    self.table = table
    self.asid = asid
    self.inputBits = inputBits
    self.granule = granule
    self.topByteIgnored = topByteIgnored
    self.attributes = attributes
  }
}

/// One slot's DMA address space: stage 1, 39-bit IOVA, 4 KiB pages, its own
/// nonzero ASID, context 0 of a context table shared by the group's streams.
/// Substreams 1... are process contexts. The platform keeps ASIDs unique
/// across domains and process contexts of one unit.
public struct Smmuv3Domain: ~Copyable {
  public let asid: UInt16, root: UInt64
  /// Width of substream IDs this domain's streams accept; 0 means none.
  public let substreamBits: UInt8
  let contexts: UInt64, twoLevel: Bool
  private let limit: UInt64, outputCode: UInt64

  public init?<M: Smmuv3Memory & ~Copyable>(
    asid: UInt16, substreamBits wanted: UInt8, unit: Smmuv3Unit, memory: inout M
  ) {
    guard asid != 0, asid <= unit.maxAsid else { return nil }
    var bits = min(wanted, unit.substreamBits)
    if bits > 6 && !unit.twoLevelContexts { bits = 6 }
    let twoLevel = bits > 6
    let bytes: UInt64 = twoLevel ? (UInt64(1) << (bits - 6)) * 8 : 4096
    guard let contexts = memory.allocate(pages: UInt32((bytes + 4095) / 4096)),
      Smmuv3Unit.aligned(contexts, unit.limit, bytes), let root = memory.allocate(pages: 1),
      unit.page(root), root != contexts
    else { return nil }
    let outputCode: UInt64
    switch unit.outputBits {
    case 32: outputCode = 0
    case 36: outputCode = 1
    case 40: outputCode = 2
    case 42: outputCode = 3
    case 44: outputCode = 4
    default: outputCode = 5
    }
    // Context 0: TTB0 only, 39-bit input, write-back inner-shareable walks,
    // terminate with abort and record. Published valid last; nothing can
    // reference the table yet, so no configuration invalidation is due.
    var context = contexts
    if twoLevel {
      guard let fresh = memory.allocate(pages: 1), unit.page(fresh),
        memory.publish(contexts, fresh | 1)
      else { return nil }
      context = fresh
    }
    let control: UInt64 =
      25 | 1 << 8 | 1 << 10 | 3 << 12 | 1 << 30 | 1 << 31 | outputCode << 32 | 1 << 41 | 1 << 45
      | 1 << 46 | 1 << 47 | UInt64(asid) << 48
    guard memory.publish(context + 8, root), memory.publish(context + 24, 0xff),
      memory.publish(context, control)
    else { return nil }
    self.asid = asid
    self.root = root
    substreamBits = bits
    self.contexts = contexts
    self.twoLevel = twoLevel
    limit = unit.limit
    self.outputCode = outputCode
  }
  private func page(_ p: UInt64) -> Bool { Smmuv3Unit.aligned(p, limit, 4096) }

  private func context<M: Smmuv3Memory & ~Copyable>(
    _ substream: UInt32, create: Bool, memory: inout M
  ) -> UInt64? {
    guard substream == 0 || substream >> substreamBits == 0 else { return nil }
    guard twoLevel else { return contexts + UInt64(substream) * 64 }
    let slot = contexts + UInt64(substream >> 6) * 8
    guard let old = memory.word(slot) else { return nil }
    let table: UInt64
    if old == 0 {
      guard create, let fresh = memory.allocate(pages: 1), page(fresh),
        memory.publish(slot, fresh | 1)
      else { return nil }
      table = fresh
    } else {
      table = old & ~UInt64(4095)
      guard old & 4095 == 1, page(table) else { return nil }
    }
    return table + UInt64(substream & 63) * 64
  }

  private func leaf<M: Smmuv3Memory & ~Copyable>(_ iova: UInt64, create: Bool, memory: inout M)
    -> UInt64?
  {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 39) else { return nil }
    var level = root
    var shift = 30
    while shift > 12 {
      let slot = level + ((iova >> shift) & 511) * 8
      guard let entry = memory.word(slot) else { return nil }
      if entry == 0 {
        guard create, let fresh = memory.allocate(pages: 1), page(fresh),
          memory.publish(slot, fresh | 3)
        else { return nil }
        level = fresh
      } else {
        let next = entry & ~UInt64(4095)
        guard entry & 4095 == 3, page(next) else { return nil }
        level = next
      }
      shift -= 9
    }
    return level + ((iova >> 12) & 511) * 8
  }

  /// What the domain holds at `iova`, read without changing anything. A
  /// missing table on the way down is a vacant page; an entry of a shape
  /// this domain never writes is damage.
  public func leaf<M: Smmuv3Memory & ~Copyable>(iova: UInt64, memory: inout M) -> DmaLeaf {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 39) else { return .damaged }
    var level = root
    var shift = 30
    while shift > 12 {
      guard let entry = memory.word(level + ((iova >> shift) & 511) * 8) else { return .damaged }
      if entry == 0 { return .vacant }
      let next = entry & ~UInt64(4095)
      guard entry & 4095 == 3, page(next) else { return .damaged }
      level = next
      shift -= 9
    }
    guard let word = memory.word(level + ((iova >> 12) & 511) * 8) else { return .damaged }
    if word == 0 { return .vacant }
    if word & 3 == 3 {
      let frame = word & Self.frameMask
      return page(frame) ? .live(frame) : .damaged
    }
    return page(word) ? .detached(word) : .damaged
  }

  /// The slot/domain owner supplies only a currently pinned, authorized
  /// frame. An existing entry cannot be widened or overwritten. AArch64
  /// stage 1 has no write-only encoding, so a device-write mapping is also
  /// device-readable: it is refused unless the caller holds read authority
  /// over the same memory.
  public func mapPage<M: Smmuv3Memory & ~Copyable>(
    iova: UInt64, frame: UInt64, access: DmaAccess, memoryReadable: Bool, memory: inout M
  ) -> Bool {
    guard page(frame), access == .deviceRead || memoryReadable,
      let entry = leaf(iova, create: true, memory: &memory), memory.word(entry) == 0
    else { return false }
    // Unprivileged, inner shareable, accessed, non-global, never executable.
    var bits: UInt64 = 3 | 1 << 6 | 3 << 8 | 1 << 10 | 1 << 11 | 1 << 53 | 1 << 54
    if access == .deviceRead { bits |= 1 << 7 }
    return memory.publish(entry, frame | bits)
  }
  private static let frameMask: UInt64 = 0x0000_ffff_ffff_f000
  public func detach<M: Smmuv3Memory & ~Copyable>(iova: UInt64, frame: UInt64, memory: inout M)
    -> Bool
  {
    guard page(frame), let e = leaf(iova, create: false, memory: &memory),
      let old = memory.word(e), old & 3 == 3, old & Self.frameMask == frame
    else { return false }
    return memory.publish(e, frame)
  }
  /// An invalid but nonzero leaf quarantines the IOVA across failed
  /// invalidations; mapping requires a zero slot. The unit drain must
  /// complete before every offered device cache is invalidated; only then
  /// does `releaseDetached` open the slot. Reversing that order lets a
  /// device refill its cache from the unit's stale entry.
  public func drainDetached<M: Smmuv3Memory & ~Copyable, R: Smmuv3Registers & ~Copyable>(
    iova: UInt64, frame: UInt64, unit: Smmuv3Unit, memory: inout M, registers: inout R
  ) -> Bool {
    guard page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == frame
    else { return false }
    return unit.execute(.address(asid, iova), nil, registers: &registers, memory: &memory)
  }
  /// Complete a detached page's quarantine after the unit and every offered
  /// device cache have been drained. The exact frame proof prevents a lost or
  /// reordered invalidation from becoming an aliased slot.
  public func releaseDetached<M: Smmuv3Memory & ~Copyable>(
    iova: UInt64, frame: UInt64, memory: inout M
  ) -> Bool {
    guard page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == frame
    else { return false }
    return memory.publish(e, 0)
  }

  /// Bind a process address space to a vacant substream. The kernel chose
  /// the substream; the previous occupant was fully retired.
  public func installContext<M: Smmuv3Memory & ~Copyable>(
    substream: UInt32, tables: Smmuv3ProcessTables, unit: Smmuv3Unit, memory: inout M
  ) -> Bool {
    let granule: UInt64
    switch tables.granule {
    case .k4: granule = 0
    case .k16:
      guard unit.granule16K else { return false }
      granule = 2
    case .k64:
      guard unit.granule64K else { return false }
      granule = 1
    }
    guard substream != 0, tables.asid != 0, tables.asid != asid, tables.asid <= unit.maxAsid,
      (25...48).contains(tables.inputBits), page(tables.table), tables.table != root,
      let context = context(substream, create: true, memory: &memory),
      memory.word(context) == 0, memory.word(context + 8) == 0
    else { return false }
    let control: UInt64 =
      UInt64(64 - tables.inputBits) | granule << 6 | 1 << 8 | 1 << 10 | 3 << 12 | 1 << 30
      | 1 << 31 | outputCode << 32 | (tables.topByteIgnored ? 1 << 38 : 0) | 1 << 41 | 1 << 45
      | 1 << 46 | 1 << 47 | UInt64(tables.asid) << 48
    return memory.publish(context + 8, tables.table)
      && memory.publish(context + 24, tables.attributes) && memory.publish(context, control)
  }
  /// Stop new walks through a process context. The table word stays as the
  /// quarantine marker until `releaseContext`.
  public func detachContext<M: Smmuv3Memory & ~Copyable>(substream: UInt32, memory: inout M)
    -> Bool
  {
    guard substream != 0, let context = context(substream, create: false, memory: &memory),
      let control = memory.word(context), let table = memory.word(context + 8), table != 0
    else { return false }
    return control == 0 || memory.publish(context, 0)
  }
  /// Drop one stream's cached copy of a detached context and every cached
  /// translation of its ASID. Run for each stream bound to the domain.
  public func invalidateContext<M: Smmuv3Memory & ~Copyable, R: Smmuv3Registers & ~Copyable>(
    substream: UInt32, asid process: UInt16, stream: UInt32, unit: Smmuv3Unit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard substream != 0, process != 0, process != asid, unit.valid(stream),
      let context = context(substream, create: false, memory: &memory),
      memory.word(context) == 0, let table = memory.word(context + 8), table != 0
    else { return false }
    return unit.execute(
      .contextConfiguration(stream, substream), .addressSpace(process), registers: &registers,
      memory: &memory)
  }
  /// After the process removed or narrowed one page of a live context: drop
  /// the unit's cached translation of it. The process's own shootdown does
  /// not complete before this and the device-cache step have.
  public func invalidateContextPage<M: Smmuv3Memory & ~Copyable, R: Smmuv3Registers & ~Copyable>(
    substream: UInt32, asid process: UInt16, address: UInt64, unit: Smmuv3Unit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard substream != 0, process != 0, process != asid, address & 4095 == 0,
      let context = context(substream, create: false, memory: &memory),
      let control = memory.word(context), control >> 48 == UInt64(process)
    else { return false }
    return unit.execute(.address(process, address), nil, registers: &registers, memory: &memory)
  }
  /// After every stream's `invalidateContext` (and device-cache
  /// invalidation) succeeded: make the substream reusable. The still nonzero
  /// table word is the exact detached-context proof; a vacant entry is false
  /// rather than an idempotently repeated release.
  public func releaseContext<M: Smmuv3Memory & ~Copyable>(substream: UInt32, memory: inout M)
    -> Bool
  {
    guard substream != 0, let context = context(substream, create: false, memory: &memory),
      memory.word(context) == 0, let table = memory.word(context + 8), table != 0
    else { return false }
    return memory.publish(context + 24, 0) && memory.publish(context + 8, 0)
  }

  /// Install on an isolated, blocked requester. The stream stays unusable
  /// until `activate` succeeds. ATS is offered to the device only when asked
  /// and implemented; otherwise translation requests abort.
  public func bind<M: Smmuv3Memory & ~Copyable>(
    stream: UInt32, ats: Bool, unit: Smmuv3Unit, memory: inout M
  ) -> Smmuv3Binding? {
    guard !ats || unit.ats, let entry = unit.entry(stream, memory: &memory),
      memory.word(entry) == 0, memory.word(entry + 8) == 0
    else { return nil }
    // Write-back inner-shareable context fetches, NS-EL1 regime, substream 0
    // semantics for plain traffic when substreams exist, no stalling.
    let high: UInt64 =
      (substreamBits != 0 ? 2 : 0) | 1 << 2 | 1 << 4 | 3 << 6 | (unit.stallSelectable ? 1 << 27 : 0)
      | (ats ? 1 << 28 : 0) | 1 << 44
    let low: UInt64 =
      1 | 5 << 1 | (twoLevel ? 1 << 4 : 0) | contexts | UInt64(substreamBits) << 59
    guard memory.publish(entry + 8, high), memory.publish(entry + 16, 0),
      memory.publish(entry + 24, 0), memory.publish(entry, low)
    else { return nil }
    return Smmuv3Binding(stream: stream, entry: entry, low: low, high: high, asid: asid, ats: ats)
  }
}

/// Keep the requester and the domain's ASID quarantined on failure; retry
/// under the same unit lock. Do not assign the stream or free the tables
/// until every binding of the group has completed teardown.
public struct Smmuv3Binding: ~Copyable {
  public let stream: UInt32
  private let entry: UInt64, low: UInt64, high: UInt64, asid: UInt16, ats: Bool
  private enum Phase { case installed, bound, configuration, translations, device, release, retired }
  private var phase: Phase = .installed
  fileprivate init(stream: UInt32, entry: UInt64, low: UInt64, high: UInt64, asid: UInt16, ats: Bool)
  {
    self.stream = stream
    self.entry = entry
    self.low = low
    self.high = high
    self.asid = asid
    self.ats = ats
  }
  /// The unit has observed the new entry. Only then may the requester's bus
  /// mastering be enabled.
  public mutating func activate<M: Smmuv3Memory & ~Copyable, R: Smmuv3Registers & ~Copyable>(
    unit: Smmuv3Unit, memory: inout M, registers: inout R
  ) -> Bool {
    if phase == .bound { return true }
    guard phase == .installed, memory.word(entry) == low,
      unit.execute(.streamConfiguration(stream), nil, registers: &registers, memory: &memory)
    else { return false }
    phase = .bound
    return true
  }
  public mutating func retire<M: Smmuv3Memory & ~Copyable, R: Smmuv3Registers & ~Copyable>(
    requesterStoppedAndDrained: Bool, unit: Smmuv3Unit, memory: inout M, registers: inout R
  ) -> Bool {
    guard requesterStoppedAndDrained else { return false }
    if phase == .installed || phase == .bound {
      guard memory.word(entry) == low, memory.word(entry + 8) == high, memory.publish(entry, 0)
      else { return false }
      phase = .configuration
    }
    if phase == .configuration {
      guard unit.execute(.streamConfiguration(stream), nil, registers: &registers, memory: &memory)
      else { return false }
      phase = .translations
    }
    if phase == .translations {
      guard unit.execute(.addressSpace(asid), nil, registers: &registers, memory: &memory) else {
        return false
      }
      phase = ats ? .device : .release
    }
    if phase == .device {
      guard
        unit.invalidateDeviceCache(
          stream: stream, address: 0, span: 52, registers: &registers, memory: &memory)
      else { return false }
      phase = .release
    }
    if phase == .release {
      guard memory.word(entry) == 0, memory.word(entry + 8) == high, memory.publish(entry + 8, 0)
      else { return false }
      phase = .retired
    }
    return true
  }
}
