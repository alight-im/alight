import KCore

// A PCI Express hierarchy (Tarwin.md sections 19.1, 19.2 and 19.6): the
// host bridge the kernel enumerates through ECAM configuration space, with
// root ports, switches and endpoints behind it. Configuration space is
// what the hardware has: sizing base address registers, bus numbers and
// memory windows in ports, the power management, MSI, MSI-X and PCI
// Express capabilities and, in extended configuration space, the ones
// isolation rests on (`PCIExpressIsolation.swift`). What the kernel writes there decides what the
// hierarchy does: which bus a function answers on, where its memory
// decodes, whether it may interrupt or master the bus. The test is the
// hardware around it: it plugs functions in and pulls them out.
//
// This file holds configuration space, topology, resets and hot-plug;
// `PCIExpressMemory.swift` holds memory decoding and interrupts.

/// How long a function needs before it answers again, in counter ticks.
public struct HostedPCITiming: Equatable, Sendable {
  /// After a reset (function-level, secondary bus, power-on) or a link
  /// coming up.
  public var resetRecoveryTicks: UInt64
  /// After a change of power state.
  public var powerRecoveryTicks: UInt64
  /// After slot power reaches a card, or a card is plugged into a slot
  /// already powered, before its link is active.
  public var linkTrainingTicks: UInt64
  /// After a write to a hot-plug slot's control register before the slot
  /// reports the command completed.
  public var slotCommandTicks: UInt64

  public init(
    resetRecoveryTicks: UInt64, powerRecoveryTicks: UInt64,
    linkTrainingTicks: UInt64? = nil, slotCommandTicks: UInt64? = nil
  ) {
    self.resetRecoveryTicks = resetRecoveryTicks
    self.powerRecoveryTicks = powerRecoveryTicks
    self.linkTrainingTicks = linkTrainingTicks ?? resetRecoveryTicks / 5
    self.slotCommandTicks = slotCommandTicks ?? resetRecoveryTicks / 100
  }

  /// What PCI Express allows a function: 100 ms and 10 ms, with a 20 ms
  /// link-training time and a 1 ms hot-plug command time beside them.
  public static func standard(counterFrequency: UInt64) -> HostedPCITiming {
    HostedPCITiming(
      resetRecoveryTicks: counterFrequency / 10, powerRecoveryTicks: counterFrequency / 100,
      linkTrainingTicks: counterFrequency / 50, slotCommandTicks: counterFrequency / 1_000)
  }
}

/// What a hot-plug slot implements. The power controller is stated
/// separately where the port is made, preserving the hierarchy's original
/// construction arguments; the hot-plug capability itself is the `hotPlug`
/// argument. The physical slot number is thirteen bits as PCI Express
/// reports it; by default a port takes its device number plus one.
public struct HostedPCISlotFeatures: Equatable, Sendable {
  public var attentionButton = true
  public var attentionIndicator = true
  public var powerIndicator = true
  public var surpriseRemoval = true
  public var noCommandCompleted = false
  public var linkActiveReporting = true
  public var physicalSlot: UInt16

  public init(
    attentionButton: Bool = true, attentionIndicator: Bool = true,
    powerIndicator: Bool = true, surpriseRemoval: Bool = true,
    noCommandCompleted: Bool = false, linkActiveReporting: Bool = true,
    physicalSlot: UInt16 = 1
  ) {
    self.attentionButton = attentionButton
    self.attentionIndicator = attentionIndicator
    self.powerIndicator = powerIndicator
    self.surpriseRemoval = surpriseRemoval
    self.noCommandCompleted = noCommandCompleted
    self.linkActiveReporting = linkActiveReporting
    self.physicalSlot = physicalSlot & 0x1FFF
  }
}

/// Why a function lost its state.
public enum HostedPCIResetKind: Equatable, Sendable {
  /// The driver's function-level reset.
  case functionLevel
  /// The port above held its secondary bus in reset.
  case secondaryBus
  /// D3hot to D0 on a function that does not keep its state across it.
  case powerState
  /// The slot's power was taken away.
  case cold
}

/// Where a function answers in configuration space.
public struct HostedPCIAddress: Hashable, Sendable {
  public let bus: UInt8
  public let device: UInt8
  public let function: UInt8

  public init(bus: UInt8, device: UInt8, function: UInt8) {
    self.bus = bus
    self.device = device
    self.function = function
  }

  /// The requester identifier: bus, device and function in sixteen bits.
  public var requester: UInt16 { UInt16(bus) << 8 | UInt16(device & 0x1F) << 3 | UInt16(function & 7) }
}

/// One memory base address register and the device model behind it.
public struct HostedPCIBar: Sendable {
  public let byteCount: UInt64
  public let is64Bit: Bool
  public let prefetchable: Bool
  public let registers: any HostedDeviceRegisters

  /// Nil unless `byteCount` is a power of two of at least 16 bytes that
  /// the register's width can describe.
  public init?(
    byteCount: UInt64, registers: any HostedDeviceRegisters, is64Bit: Bool = false,
    prefetchable: Bool = false
  ) {
    guard byteCount >= 16, byteCount & (byteCount - 1) == 0,
      byteCount <= (is64Bit ? 1 << 62 : 1 << 31)
    else { return nil }
    self.byteCount = byteCount
    self.is64Bit = is64Bit
    self.prefetchable = prefetchable
    self.registers = registers
  }
}

/// What an endpoint is, as its configuration space reports it.
public struct HostedPCIFunctionDescription: Sendable {
  public var vendor: UInt16
  public var device: UInt16
  public var revision: UInt8 = 0
  /// Base class, subclass and programming interface, in 24 bits.
  public var classCode: UInt32
  /// Memory base address registers by index, 0 to 5. A 64-bit one takes
  /// the next index too.
  public var bars: [Int: HostedPCIBar] = [:]
  /// MSI vectors: 0 for no MSI capability, otherwise a power of two up to 32.
  public var messageVectors = 0
  /// MSI-X vectors: 0 for no MSI-X capability, otherwise up to 2048. The
  /// table and the pending bits are a base address register of their own,
  /// `messageTableBar`.
  public var messageTableVectors = 0
  public var messageTableBar = 0
  /// The machine's wired line behind interrupt pin A; nil for no pin.
  public var interruptLine: Int?
  /// Whether the function keeps its state from D3hot to D0.
  public var keepsStateInLowPower = false
  /// Whether the function has function-level reset.
  public var functionLevelReset = true
  /// The access controls the function implements. Only the redirects
  /// mean anything in an endpoint, where they send what would go to a
  /// sibling function up the link instead; empty for no capability.
  public var accessControl: HostedPCIAccessControl = []
  /// The depth of the function's translation invalidation queue: 0 for
  /// no address translation service, otherwise 1 to 32.
  public var translationQueueDepth = 0
  /// How many page requests the function can have outstanding: 0 for no
  /// page request interface.
  public var pageRequestCapacity: UInt32 = 0
  /// The width of the function's process address space identifiers: 0
  /// for none, otherwise 1 to 20 bits.
  public var processAddressSpaceBits = 0
  /// Told when the function has lost its state, on the thread whose
  /// access or whose hand caused it, with no lock of the hierarchy held.
  public var onReset: (@Sendable (HostedPCIResetKind) -> Void)?

  public init(vendor: UInt16, device: UInt16, classCode: UInt32) {
    self.vendor = vendor
    self.device = device
    self.classCode = classCode
  }
}

/// What became of a message a device model asked its function to send.
public enum HostedPCISignal: Equatable, Sendable {
  /// It left the function as a message, or as nothing at all if the
  /// kernel programmed an address that is not the interrupt controller's.
  case sent
  /// The vector is masked: its pending bit is set and the message goes
  /// when the kernel unmasks it.
  case pending
  /// The function may not send it: no message capability is enabled, the
  /// vector is outside what is enabled, or the function may not master.
  case dropped
}

/// Offsets inside configuration space.
enum PCIOffset {
  static let command = 0x04
  static let status = 0x06
  static let headerType = 0x0E
  static let bars = 0x10
  static let primaryBus = 0x18
  static let secondaryBus = 0x19
  static let subordinateBus = 0x1A
  static let memoryBase = 0x20
  static let memoryLimit = 0x22
  static let prefetchableBase = 0x24
  static let prefetchableLimit = 0x26
  static let prefetchableBaseUpper = 0x28
  static let prefetchableLimitUpper = 0x2C
  static let capabilities = 0x34
  static let interruptLine = 0x3C
  static let interruptPin = 0x3D
  static let bridgeControl = 0x3E
  static let power = 0x40
  static let powerControl = 0x44
  static let message = 0x50
  static let messageControl = 0x52
  static let messageAddress = 0x54
  static let messageData = 0x5C
  static let messageMask = 0x60
  static let messagePending = 0x64
  static let messageTable = 0x70
  static let messageTableControl = 0x72
  static let express = 0x80
  static let deviceControl = 0x88
  static let linkStatus = 0x92
  static let slotControl = 0x98
  static let slotStatus = 0x9A
  /// Bytes of configuration space every function holds registers in. A
  /// function's extended capabilities follow; the rest of its 4096 reads
  /// as zero.
  static let registerBytes = 256
}

enum PCIFunctionKind: Equatable {
  case endpoint
  case integratedEndpoint
  case rootPort
  case upstreamPort
  case downstreamPort

  var isPort: Bool { self == .rootPort || self == .upstreamPort || self == .downstreamPort }
  var hasSlot: Bool { self == .rootPort || self == .downstreamPort }
  var expressType: UInt8 {
    switch self {
    case .endpoint: 0
    case .rootPort: 4
    case .upstreamPort: 5
    case .downstreamPort: 6
    case .integratedEndpoint: 9
    }
  }
}

struct PCIBarState {
  let byteCount: UInt64
  let is64Bit: Bool
  /// Nil for the MSI-X table, which the function holds itself.
  let registers: (any HostedDeviceRegisters)?
}

struct PCIDecodeKey: Hashable {
  let base: UInt64
  let order: UInt8
}

/// One function of the hierarchy: an endpoint a device model stands
/// behind, or a port. Made by the host bridge. All of its state is the
/// bridge's, under the bridge's lock.
public final class HostedPCIFunction: @unchecked Sendable {
  unowned let bridge: HostedPCIHostBridge
  let kind: PCIFunctionKind
  let deviceNumber: UInt8
  let functionNumber: UInt8
  weak var parent: HostedPCIFunction?
  var children: [UInt8: HostedPCIFunction] = [:]

  var config: [UInt8]
  var pristine: [UInt8]
  var writable: [UInt8]
  var clearing: [UInt8]

  var bars: [PCIBarState?]
  let messageVectors: Int
  let messageTableVectors: Int
  let messageTableBar: Int
  let pendingOffset: UInt64
  let wiredLine: Int
  let keepsStateInLowPower: Bool
  let functionLevelReset: Bool
  let hotPlug: Bool
  let powerController: Bool
  let slotFeatures: HostedPCISlotFeatures
  let onReset: (@Sendable (HostedPCIResetKind) -> Void)?
  let extended: PCIExtendedCapabilities
  /// Where each extended capability is; 0 for one the function lacks.
  var accessControlOffset = 0
  var translationOffset = 0
  var pageRequestOffset = 0
  var processSpaceOffset = 0

  var present = true
  var readyAt: UInt64 = 0
  var resets: UInt64 = 0
  /// Four words an entry: address low, address high, data, control.
  var table: [UInt32]
  var tablePending: [UInt64]
  var pinAsserted = false
  var lineDriven = false
  var hotPlugLevel = false
  /// The counter instant at which the slot's current command finishes
  /// executing; nil when none is outstanding. Completion reporting is a
  /// separate capability of the slot.
  var slotCommandCompletionAt: UInt64?
  /// When the current card's link started training; nil while the slot is
  /// empty or power is not applied.
  var slotLinkStartedAt: UInt64?
  /// The power controller's output before an outside fault is accounted
  /// for. Slots begin powered, as firmware left them.
  var slotPowerOutput = true
  /// Power faulting hardware keeps the slot off until the test clears it.
  var slotPowerFaulted = false
  var decoded: [PCIDecodeKey] = []

  init(
    bridge: HostedPCIHostBridge, kind: PCIFunctionKind, device: UInt8, function: UInt8,
    description: HostedPCIFunctionDescription?, hotPlug: Bool, powerController: Bool,
    interruptLine: Int?, accessControl: HostedPCIAccessControl = [],
    slotFeatures: HostedPCISlotFeatures? = nil
  ) {
    self.bridge = bridge
    self.kind = kind
    deviceNumber = device
    functionNumber = function
    self.hotPlug = hotPlug && kind.hasSlot
    self.powerController = powerController && kind.hasSlot
    self.slotFeatures = slotFeatures
      ?? HostedPCISlotFeatures(physicalSlot: UInt16(device & 0x1F) &+ 1)
    var bars = [PCIBarState?](repeating: nil, count: 6)
    if let description {
      for (index, bar) in description.bars {
        bars[index] = PCIBarState(
          byteCount: bar.byteCount, is64Bit: bar.is64Bit, registers: bar.registers)
      }
      messageVectors = description.messageVectors
      messageTableVectors = description.messageTableVectors
      messageTableBar = description.messageTableBar
      wiredLine = description.interruptLine ?? -1
      keepsStateInLowPower = description.keepsStateInLowPower
      functionLevelReset = description.functionLevelReset
      onReset = description.onReset
      extended = PCIExtendedCapabilities(
        accessControl: description.accessControl.rawValue,
        translationQueueDepth: description.translationQueueDepth,
        pageRequestCapacity: description.pageRequestCapacity,
        processAddressSpaceBits: description.processAddressSpaceBits)
    } else {
      // A port: one MSI vector for its hot-plug events.
      messageVectors = 1
      messageTableVectors = 0
      messageTableBar = 0
      wiredLine = interruptLine ?? -1
      keepsStateInLowPower = true
      functionLevelReset = false
      onReset = nil
      extended = PCIExtendedCapabilities(
        accessControl: accessControl.rawValue, translationQueueDepth: 0, pageRequestCapacity: 0,
        processAddressSpaceBits: 0)
    }
    let tableBytes = UInt64(messageTableVectors) * 16
    pendingOffset = (tableBytes + 4095) & ~4095
    if messageTableVectors > 0 {
      var size: UInt64 = 8192
      while size < pendingOffset + 4096 { size <<= 1 }
      bars[messageTableBar] = PCIBarState(byteCount: size, is64Bit: false, registers: nil)
    }
    self.bars = bars
    table = [UInt32](repeating: 0, count: messageTableVectors * 4)
    tablePending = [UInt64](repeating: 0, count: (messageTableVectors + 63) / 64)
    config = [UInt8](repeating: 0, count: PCIOffset.registerBytes + extended.byteCount)
    writable = config
    clearing = config
    pristine = config
    layOut(description)
    layOutExtended()
    pristine = config
    resetTable()
  }

  // MARK: Register access

  func word(_ offset: Int) -> UInt16 { UInt16(config[offset]) | UInt16(config[offset + 1]) << 8 }
  func dword(_ offset: Int) -> UInt32 { UInt32(word(offset)) | UInt32(word(offset + 2)) << 16 }

  func put(_ offset: Int, _ bytes: [UInt8], writable mask: [UInt8]? = nil) {
    for (index, byte) in bytes.enumerated() {
      config[offset + index] = byte
      if let mask { writable[offset + index] = mask[index] }
    }
  }

  func put32(_ offset: Int, _ value: UInt32, writable mask: UInt32 = 0) {
    for index in 0..<4 {
      config[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index)))
      writable[offset + index] = UInt8(truncatingIfNeeded: mask >> (8 * UInt32(index)))
    }
  }

  /// Writes what the function is into its configuration space, with the
  /// masks that say which bits software may change.
  private func layOut(_ description: HostedPCIFunctionDescription?) {
    let classCode: UInt32
    if let description {
      put(0x00, [UInt8(description.vendor & 0xFF), UInt8(description.vendor >> 8)])
      put(0x02, [UInt8(description.device & 0xFF), UInt8(description.device >> 8)])
      classCode = description.classCode & 0xFF_FFFF
      config[0x08] = description.revision
    } else {
      // The hosted machine's own ports.
      put(0x00, [0xF4, 0x1A, UInt8(0xE0 | kind.expressType), 0x0C])
      classCode = 0x06_0400
    }
    put(0x09, [UInt8(classCode & 0xFF), UInt8(classCode >> 8 & 0xFF), UInt8(classCode >> 16)])
    // Memory space, bus master, interrupt disable.
    put(PCIOffset.command, [0, 0], writable: [0x06, 0x04])
    // Capabilities list.
    config[PCIOffset.status] = 0x10
    writable[PCIOffset.interruptLine] = 0xFF
    config[PCIOffset.interruptPin] = wiredLine >= 0 ? 1 : 0

    if kind.isPort {
      config[PCIOffset.headerType] = 0x01
      for offset in PCIOffset.primaryBus...PCIOffset.subordinateBus { writable[offset] = 0xFF }
      // Both windows closed: base above limit.
      put(PCIOffset.memoryBase, [0xF0, 0xFF, 0x00, 0x00], writable: [0xF0, 0xFF, 0xF0, 0xFF])
      put(PCIOffset.prefetchableBase, [0xF1, 0xFF, 0x01, 0x00], writable: [0xF0, 0xFF, 0xF0, 0xFF])
      put32(PCIOffset.prefetchableBaseUpper, 0xFFFF_FFFF, writable: 0xFFFF_FFFF)
      put32(PCIOffset.prefetchableLimitUpper, 0, writable: 0xFFFF_FFFF)
      // Secondary bus reset.
      writable[PCIOffset.bridgeControl] = 0x40
    } else {
      var index = 0
      while index < 6 {
        guard let bar = bars[index] else {
          index += 1
          continue
        }
        let offset = PCIOffset.bars + 4 * index
        let mask = ~(bar.byteCount - 1)
        var type: UInt32 = bar.is64Bit ? 0x4 : 0
        if let description, description.bars[index]?.prefetchable == true { type |= 0x8 }
        put32(offset, type, writable: UInt32(truncatingIfNeeded: mask) & ~0xF)
        if bar.is64Bit { put32(offset + 4, 0, writable: UInt32(truncatingIfNeeded: mask >> 32)) }
        index += bar.is64Bit ? 2 : 1
      }
    }

    // The capability chain: power management, MSI, MSI-X, PCI Express.
    config[PCIOffset.capabilities] = UInt8(PCIOffset.power)
    let afterPower = messageVectors > 0 ? PCIOffset.message
      : messageTableVectors > 0 ? PCIOffset.messageTable : PCIOffset.express
    put(PCIOffset.power, [0x01, UInt8(afterPower), 0x03, 0x00])
    put(PCIOffset.powerControl, [keepsStateInLowPower ? 0x08 : 0x00], writable: [0x03])

    if messageVectors > 0 {
      let afterMessage = messageTableVectors > 0 ? PCIOffset.messageTable : PCIOffset.express
      put(PCIOffset.message, [0x05, UInt8(afterMessage)])
      // 64-bit addresses and a mask bit for each vector.
      let capable = UInt8(messageVectors.trailingZeroBitCount)
      put(PCIOffset.messageControl, [0x80 | capable << 1, 0x01], writable: [0x71, 0x00])
      put32(PCIOffset.messageAddress, 0, writable: 0xFFFF_FFFC)
      put32(PCIOffset.messageAddress + 4, 0, writable: 0xFFFF_FFFF)
      put(PCIOffset.messageData, [0, 0], writable: [0xFF, 0xFF])
      let vectors: UInt32 = messageVectors == 32 ? .max : (1 << UInt32(messageVectors)) - 1
      put32(PCIOffset.messageMask, 0, writable: vectors)
    }

    if messageTableVectors > 0 {
      put(PCIOffset.messageTable, [0x11, UInt8(PCIOffset.express)])
      let last = UInt16(messageTableVectors - 1)
      put(
        PCIOffset.messageTableControl, [UInt8(last & 0xFF), UInt8(last >> 8)],
        writable: [0x00, 0xC0])
      put32(PCIOffset.messageTable + 4, UInt32(messageTableBar))
      put32(PCIOffset.messageTable + 8, UInt32(pendingOffset) | UInt32(messageTableBar))
    }

    put(PCIOffset.express, [0x10, 0x00])
    put(PCIOffset.express + 2, [0x02 | kind.expressType << 4, kind.hasSlot ? 0x01 : 0x00])
    if functionLevelReset { config[PCIOffset.express + 7] = 0x10 }
    put(PCIOffset.deviceControl, [0, 0], writable: [0xFF, 0x7F])
    if kind.hasSlot {
      // The port reports whether its link is up; whether changes of that
      // state are reported is part of the slot's feature set.
      if slotFeatures.linkActiveReporting { config[PCIOffset.express + 0x0E] = 0x10 }
      var slot = UInt32(slotFeatures.physicalSlot) << 19
      if slotFeatures.attentionButton { slot |= 0x01 }
      if powerController { slot |= 0x02 }
      if slotFeatures.attentionIndicator { slot |= 0x08 }
      if slotFeatures.powerIndicator { slot |= 0x10 }
      if slotFeatures.surpriseRemoval { slot |= 0x20 }
      if hotPlug { slot |= 0x40 }
      if slotFeatures.noCommandCompleted { slot |= 1 << 18 }
      put32(PCIOffset.express + 0x14, slot)

      // Both indicators rest at off (field value 3); slot power is applied,
      // as it is on a slot firmware left switched on. Every event bit is
      // write-one-to-clear. The control bits a feature lacks are not held.
      var initial: UInt16 = 0
      if slotFeatures.attentionIndicator { initial |= 0x00C0 }
      if slotFeatures.powerIndicator { initial |= 0x0300 }
      var lowWritable: UInt8 = hotPlug ? 0x3F : 0
      var highWritable: UInt8 = 0
      if slotFeatures.attentionIndicator { lowWritable |= 0xC0 }
      if slotFeatures.powerIndicator { highWritable |= 0x03 }
      if powerController { highWritable |= 0x04 }
      if slotFeatures.linkActiveReporting { highWritable |= 0x10 }
      put(
        PCIOffset.slotControl,
        [UInt8(truncatingIfNeeded: initial), UInt8(truncatingIfNeeded: initial >> 8)],
        writable: [lowWritable, highWritable])
      clearing[PCIOffset.slotStatus] = 0x1F
      clearing[PCIOffset.slotStatus + 1] = 0x01
    }
  }

  func resetTable() {
    for vector in 0..<messageTableVectors {
      table[4 * vector] = 0
      table[4 * vector + 1] = 0
      table[4 * vector + 2] = 0
      // Every entry starts masked.
      table[4 * vector + 3] = 1
    }
    for index in tablePending.indices { tablePending[index] = 0 }
  }

  // MARK: State the registers hold

  var powerState: UInt8 { config[PCIOffset.powerControl] & 0x03 }
  var memoryEnabled: Bool { config[PCIOffset.command] & 0x02 != 0 }
  var masterEnabled: Bool { config[PCIOffset.command] & 0x04 != 0 }
  var messagesEnabled: Bool { messageVectors > 0 && config[PCIOffset.messageControl] & 0x01 != 0 }
  var tableEnabled: Bool {
    messageTableVectors > 0 && config[PCIOffset.messageTableControl + 1] & 0x80 != 0
  }
  var tableMasked: Bool { config[PCIOffset.messageTableControl + 1] & 0x40 != 0 }
  var secondaryInReset: Bool { config[PCIOffset.bridgeControl] & 0x40 != 0 }
  /// What software last asked the power controller for. The output is
  /// separate: it changes when the slot command finishes, not when the
  /// control register's bits are written.
  var slotPowerRequested: Bool {
    !powerController || config[PCIOffset.slotControl + 1] & 0x04 == 0
  }
  /// Whether power is reaching the slot at this instant.
  var slotPowered: Bool { slotPowerOutput && !slotPowerFaulted }
  var linkUp: Bool { config[PCIOffset.linkStatus + 1] & 0x20 != 0 }

  /// The bus the function is on, which is the bus the port above it was
  /// given.
  var bus: UInt8 { parent?.config[PCIOffset.secondaryBus] ?? bridge.firstBus }

  func barBase(_ index: Int) -> UInt64 {
    guard let bar = bars[index] else { return 0 }
    var base = UInt64(dword(PCIOffset.bars + 4 * index) & ~0xF)
    if bar.is64Bit { base |= UInt64(dword(PCIOffset.bars + 4 * index + 4)) << 32 }
    return base
  }

  /// Whether a port passes a memory address down to its secondary bus.
  func forwardsMemory(_ address: UInt64) -> Bool {
    guard memoryEnabled else { return false }
    let base = UInt64(word(PCIOffset.memoryBase) & 0xFFF0) << 16
    let limit = UInt64(word(PCIOffset.memoryLimit) & 0xFFF0) << 16 | 0xF_FFFF
    if address >= base, address <= limit { return true }
    let wideBase = UInt64(word(PCIOffset.prefetchableBase) & 0xFFF0) << 16
      | UInt64(dword(PCIOffset.prefetchableBaseUpper)) << 32
    let wideLimit = UInt64(word(PCIOffset.prefetchableLimit) & 0xFFF0) << 16 | 0xF_FFFF
      | UInt64(dword(PCIOffset.prefetchableLimitUpper)) << 32
    return address >= wideBase && address <= wideLimit
  }

  // MARK: What a test and a device model read

  /// Whether the function is still in the hierarchy. False for good once
  /// it, or anything above it, has been removed.
  public var isPresent: Bool { bridge.lock.withLock { present } }

  /// Where the function answers now: on the bus the ports above it have
  /// been given. Nil once it has been removed.
  public var address: HostedPCIAddress? {
    bridge.lock.withLock {
      present ? HostedPCIAddress(bus: bus, device: deviceNumber, function: functionNumber) : nil
    }
  }

  /// The power state the kernel left the function in: 0 for D0, 3 for D3hot.
  public var lowPowerState: UInt8 { bridge.lock.withLock { powerState } }

  /// How many times the function has lost its state to a reset.
  public var resetCount: UInt64 { bridge.lock.withLock { resets } }

  /// Whether the function may issue requests of its own, DMA and
  /// messages: it is present, out of reset and in D0, the kernel has set
  /// its bus master enable, and every port above it passes requests up.
  /// A device model asks before each transfer, as the hardware does.
  public var canMaster: Bool {
    let now = bridge.now()
    return bridge.lock.withLock { bridge.mayMaster(self, now: now) }
  }

  /// The device slot the machine's interrupt remapping knows the function
  /// by: the slot the kernel allocates its message vectors to. It follows
  /// the function's requester identifier, so it changes when the kernel
  /// renumbers the bus. Nil once the function has been removed.
  public var messageSlot: UInt64? {
    guard let address else { return nil }
    return bridge.messageSlot(requester: address.requester)
  }
}

/// The host bridge of one PCI Express segment.
///
/// The kernel reaches it two ways, both through `mapDeviceMemory`:
/// `configuration` is the ECAM region, 4096 bytes a function, and
/// `memoryWindow(at:byteCount:)` is a piece of the bridge's memory
/// aperture, in which an access reaches whichever function's base address
/// register decodes its address. An access nothing claims reads as all
/// ones and stores nothing, as it does below a root port.
public final class HostedPCIHostBridge: @unchecked Sendable {
  /// The address a message must be written to to reach the machine's
  /// interrupt controller. The message's data is the message vector's
  /// line number.
  public static let messageAddress: UInt64 = 0xFEE0_0000

  weak let machine: HostedMachine?
  public let segment: UInt16
  public let firstBus: UInt8
  public let lastBus: UInt8
  public let memoryBase: UInt64
  public let memoryBytes: UInt64
  public let timing: HostedPCITiming
  let lock = HostMonitor()

  var roots: [UInt8: HostedPCIFunction] = [:]
  /// The port whose secondary bus each bus number is, as the bus numbers
  /// in the ports stand; rebuilt when one of them changes.
  var busPorts = [HostedPCIFunction?](repeating: nil, count: 256)
  var busesStale = false
  var decodes: [PCIDecodeKey: [(function: HostedPCIFunction, bar: Int)]] = [:]
  var decodeOrders = [Int](repeating: 0, count: 64)
  var decodeOrderSet: UInt64 = 0
  var premature: UInt64 = 0
  var unclaimed: UInt64 = 0
  var conflicting: UInt64 = 0
  var stray: UInt64 = 0
  var directPeer: UInt64 = 0
  var violations: UInt64 = 0
  /// Resets to tell device models about once the lock is released.
  var notices: [(@Sendable (HostedPCIResetKind) -> Void, HostedPCIResetKind)] = []

  /// A bridge for buses `firstBus` through `lastBus` of `segment`, whose
  /// memory aperture is `memoryBytes` at bus address `memoryBase`.
  /// `timing` defaults to what PCI Express allows a function. Nil for an
  /// empty bus range or an aperture that is empty or wraps.
  public init?(
    machine: HostedMachine, segment: UInt16 = 0, firstBus: UInt8 = 0, lastBus: UInt8 = 255,
    memoryBase: UInt64, memoryBytes: UInt64, timing: HostedPCITiming? = nil
  ) {
    guard firstBus <= lastBus, memoryBytes > 0, memoryBase &+ (memoryBytes - 1) >= memoryBase
    else { return nil }
    self.machine = machine
    self.segment = segment
    self.firstBus = firstBus
    self.lastBus = lastBus
    self.memoryBase = memoryBase
    self.memoryBytes = memoryBytes
    self.timing = timing ?? .standard(counterFrequency: machine.counterFrequency)
  }

  func now() -> UInt64 { machine?.counter() ?? 0 }

  /// Runs `body` under the lock, then tells the device models about the
  /// resets it caused.
  func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    let result = body()
    if notices.isEmpty {
      lock.unlock()
      return result
    }
    let pending = notices
    notices.removeAll(keepingCapacity: true)
    lock.unlock()
    for (notify, kind) in pending { notify(kind) }
    return result
  }

  // MARK: Counters

  /// Accesses of a function that had not yet recovered from a reset or a
  /// change of power state. The hardware's answer to those is undefined;
  /// here they read as all ones and store nothing.
  public var prematureAccessCount: UInt64 { lock.withLock { premature } }

  /// Accesses nothing claimed: configuration accesses of a function that
  /// is absent or cut off, and memory accesses no base address register
  /// decodes.
  public var unclaimedAccessCount: UInt64 { lock.withLock { unclaimed } }

  /// Memory accesses that more than one base address register decodes,
  /// which the kernel's assignment must never allow.
  public var conflictingAccessCount: UInt64 { lock.withLock { conflicting } }

  /// Messages sent to an address that is not the interrupt controller's.
  public var strayMessageCount: UInt64 { lock.withLock { stray } }

  /// The device slot of the function with this requester identifier.
  public func messageSlot(requester: UInt16) -> UInt64 {
    1 << 32 | UInt64(segment) << 16 | UInt64(requester)
  }

  // MARK: Topology

  private func validate(_ description: HostedPCIFunctionDescription) -> Bool {
    var used = [Bool](repeating: false, count: 6)
    func take(_ index: Int, wide: Bool) -> Bool {
      guard index >= 0, index + (wide ? 1 : 0) < 6, !used[index], !(wide && used[index + 1])
      else { return false }
      used[index] = true
      if wide { used[index + 1] = true }
      return true
    }
    for (index, bar) in description.bars where !take(index, wide: bar.is64Bit) { return false }
    let vectors = description.messageVectors
    guard vectors >= 0, vectors <= 32, vectors & (vectors - 1) == 0 || vectors == 0 else {
      return false
    }
    guard description.messageTableVectors >= 0, description.messageTableVectors <= 2048 else {
      return false
    }
    if description.messageTableVectors > 0, !take(description.messageTableBar, wide: false) {
      return false
    }
    guard description.accessControl.isSubset(of: .function),
      description.translationQueueDepth >= 0, description.translationQueueDepth <= 32,
      description.processAddressSpaceBits >= 0, description.processAddressSpaceBits <= 20
    else { return false }
    if let line = description.interruptLine {
      guard let machine, line >= 0, line < machine.lineCount else { return false }
    }
    return true
  }

  /// Puts `function` where it belongs. Under the lock.
  private func place(_ function: HostedPCIFunction, below port: HostedPCIFunction?, now: UInt64) {
    let key = function.deviceNumber << 3 | function.functionNumber
    function.parent = port
    function.readyAt = now &+ timing.resetRecoveryTicks
    let slotWasEmpty = port?.children.isEmpty ?? true
    let siblings: [HostedPCIFunction]
    if let port {
      port.children[key] = function
      siblings = port.children.values.filter { $0.deviceNumber == function.deviceNumber }
    } else {
      roots[key] = function
      function.readyAt = now
      siblings = roots.values.filter { $0.deviceNumber == function.deviceNumber }
    }
    if siblings.count > 1 {
      for sibling in siblings where sibling.functionNumber == 0 {
        sibling.config[PCIOffset.headerType] |= 0x80
        sibling.pristine[PCIOffset.headerType] |= 0x80
      }
    }
    if function.kind.isPort { busesStale = true }
    if let port, port.kind.hasSlot {
      if port.config[PCIOffset.slotStatus] & 0x40 == 0 {
        port.config[PCIOffset.slotStatus] |= 0x48
      }
      if slotWasEmpty { port.slotLinkStartedAt = port.slotPowered ? now : nil }
      refreshLink(port, now: now)
      updateHotPlugInterrupt(port)
    }
  }

  private func freeSlot(below port: HostedPCIFunction?, device: UInt8, function: UInt8) -> Bool {
    guard device < 32, function < 8 else { return false }
    let key = device << 3 | function
    if let port {
      guard port.present, port.bridge === self, port.children[key] == nil else { return false }
      // A link has one device at its far end.
      return port.kind == .upstreamPort || device == 0
    }
    return roots[key] == nil
  }

  /// A root port on the root bus. With `hotPlug` its slot reports
  /// presence and link changes and can interrupt for them, through the
  /// port's MSI vector or, when that is not enabled, `interruptLine`;
  /// with `powerController` the kernel can take the slot's power away.
  /// `accessControl` is what the port can be told to enforce on requests
  /// from below it; empty for a port without the capability.
  /// Nil when the place is taken or the line is not the machine's.
  public func addRootPort(
    device: UInt8, function: UInt8 = 0, hotPlug: Bool = true, powerController: Bool = false,
    interruptLine: Int? = nil, accessControl: HostedPCIAccessControl = .port,
    slotFeatures: HostedPCISlotFeatures? = nil
  ) -> HostedPCIFunction? {
    if let interruptLine {
      guard let machine, interruptLine >= 0, interruptLine < machine.lineCount else { return nil }
    }
    let now = now()
    return locked {
      guard freeSlot(below: nil, device: device, function: function) else { return nil }
      let port = HostedPCIFunction(
        bridge: self, kind: .rootPort, device: device, function: function, description: nil,
        hotPlug: hotPlug, powerController: powerController, interruptLine: interruptLine,
        accessControl: accessControl, slotFeatures: slotFeatures)
      place(port, below: nil, now: now)
      return port
    }
  }

  /// An endpoint of the root complex itself, on the root bus. It answers
  /// at once.
  public func addIntegratedEndpoint(
    _ description: HostedPCIFunctionDescription, device: UInt8, function: UInt8 = 0
  ) -> HostedPCIFunction? {
    guard validate(description) else { return nil }
    let now = now()
    return locked {
      guard freeSlot(below: nil, device: device, function: function) else { return nil }
      let endpoint = HostedPCIFunction(
        bridge: self, kind: .integratedEndpoint, device: device, function: function,
        description: description, hotPlug: false, powerController: false, interruptLine: nil)
      place(endpoint, below: nil, now: now)
      return endpoint
    }
  }

  /// Plugs an endpoint into the slot below a root port or a switch's
  /// downstream port, as function `function` of the device there. The
  /// slot reports the card at once; its link trains over
  /// `timing.linkTrainingTicks` and the function answers one reset
  /// recovery after power reaches it. Nil when the place is taken, the port is
  /// not one of this bridge's or has been removed, or the description
  /// does not make sense.
  public func insert(
    _ description: HostedPCIFunctionDescription, below port: HostedPCIFunction,
    function: UInt8 = 0
  ) -> HostedPCIFunction? {
    guard validate(description), port.kind.hasSlot else { return nil }
    let now = now()
    return locked {
      guard freeSlot(below: port, device: 0, function: function),
        port.children.values.allSatisfy({ !$0.kind.isPort })
      else { return nil }
      let endpoint = HostedPCIFunction(
        bridge: self, kind: .endpoint, device: 0, function: function, description: description,
        hotPlug: false, powerController: false, interruptLine: nil)
      place(endpoint, below: port, now: now)
      return endpoint
    }
  }

  /// Plugs a switch into the slot below a port: an upstream port and
  /// `downstreamPorts` downstream ports, devices 0 onward on the bus
  /// between them. Returns the downstream ports, each of which can be
  /// told to enforce `accessControl`. Nil when the slot is taken or the
  /// count is not 1 to 32.
  public func insertSwitch(
    below port: HostedPCIFunction, downstreamPorts: Int, hotPlug: Bool = true,
    powerController: Bool = false, accessControl: HostedPCIAccessControl = .port,
    slotFeatures: HostedPCISlotFeatures? = nil
  ) -> [HostedPCIFunction]? {
    guard port.kind.hasSlot, downstreamPorts >= 1, downstreamPorts <= 32 else { return nil }
    let now = now()
    return locked {
      guard port.present, port.bridge === self, port.children.isEmpty else { return nil }
      let upstream = HostedPCIFunction(
        bridge: self, kind: .upstreamPort, device: 0, function: 0, description: nil,
        hotPlug: false, powerController: false, interruptLine: nil)
      place(upstream, below: port, now: now)
      var ports: [HostedPCIFunction] = []
      for device in 0..<downstreamPorts {
        let down = HostedPCIFunction(
          bridge: self, kind: .downstreamPort, device: UInt8(device), function: 0,
          description: nil, hotPlug: hotPlug, powerController: powerController,
          interruptLine: nil, accessControl: accessControl, slotFeatures: slotFeatures)
        place(down, below: upstream, now: now)
        ports.append(down)
      }
      return ports
    }
  }

  /// Pulls out whatever is in the slot below `port`, without warning:
  /// every function there, and below it, is gone for good. The slot
  /// reports the change. Returns how many functions went.
  @discardableResult
  public func remove(below port: HostedPCIFunction) -> Int {
    locked {
      guard port.bridge === self, port.present, port.kind.hasSlot, !port.children.isEmpty else {
        return 0
      }
      var gone = 0
      for child in port.children.values { gone += detach(child) }
      port.children.removeAll()
      port.config[PCIOffset.slotStatus] &= ~0x40
      port.config[PCIOffset.slotStatus] |= 0x08
      port.slotLinkStartedAt = nil
      refreshLink(port, now: now())
      updateHotPlugInterrupt(port)
      busesStale = true
      return gone
    }
  }

  private func detach(_ function: HostedPCIFunction) -> Int {
    var gone = 1
    for child in function.children.values { gone += detach(child) }
    function.children.removeAll()
    function.present = false
    function.pinAsserted = false
    function.hotPlugLevel = false
    refreshDecoding(function)
    driveLine(function)
    return gone
  }

  // MARK: Hot-plug hands

  /// The user presses the slot's attention button. False when `port` is
  /// not a present hot-plug slot of this bridge or has no button.
  @discardableResult
  public func pressAttentionButton(on port: HostedPCIFunction) -> Bool {
    let now = now()
    return locked {
      guard port.bridge === self, port.present, port.kind.hasSlot, port.hotPlug,
        port.slotFeatures.attentionButton
      else { return false }
      refreshHotPlug(port, now: now)
      port.config[PCIOffset.slotStatus] |= 0x01
      updateHotPlugInterrupt(port)
      return true
    }
  }

  /// The slot's power controller detects a power fault: power is removed,
  /// the fault is latched, and the card is cold-reset. The condition stays
  /// until `clearSlotPowerFault` so a write that asks for power meanwhile
  /// does not bring the card back. False when the slot has no power
  /// controller or the fault is already present.
  @discardableResult
  public func injectSlotPowerFault(on port: HostedPCIFunction) -> Bool {
    let now = now()
    return locked {
      guard port.bridge === self, port.present, port.kind.hasSlot, port.powerController,
        !port.slotPowerFaulted
      else { return false }
      refreshHotPlug(port, now: now)
      port.slotPowerFaulted = true
      port.config[PCIOffset.slotStatus] |= 0x02
      port.slotLinkStartedAt = nil
      for child in port.children.values { resetTree(child, kind: .cold, now: now) }
      refreshLink(port, now: now)
      updateHotPlugInterrupt(port)
      return true
    }
  }

  /// The outside condition behind a slot power fault is gone. If software
  /// is still asking for power, power returns now and the card takes its
  /// reset recovery and link-training time again. False when no injected
  /// fault is present.
  @discardableResult
  public func clearSlotPowerFault(on port: HostedPCIFunction) -> Bool {
    let now = now()
    return locked {
      guard port.bridge === self, port.present, port.kind.hasSlot, port.slotPowerFaulted
      else { return false }
      port.slotPowerFaulted = false
      if port.slotPowered, !port.children.isEmpty {
        port.slotLinkStartedAt = now
        for child in port.children.values {
          setReady(child, at: now &+ timing.resetRecoveryTicks)
        }
      }
      refreshLink(port, now: now)
      updateHotPlugInterrupt(port)
      return true
    }
  }

  // MARK: Reachability

  /// Whether a slot's link is active at `now`. Training is timed from the
  /// insertion or power application; nothing scans all ports as time passes.
  private func slotLinkActive(_ port: HostedPCIFunction, now: UInt64) -> Bool {
    guard !port.children.isEmpty, port.slotPowered, let started = port.slotLinkStartedAt
    else { return false }
    return now &- started >= timing.linkTrainingTicks
  }

  /// Whether a port passes anything between its two sides.
  func forwards(_ port: HostedPCIFunction, now: UInt64) -> Bool {
    port.present && now >= port.readyAt && !port.secondaryInReset && port.slotPowered
      && port.powerState == 0 && (!port.kind.hasSlot || slotLinkActive(port, now: now))
  }

  /// Whether every port above `function` passes accesses down to it.
  func reachable(_ function: HostedPCIFunction, now: UInt64) -> Bool {
    guard function.present else { return false }
    var port = function.parent
    while let above = port {
      guard forwards(above, now: now) else { return false }
      port = above.parent
    }
    return true
  }

  func mayMaster(_ function: HostedPCIFunction, now: UInt64) -> Bool {
    guard function.present, function.masterEnabled, function.powerState == 0,
      now >= function.readyAt
    else { return false }
    var port = function.parent
    while let above = port {
      guard forwards(above, now: now), above.masterEnabled else { return false }
      port = above.parent
    }
    return true
  }

  private func rebuildBuses() {
    for index in busPorts.indices { busPorts[index] = nil }
    func descend(_ ports: Dictionary<UInt8, HostedPCIFunction>.Values, bus: UInt8, last: UInt8) {
      for port in ports where port.kind.isPort {
        let secondary = port.config[PCIOffset.secondaryBus]
        // A subordinate number past the range above it reaches as far as
        // that range does: enumeration leaves it at 255 while it descends.
        let subordinate = min(port.config[PCIOffset.subordinateBus], last)
        guard secondary > bus, secondary <= subordinate,
          busPorts[Int(secondary)] == nil
        else { continue }
        busPorts[Int(secondary)] = port
        descend(port.children.values, bus: secondary, last: subordinate)
      }
    }
    descend(roots.values, bus: firstBus, last: lastBus)
    busesStale = false
  }

  /// The function a configuration access names; nil when nothing answers
  /// there. Under the lock.
  private func find(bus: UInt8, device: UInt8, function: UInt8, now: UInt64) -> HostedPCIFunction? {
    guard bus >= firstBus, bus <= lastBus else { return nil }
    let key = device << 3 | function
    let found: HostedPCIFunction?
    if bus == firstBus {
      found = roots[key]
    } else {
      if busesStale { rebuildBuses() }
      found = busPorts[Int(bus)]?.children[key]
    }
    guard let found, reachable(found, now: now) else { return nil }
    return found
  }

  // MARK: Configuration space

  /// A configuration load that says whether a function completed it. Nil is
  /// the absent or not-yet-ready answer (no completion or configuration
  /// request retry); the all-ones bit pattern remains available as the value
  /// of a register that genuinely reads that way.
  func configurationLoadIfPresent(
    bus: UInt8, device: UInt8, function: UInt8, register: Int, width: Int
  ) -> UInt64? {
    let now = now()
    return locked {
      guard width == 1 || width == 2 || width == 4,
        let target = find(bus: bus, device: device, function: function, now: now)
      else {
        unclaimed &+= 1
        return nil
      }
      if target.kind.hasSlot { refreshHotPlug(target, now: now) }
      guard now >= target.readyAt else {
        premature &+= 1
        return nil
      }
      guard register + width <= target.config.count else { return 0 }
      var value: UInt64 = 0
      for index in 0..<width { value |= UInt64(target.config[register + index]) << (8 * UInt64(index)) }
      return value
    }
  }

  func configurationLoad(
    bus: UInt8, device: UInt8, function: UInt8, register: Int, width: Int
  ) -> UInt64 {
    if let value = configurationLoadIfPresent(
      bus: bus, device: device, function: function, register: register, width: width)
    {
      return value
    }
    return width >= 8 ? .max : (1 << (8 * UInt64(width))) - 1
  }

  func configurationStore(
    bus: UInt8, device: UInt8, function: UInt8, register: Int, width: Int, value: UInt64
  ) {
    let now = now()
    locked {
      guard width == 1 || width == 2 || width == 4,
        let target = find(bus: bus, device: device, function: function, now: now)
      else {
        unclaimed &+= 1
        return
      }
      if target.kind.hasSlot { refreshHotPlug(target, now: now) }
      guard now >= target.readyAt else {
        premature &+= 1
        return
      }
      guard register + width <= target.config.count else { return }
      let writesSlotControl =
        register < PCIOffset.slotControl + 2 && PCIOffset.slotControl < register + width
      let before = (
        command: target.config[PCIOffset.command], power: target.powerState,
        inReset: target.secondaryInReset
      )
      var changed = false
      var startReset = false
      for index in 0..<width {
        let offset = register + index
        let byte = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index)))
        let old = target.config[offset]
        var new = old & ~target.writable[offset] | byte & target.writable[offset]
        new &= ~(byte & target.clearing[offset])
        if new != old {
          target.config[offset] = new
          changed = true
        }
        // Initiate function-level reset: a bit that always reads as zero.
        if offset == PCIOffset.deviceControl + 1, byte & 0x80 != 0 { startReset = true }
      }
      if startReset, target.functionLevelReset, !target.kind.isPort {
        reset(target, kind: .functionLevel, now: now)
        target.readyAt = now &+ timing.resetRecoveryTicks
        return
      }
      // A store to slot control is a hot-plug command even when it leaves
      // the register's value unchanged; every other unchanged store is inert.
      guard changed || writesSlotControl else { return }
      settle(target, register: register, width: width, before: before, now: now)
    }
  }

  /// What a store sets in motion.
  private func settle(
    _ target: HostedPCIFunction, register: Int, width: Int,
    before: (command: UInt8, power: UInt8, inReset: Bool),
    now: UInt64
  ) {
    func touches(_ offset: Int, _ count: Int) -> Bool {
      register < offset + count && offset < register + width
    }
    if touches(PCIOffset.powerControl, 1) {
      let asked = target.powerState
      if asked == 1 || asked == 2 {
        // D1 and D2 are not offered: the state does not change.
        target.config[PCIOffset.powerControl] =
          target.config[PCIOffset.powerControl] & ~0x03 | before.power
      } else if asked != before.power {
        if asked == 0, !target.keepsStateInLowPower {
          reset(target, kind: .powerState, now: now)
        }
        target.readyAt = now &+ timing.powerRecoveryTicks
      }
    }
    if target.kind.isPort {
      if touches(PCIOffset.primaryBus, 3) { busesStale = true }
      if touches(PCIOffset.bridgeControl, 1), target.secondaryInReset != before.inReset {
        if target.secondaryInReset {
          for child in target.children.values { resetTree(child, kind: .secondaryBus, now: now) }
        } else {
          for child in target.children.values {
            setReady(child, at: now &+ timing.resetRecoveryTicks)
          }
        }
      }
      if target.kind.hasSlot {
        if touches(PCIOffset.slotControl, 2), target.hotPlug || target.powerController {
          target.slotCommandCompletionAt = now &+ timing.slotCommandTicks
          if timing.slotCommandTicks == 0 {
            target.slotCommandCompletionAt = nil
            completeSlotCommand(target, now: now)
          }
        }
        refreshHotPlug(target, now: now)
      }
    }
    if target.pageRequestOffset != 0, touches(target.pageRequestOffset + 4, 1) {
      target.pageRequestsChanged()
    }
    refreshDecoding(target)
    deliverPending(target, now: now)
    driveLine(target)
  }

  // MARK: Resets and links

  /// The function loses what software wrote to it.
  func reset(_ function: HostedPCIFunction, kind: HostedPCIResetKind, now: UInt64) {
    let slotStatus = function.config[PCIOffset.slotStatus]
    function.config = function.pristine
    function.resetTable()
    function.resets &+= 1
    if function.kind.isPort {
      busesStale = true
      if function.kind.hasSlot {
        // The card is where it was; the reset itself starts the link over.
        function.config[PCIOffset.slotStatus] = slotStatus & 0x40
        function.slotCommandCompletionAt = nil
        // The control register returns to its power-on reset state with
        // the rest of the port; the controller's output follows it.
        function.slotPowerOutput = true
        function.slotLinkStartedAt =
          function.children.isEmpty || !function.slotPowered ? nil : now
        refreshLink(function, now: now)
        function.config[PCIOffset.slotStatus + 1] &= ~0x01
        function.hotPlugLevel = false
        function.pinAsserted = false
      }
    }
    refreshDecoding(function)
    driveLine(function)
    if let notify = function.onReset { notices.append((notify, kind)) }
  }

  private func resetTree(_ function: HostedPCIFunction, kind: HostedPCIResetKind, now: UInt64) {
    reset(function, kind: kind, now: now)
    for child in function.children.values { resetTree(child, kind: kind, now: now) }
  }

  private func setReady(_ function: HostedPCIFunction, at ticks: UInt64) {
    function.readyAt = ticks
    for child in function.children.values { setReady(child, at: ticks) }
  }

  /// Bring the time-dependent parts of one slot up to `now`: a command
  /// whose time has passed completes, and a link whose training time has
  /// passed changes state. This is deliberately confined to the port being
  /// touched, so a configuration access never scans the hierarchy.
  private func refreshHotPlug(_ port: HostedPCIFunction, now: UInt64) {
    if let completion = port.slotCommandCompletionAt, now >= completion {
      port.slotCommandCompletionAt = nil
      // Power physically changed when the command completed, not when
      // software next happened to touch configuration space. Recovery and
      // link training therefore count from the completion timestamp even
      // though this lazy model performs the state transition on first use.
      completeSlotCommand(port, now: completion)
    }
    refreshLink(port, now: now)
    updateHotPlugInterrupt(port)
  }

  /// Finishes a slot-control command: reports completion when the slot
  /// does so, then actuates the power state the control register now
  /// asks for. Indicator and event-enable fields already live in the
  /// register; power is the physical output whose actuation the command
  /// time covers.
  private func completeSlotCommand(_ port: HostedPCIFunction, now: UInt64) {
    if port.hotPlug, !port.slotFeatures.noCommandCompleted {
      port.config[PCIOffset.slotStatus] |= 0x10
    }
    guard port.powerController else { return }
    let requested = port.slotPowerRequested
    guard requested != port.slotPowerOutput else { return }
    port.slotPowerOutput = requested
    guard !port.slotPowerFaulted else { return }
    if requested {
      port.slotLinkStartedAt = port.children.isEmpty ? nil : now
      for child in port.children.values {
        setReady(child, at: now &+ timing.resetRecoveryTicks)
      }
    } else {
      port.slotLinkStartedAt = nil
      for child in port.children.values { resetTree(child, kind: .cold, now: now) }
    }
    refreshLink(port, now: now)
  }

  /// A slot's link is up while a card is in it, it has power and the link
  /// has had its training time. A change is latched where the port reports
  /// link-active changes.
  private func refreshLink(_ port: HostedPCIFunction, now: UInt64) {
    let up = slotLinkActive(port, now: now)
    guard up != port.linkUp else { return }
    if up {
      port.config[PCIOffset.linkStatus + 1] |= 0x20
    } else {
      port.config[PCIOffset.linkStatus + 1] &= ~0x20
    }
    if port.slotFeatures.linkActiveReporting {
      port.config[PCIOffset.slotStatus + 1] |= 0x01
    }
  }

  /// A hot-plug port interrupts while an event it was asked to report is
  /// latched: a message when that starts, or its pin for as long as it
  /// lasts. Every implemented event enable takes part, not only presence
  /// and link changes.
  private func updateHotPlugInterrupt(_ port: HostedPCIFunction) {
    guard port.hotPlug else { return }
    let control = port.word(PCIOffset.slotControl)
    let status = port.word(PCIOffset.slotStatus)
    var watched: UInt16 = 0
    if control & 0x0001 != 0 { watched |= 0x0001 }
    if control & 0x0002 != 0 { watched |= 0x0002 }
    if control & 0x0004 != 0 { watched |= 0x0004 }
    if control & 0x0008 != 0 { watched |= 0x0008 }
    if control & 0x0010 != 0 { watched |= 0x0010 }
    if control & 0x1000 != 0 { watched |= 0x0100 }
    let level = control & 0x20 != 0 && status & watched != 0
    if level, !port.hotPlugLevel, port.messagesEnabled { _ = send(port, vector: 0, now: now()) }
    port.hotPlugLevel = level
    port.pinAsserted = level
    driveLine(port)
  }
}

/// Configuration access by segment and requester identifier, as a kernel's
/// enumeration makes it before any mapping exists (the members of
/// `PciEnumerationAccess` in tarwin-device). A function that is absent
/// reads as all ones.
public struct HostedPCIConfigurationAccess: Sendable {
  public let bridge: HostedPCIHostBridge

  public init(bridge: HostedPCIHostBridge) { self.bridge = bridge }

  public mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    guard segment == bridge.segment, offset < 4096, offset & 3 == 0 else { return .max }
    return UInt32(
      truncatingIfNeeded: bridge.configurationLoad(
        bus: UInt8(requester >> 8), device: UInt8(requester >> 3 & 0x1F),
        function: UInt8(requester & 7), register: Int(offset), width: 4))
  }

  public mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {
    guard segment == bridge.segment, offset < 4096, offset & 3 == 0 else { return }
    bridge.configurationStore(
      bus: UInt8(requester >> 8), device: UInt8(requester >> 3 & 0x1F),
      function: UInt8(requester & 7), register: Int(offset), width: 4, value: UInt64(value))
  }
}
