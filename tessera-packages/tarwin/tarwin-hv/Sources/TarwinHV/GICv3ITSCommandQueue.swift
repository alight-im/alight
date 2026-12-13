// §23.4 guest-facing virtual ITS command queue. `VGicv3ITS` owns the logical
// translation state synchronously; this type owns the architectural producer /
// consumer ring through which a guest submits command packets. Queue memory is
// deliberately behind a narrow machine-memory interface: this model proves a
// complete little-endian 32-byte packet before executing it and never treats a
// partial read as a command.
//
// Offsets and CWRITER/CREADR field positions follow the GIC architecture
// specification (IHI 0069). The implementation makes the architecture's
// synchronous-consumption choice: a write that publishes commands does not
// complete logically until every executable command up to the published tail
// has either executed or stalled the ring.

/// Access to guest-owned ITS command memory. `physical` is always the base of
/// one naturally aligned 32-byte command packet inside the queue. Returning
/// nil means the machine cannot prove every byte of that packet; the ring
/// stalls rather than inventing zeroes or executing a prefix.
public protocol VGicv3ITSCommandMemory {
  mutating func readCommand(physical: UInt64) -> ItsCommand?
}

/// The guest-visible control, command-base, producer and consumer registers
/// of one virtual ITS. The device/collection/interrupt translation tables do
/// not use guest memory in this composition, but the command queue itself is
/// architectural guest memory and is modeled exactly here.
///
/// A command whose operands or reserved bits are invalid stalls the queue.
/// The architecture permits either ignoring such a command or stopping queue
/// processing; stopping is the fail-closed choice. A memory-read failure uses
/// the same evidence latch. While stalled, further producer movement alone is
/// not proof that the guest repaired the offending packet. A later CWRITER
/// write with the architectural Retry bit set re-examines it; the first
/// successful consumption clears the stalled evidence because CREADR again
/// carries only its aligned offset.
public struct VGicv3ITSCommandQueue {
  public static let controlOffset: UInt64 = 0x00
  public static let typerOffset: UInt64 = 0x08
  public static let commandBaseOffset: UInt64 = 0x80
  public static let commandWriterOffset: UInt64 = 0x88
  public static let commandReaderOffset: UInt64 = 0x90

  private static let controlEnabled = UInt64(1)
  private static let controlQuiescent = UInt64(1) << 31
  private static let validBit = UInt64(1) << 63
  private static let offsetMask = UInt64(0x000f_ffe0)
  private static let retryBit = UInt64(1)
  private static let stalledBit = UInt64(1)
  private static let physicalAddressMask = UInt64(0x000f_ffff_ffff_f000)

  /// The fixed GITS_TYPER value exposed with this logical implementation.
  public let typer: UInt64
  private var control: UInt64
  private var commandBase: UInt64 = 0
  private var commandWriter: UInt64 = 0
  private var commandReader: UInt64 = 0

  public init(typer: UInt64 = VGicv3ITS.implementedTyper) {
    self.typer = typer
    control = Self.controlQuiescent
  }

  /// Raw architectural register state for compositors and tests. CWRITER's
  /// Retry bit is write-only, so the readable producer value never carries it.
  public var controlValue: UInt64 { control }
  public var commandBaseValue: UInt64 { commandBase }
  public var commandWriterValue: UInt64 { commandWriter }
  public var commandReaderValue: UInt64 { commandReader }
  public var enabled: Bool { control & Self.controlEnabled != 0 }
  public var stalled: Bool { commandReader & Self.stalledBit != 0 }

  private static func readSlice(_ value: UInt64, offset: UInt64, width: Int) -> UInt64? {
    if width == 8 { return offset & 7 == 0 ? value : nil }
    guard width == 4, offset & 3 == 0 else { return nil }
    return offset & 4 == 0 ? value & 0xffff_ffff : value >> 32
  }

  private static func deposited(
    _ old: UInt64, value: UInt64, offset: UInt64, width: Int
  ) -> UInt64? {
    if width == 8 { return offset & 7 == 0 ? value : nil }
    guard width == 4, offset & 3 == 0 else { return nil }
    if offset & 4 == 0 {
      return old & 0xffff_ffff_0000_0000 | (value & 0xffff_ffff)
    }
    return old & 0xffff_ffff | (value & 0xffff_ffff) << 32
  }

  /// Read one implemented register. Width-four reads of either half of a
  /// sixty-four-bit register are supported, as is one aligned width-eight
  /// read. Unknown or unimplemented offsets return nil so the machine
  /// compositor can own identity, table or translation-frame registers
  /// without this type inventing their values.
  public func readRegister(offset: UInt64, width: Int) -> UInt64? {
    switch offset {
    case Self.controlOffset where width == 4:
      return control
    case Self.typerOffset, Self.typerOffset + 4:
      return Self.readSlice(typer, offset: offset, width: width)
    case Self.commandBaseOffset, Self.commandBaseOffset + 4:
      return Self.readSlice(commandBase, offset: offset, width: width)
    case Self.commandWriterOffset, Self.commandWriterOffset + 4:
      return Self.readSlice(commandWriter, offset: offset, width: width)
    case Self.commandReaderOffset, Self.commandReaderOffset + 4:
      return Self.readSlice(commandReader, offset: offset, width: width)
    default:
      return nil
    }
  }

  private func commandQueue() -> (base: UInt64, entries: Int)? {
    guard commandBase & Self.validBit != 0 else { return nil }
    // SIZE is pages - 1. Every page holds exactly 128 32-byte commands, and
    // the architectural base address is the 4-KiB-aligned field in bits
    // [51:12]. Cacheability and shareability are machine-memory attributes,
    // not queue occupancy state.
    let entries = (Int(commandBase & 0xff) + 1) * 128
    return (commandBase & Self.physicalAddressMask, entries)
  }

  private static func producerIndex(_ raw: UInt64, entries: Int) -> Int? {
    // Bits [19:5] are the byte offset. Because commands are 32 bytes, the
    // extracted field value is also the command index. Low bits other than
    // the write-only retry bit and all bits above the field are reserved and
    // are not stored by the write path, but corrupt reset/migration state is
    // still refused here rather than interpreted modulo the ring.
    guard raw & ~Self.offsetMask == 0 else { return nil }
    let index = Int(raw >> 5)
    return index < entries ? index : nil
  }

  private mutating func markStalled() {
    commandReader = (commandReader & Self.offsetMask) | Self.stalledBit
  }

  /// Consume every command newly visible at the producer tail. The selected
  /// command's logical outcome is exactly the configuration-aware
  /// `VGicv3ITS.execute`; CREADR advances only when that outcome is success.
  /// The direct-injection closure is the same scalar hardware-cache boundary
  /// as that executor. A failure stops the ring before any later command with
  /// Stalled set. No partial command packet is executed, and an INV/INVALL
  /// whose architectural configuration byte or direct-injection invalidation
  /// cannot be proven is a real execution failure rather than a fictitious
  /// synchronization point.
  private mutating func processCommands<
    Memory: VGicv3ITSCommandMemory, Configuration: VGicv3LpiConfigurationEnvironment
  >(
    its: inout VGicv3ITS, memory: inout Memory,
    lpiConfiguration: inout Configuration, retry: Bool = false,
    invalidateDirect: (Int, UInt32, VGicv3LpiConfigurationByte) -> Bool,
    reconcile: (inout VGicv3ITS, VGicItsReconcileScope) -> Void
  ) {
    guard enabled, let queue = commandQueue() else { return }
    if stalled && !retry { return }
    guard let writer = Self.producerIndex(commandWriter, entries: queue.entries),
      let initialReader = Self.producerIndex(commandReader & Self.offsetMask, entries: queue.entries)
    else { return }

    var reader = initialReader
    while reader != writer {
      let address = queue.base + UInt64(reader * 32)
      guard let command = memory.readCommand(physical: address) else {
        markStalled()
        return
      }
      guard its.execute(
        command: command, lpiConfiguration: &lpiConfiguration,
        invalidateDirect: invalidateDirect)
      else {
        // MAPD is the one command whose failure can still mutate routing:
        // replacement invalidates the device's old translation table before
        // the replacement allocation that may fail. Reconciling the device
        // scope here converges the physical mirror with that architectural
        // invalidation; for every other shape-invalid or refused command the
        // scope is a no-op because reconciliation is idempotent convergence
        // rather than an event count.
        if command[0] & 0xff == 0x08, let scope = VGicv3ITS.reconcileScope(of: command) {
          reconcile(&its, scope)
        }
        markStalled()
        return
      }
      if let scope = VGicv3ITS.reconcileScope(of: command) {
        reconcile(&its, scope)
      }
      reader = reader + 1 == queue.entries ? 0 : reader + 1
      commandReader = UInt64(reader * 32)
    }
  }

  /// Write one implemented control-ring register. Writes to read-only
  /// offsets are completed and ignored, matching their architectural write-
  /// ignore behavior; unknown offsets return false for composition elsewhere.
  /// GITS_CREADR is read-only in this non-debug-secure virtual composition.
  /// `invalidateDirect` is consulted only by INV/INVALL after the guest-memory
  /// byte is proven and before the virtual cache commit; it receives that
  /// exact configuration evidence. The default means no additional
  /// direct-injection cache exists. A machine using GICv4.1 passes a closure
  /// that publishes its physical-table encoding as needed and completes the
  /// appropriate physical invalidation, or fails the command rather than
  /// letting hardware retain stale configuration.
  /// `reconcile` is invoked on the machine's serialized lane immediately
  /// after each executed command that changed interrupt routing, with the
  /// exact scope that changed; the default means the machine has no direct
  /// injection to keep coherent. Because the closure runs between the
  /// virtual commit and the next command, it is the earliest point at which
  /// physical mirroring can converge — a composition that defers it past
  /// the queue write leaves hardware injecting translations the guest has
  /// already destroyed for the whole delay.
  public mutating func writeRegister<
    Memory: VGicv3ITSCommandMemory, Configuration: VGicv3LpiConfigurationEnvironment
  >(
    offset: UInt64, width: Int, value: UInt64,
    its: inout VGicv3ITS, memory: inout Memory,
    lpiConfiguration: inout Configuration,
    invalidateDirect: (Int, UInt32, VGicv3LpiConfigurationByte) -> Bool = { _, _, _ in true },
    reconcile: (inout VGicv3ITS, VGicItsReconcileScope) -> Void = { _, _ in }
  ) -> Bool {
    if offset == Self.controlOffset, width == 4 {
      let enable = value & Self.controlEnabled != 0
      if enable {
        let wasEnabled = enabled
        control |= Self.controlEnabled
        if !wasEnabled {
          processCommands(
            its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration,
            invalidateDirect: invalidateDirect, reconcile: reconcile)
        }
      } else {
        control &= ~Self.controlEnabled
      }
      return true
    }

    if offset == Self.commandBaseOffset || offset == Self.commandBaseOffset + 4,
      width == 4 || width == 8
    {
      // Once enabled this implementation makes CBASER read-only, an
      // implementation-defined choice explicitly permitted because changing
      // live queue geometry cannot be made atomic with consumption.
      guard !enabled else { return true }
      guard let next = Self.deposited(
        commandBase, value: value, offset: offset - Self.commandBaseOffset, width: width)
      else { return false }
      commandBase = next
      commandReader = 0
      return true
    }

    if offset == Self.commandWriterOffset || offset == Self.commandWriterOffset + 4,
      width == 4 || width == 8
    {
      guard width != 8 || offset == Self.commandWriterOffset else { return false }
      // Bits [31:20], [4:1] and the high half are reserved. Only the byte
      // offset in bits [19:5] is architectural producer state; bit zero is
      // the write-only Retry request and is never readable state.
      if width == 8 || offset == Self.commandWriterOffset {
        let retry = value & Self.retryBit != 0
        commandWriter = value & Self.offsetMask
        processCommands(
          its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration, retry: retry,
          invalidateDirect: invalidateDirect, reconcile: reconcile)
      }
      return true
    }

    if offset == Self.commandReaderOffset || offset == Self.commandReaderOffset + 4,
      width == 4 || width == 8
    {
      return width != 8 || offset == Self.commandReaderOffset
    }

    if offset == Self.typerOffset || offset == Self.typerOffset + 4,
      width == 4 || width == 8
    {
      return width != 8 || offset == Self.typerOffset
    }
    return false
  }
}
