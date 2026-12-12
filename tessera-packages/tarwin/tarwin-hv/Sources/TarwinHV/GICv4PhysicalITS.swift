// §23.4 "vGICv3 with ITS, using GICv4.1 direct injection where present".
//
// `GICv4.swift` describes the direct-injection commands and the architectural
// vPE residency state. This file is the physical-ITS boundary that drives
// those commands. It deliberately does not know whether commands travel
// through memory-mapped queue writes, an interrupt-completion poll, or a
// platform mailbox: that is machine composition. What is fixed here is the
// transactional discipline — batches are published all-or-none, every
// command batch ends in the v4.1 VSYNC that makes its predecessor commands
// architecturally complete, and a completion whose outcome cannot be proven
// quarantines the coordinator rather than letting software state diverge from
// silicon state.

/// A bounded physical-ITS command batch. Batches are values rather than
/// heap arrays because this type is used on interrupt-management paths where
/// allocation is not acceptable. Four commands cover the longest sequence
/// used by the coordinator today; the all-or-none publication contract makes
/// a partially published batch impossible to observe as successful.
public struct GICv4CommandBatch: Equatable, Sendable {
  public private(set) var commands: InlineArray<4, ItsCommand>
  public private(set) var count: UInt8 = 0

  public init() {
    commands = InlineArray(repeating: [0, 0, 0, 0])
  }

  /// Append one command. False means the fixed batch capacity is full; this
  /// is a programming error in the caller rather than backpressure, because
  /// the command sequences are statically bounded.
  public mutating func append(_ command: ItsCommand) -> Bool {
    guard count < 4 else { return false }
    commands[Int(count)] = command
    count += 1
    return true
  }

  /// Visit the commands in publication order without allocating a snapshot.
  public func forEach(_ body: (ItsCommand) -> Void) {
    for index in 0..<Int(count) { body(commands[index]) }
  }

  /// Batches compare only their live publication prefix. Bytes beyond `count`
  /// are unused batch capacity, not commands consumed by the ITS.
  public static func == (left: Self, right: Self) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<Int(left.count) {
      for word in 0..<4 where left.commands[index][word] != right.commands[index][word] {
        return false
      }
    }
    return true
  }
}

/// The machine's physical ITS command queue as seen by the hypervisor.
///
/// `publish` is transactional across a whole batch: false means no command
/// in that batch became visible to the ITS; true means every command became
/// visible in order and will be consumed. Implementations preflight queue
/// capacity before touching the producer index so a full queue cannot split
/// a batch. `waitForCompletion` waits until the completion point of the
/// batch's final command. Because coordinator batches end in VSYNC, a true
/// result also proves the architectural effect of the preceding commands.
/// False from `waitForCompletion` means the outcome is unknown, not
/// necessarily that the commands did not execute.
public protocol GICv4PhysicalCommandQueue {
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool
  mutating func waitForCompletion() -> Bool
}

/// The register, queue-memory and ordering operations of one physical ITS
/// command ring. Offsets are architectural byte offsets in the ITS frame.
///
/// The implementation owns how MMIO and queue memory are reached. Register
/// reads must include every architecturally meaningful status bit and must
/// fail closed when the machine cannot prove a value. A false register-write
/// result means the write was definitely not accepted; an uncertain posted
/// write is not a valid implementation of this protocol. Command-memory
/// writes are little-endian 32-byte command packets. They are not visible to
/// the ITS merely because they reached memory: `synchronizeCommandMemory`
/// performs the cache maintenance and architectural barrier needed for every
/// command written since the preceding synchronization, before the producer
/// index is updated.
public protocol GICv4ITSCommandRingInterface {
  mutating func readRegister(offset: UInt64) -> UInt64?
  mutating func writeRegister(offset: UInt64, value: UInt64) -> Bool
  mutating func writeCommand(byteOffset: UInt32, command: ItsCommand) -> Bool
  mutating func synchronizeCommandMemory() -> Bool
}

/// A serialized physical ITS command ring implementing
/// `GICv4PhysicalCommandQueue` over the architectural GITS_CWRITER/GITS_CREADR
/// producer-consumer mechanism. The architecture-neutral coordinator above
/// therefore has a production queue implementation rather than only a test
/// closure, while cache maintenance, MMIO and queue placement stay with the
/// machine owner through `GICv4ITSCommandRingInterface`.
///
/// Construction adopts only an empty, quiescent ring. The machine owner must
/// already have installed GITS_CBASER for pinned, naturally sized command
/// memory and must have enabled the ITS for command execution. Sole ownership
/// is part of the type's contract: no other writer may move GITS_CWRITER.
/// The producer index is advanced only after every packet and the required
/// memory-ordering point complete, so a failure before that write is a clean
/// all-or-none publication failure. Once the index write succeeds the batch
/// is hardware-visible even if completion evidence is later lost.
public struct GICv4ITSCommandRing<Interface: GICv4ITSCommandRingInterface>:
  GICv4PhysicalCommandQueue
{
  // Computed because Swift does not permit stored static properties in a
  // generic type; these remain compile-time architectural constants in use.
  public static var controlWriterOffset: UInt64 { 0x88 }
  public static var controlReaderOffset: UInt64 { 0x90 }
  public static var commandBytes: UInt32 { 32 }
  public static var maximumQueueBytes: UInt32 { 256 * 4096 }

  private var interface: Interface
  public let queueBytes: UInt32
  /// Additional reads permitted after the first completion sample. Zero still
  /// samples once; the architecture supplies no timeout, so the bound is a
  /// machine-owner policy rather than hidden unbounded spinning.
  public let completionPolls: UInt32
  /// The last producer offset committed to GITS_CWRITER by this owner.
  public private(set) var writerOffset: UInt32

  private static func validQueueBytes(_ bytes: UInt32) -> Bool {
    // GITS_CBASER describes command memory in whole 4 KiB pages. Smaller or
    // misaligned arithmetic may be a useful mathematical ring, but it is not
    // a queue the architectural register can name.
    bytes >= 4096 && bytes & 4095 == 0 && bytes <= maximumQueueBytes
  }

  private static func controlOffset(_ raw: UInt64, queueBytes: UInt32)
    -> (byteOffset: UInt32, flag: Bool)?
  {
    // Bits [19:5] are the byte offset. Bit zero is CREADR.Stalled or
    // CWRITER.Retry depending on the register; bits [4:1] are reserved in
    // both. Rejecting reserved or misaligned evidence prevents an error
    // report from masquerading as forward progress.
    guard raw & ~UInt64(0xf_ffff) == 0, raw & 0x1e == 0 else { return nil }
    let offset = UInt32(raw & 0x000f_ffe0)
    guard offset < queueBytes else { return nil }
    return (offset, raw & 1 != 0)
  }

  private static func advanced(_ offset: UInt32, queueBytes: UInt32) -> UInt32 {
    let next = offset + commandBytes
    return next == queueBytes ? 0 : next
  }

  private static func freeBytes(writer: UInt32, reader: UInt32, queueBytes: UInt32) -> UInt32 {
    if reader > writer { return reader - writer - commandBytes }
    return queueBytes - writer + reader - commandBytes
  }

  /// Adopt an empty ring. Equality of the two offsets is the architectural
  /// empty condition; adopting a nonempty ring would make this owner wait on
  /// or overwrite commands whose transaction it did not publish.
  public init?(interface: Interface, queueBytes: UInt32, completionPolls: UInt32) {
    guard Self.validQueueBytes(queueBytes) else { return nil }
    self.interface = interface
    self.queueBytes = queueBytes
    self.completionPolls = completionPolls
    writerOffset = 0
    guard adoptQuiescentRing() else { return nil }
  }

  /// Re-adopt the ring after the machine owner has reset it and quiesced all
  /// consumers. This performs the same empty-ring proof as initialization and
  /// is the ring-side counterpart of coordinator recovery.
  public mutating func adoptQuiescentRing() -> Bool {
    guard let rawReader = interface.readRegister(offset: Self.controlReaderOffset),
      let rawWriter = interface.readRegister(offset: Self.controlWriterOffset),
      let reader = Self.controlOffset(rawReader, queueBytes: queueBytes),
      let writer = Self.controlOffset(rawWriter, queueBytes: queueBytes),
      !reader.flag, !writer.flag, reader.byteOffset == writer.byteOffset
    else { return false }
    writerOffset = writer.byteOffset
    return true
  }

  /// Publish a batch atomically at the current producer tail. Preflighting
  /// the circular free space before the first packet write and committing
  /// only through the final GITS_CWRITER update prevents a full or failing
  /// queue from exposing a prefix of the batch.
  public mutating func publish(_ batch: GICv4CommandBatch) -> Bool {
    guard batch.count != 0 else { return false }
    guard let rawReader = interface.readRegister(offset: Self.controlReaderOffset),
      let rawWriter = interface.readRegister(offset: Self.controlWriterOffset),
      let reader = Self.controlOffset(rawReader, queueBytes: queueBytes),
      let writer = Self.controlOffset(rawWriter, queueBytes: queueBytes),
      !writer.flag, writer.byteOffset == writerOffset,
      !reader.flag,
      Self.freeBytes(writer: writerOffset, reader: reader.byteOffset, queueBytes: queueBytes)
        >= UInt32(batch.count) * Self.commandBytes
    else { return false }

    var tail = writerOffset
    for index in 0..<Int(batch.count) {
      guard interface.writeCommand(byteOffset: tail, command: batch.commands[index])
      else { return false }
      tail = Self.advanced(tail, queueBytes: queueBytes)
    }
    guard interface.synchronizeCommandMemory(),
      interface.writeRegister(offset: Self.controlWriterOffset, value: UInt64(tail))
    else { return false }
    writerOffset = tail
    return true
  }

  /// Wait until GITS_CREADR reaches the last committed producer offset.
  /// Command execution is in queue order, so this also proves every earlier
  /// command published by this ring. A malformed reader value, the stalled
  /// flag or exhaustion of the bounded poll leaves completion unknown; the
  /// coordinator owns the resulting quarantine decision.
  public mutating func waitForCompletion() -> Bool {
    var remaining = completionPolls
    while true {
      guard let rawReader = interface.readRegister(offset: Self.controlReaderOffset),
        let reader = Self.controlOffset(rawReader, queueBytes: queueBytes),
        !reader.flag
      else { return false }
      if reader.byteOffset == writerOffset { return true }
      guard remaining != 0 else { return false }
      remaining -= 1
    }
  }
}

/// The machine-wide coordinator that mirrors direct-injection state onto the
/// physical ITS. It owns neither vPE identifiers nor table memory; it owns
/// command ordering, synchronization and the conservative failure state.
///
/// Once completion evidence is lost, no further mutating command is issued:
/// the queue may already contain commands whose effect software cannot prove,
/// and adding dependent commands would compound an unknown hardware state.
/// Recovery is explicit and requires the machine owner to have reset the
/// queue and quiesced every affected vPE.
public struct GICv4DirectInjectionCoordinator<Queue: GICv4PhysicalCommandQueue> {
  private var queue: Queue
  public private(set) var completionEvidenceLost = false

  public init(queue: Queue) { self.queue = queue }

  private mutating func synchronized(_ batch: GICv4CommandBatch) -> Bool {
    guard !completionEvidenceLost else { return false }
    guard queue.publish(batch) else { return false }
    guard queue.waitForCompletion() else {
      completionEvidenceLost = true
      return false
    }
    return true
  }

  private func synchronizedBatch(_ first: ItsCommand, _ second: ItsCommand? = nil)
    -> GICv4CommandBatch
  {
    var batch = GICv4CommandBatch()
    _ = batch.append(first)
    if let second { _ = batch.append(second) }
    return batch
  }

  /// Clear the failure latch after the machine owner has reset the physical
  /// command queue and established that every vPE using it is quiescent.
  /// Without that evidence there is no safe way to infer which accepted
  /// commands already mutated redistributor or ITS state.
  public mutating func recoverAfterQueueReset(vPEsQuiesced: Bool) -> Bool {
    guard vPEsQuiesced else { return false }
    completionEvidenceLost = false
    return true
  }

  /// Map one vPE and synchronize the physical ITS before software records it
  /// as mapped. A publication failure is clean pre-commit state. A completion
  /// failure does not mark the vPE mapped in software even though hardware may
  /// have mapped it; the coordinator's failure latch is the recovery boundary
  /// for that deliberate divergence.
  public mutating func mapVpe(
    _ vpe: inout GICv4Vpe,
    cpu: UInt32,
    redistributor: UInt64,
    pendingTable: UInt64,
    configurationTable: UInt64,
    tableBits: UInt8,
    pendingTableZeroed: Bool
  ) -> Bool {
    guard vpe.residency == .unmapped,
      let map = GICv4Command.mapVpe(
        vpe: vpe.id, redistributor: redistributor, pendingTable: pendingTable,
        configurationTable: configurationTable, tableBits: tableBits,
        doorbell: vpe.doorbell, pendingTableZeroed: pendingTableZeroed)
    else { return false }
    let batch = synchronizedBatch(map, GICv4Command.sync(vpe: vpe.id))
    guard synchronized(batch) else { return false }
    return vpe.mapped(cpu: cpu)
  }

  /// Publish and synchronize one VMOVP emitted by `GICv4Vpe.load`. This is
  /// the closure primitive the aarch64 run path needs: the vPE state machine
  /// remains in the run path, while command ordering and completion evidence
  /// stay here. The opcode, vPE identifier and default doorbell are checked
  /// so a corrupted closure cannot synchronize an unrelated command as though
  /// it were the migration whose scalar identity the caller captured before
  /// entering the vPE's mutating load operation.
  public mutating func synchronizeVpeMove(
    _ command: ItsCommand, vpeID: UInt16, doorbell: UInt32
  ) -> Bool {
    guard doorbell >= 8192 && doorbell <= 0x00ff_ffff,
      command[0] & 0xff == 0x22,
      command[1] >> 32 == UInt64(vpeID),
      command[3] == UInt64(doorbell)
    else { return false }
    var batch = GICv4CommandBatch()
    _ = batch.append(command)
    _ = batch.append(GICv4Command.sync(vpe: vpeID))
    return synchronized(batch)
  }

  /// Make a mapped vPE resident for a guest entry. When the vCPU migrated,
  /// the VMOVP emitted by `GICv4Vpe.load` is published and synchronized by
  /// this coordinator before the returned GICR_VPENDBASER value may be used.
  public mutating func loadVpe(
    _ vpe: inout GICv4Vpe,
    cpu: UInt32,
    redistributor: UInt64,
    itsList: UInt16,
    group0: Bool,
    group1: Bool
  ) -> UInt64? {
    guard !completionEvidenceLost else { return nil }
    let vpeID = vpe.id
    let doorbell = vpe.doorbell
    return vpe.load(
      cpu: cpu, redistributor: redistributor, itsList: itsList,
      group0: group0, group1: group1
    ) { command in
      self.synchronizeVpeMove(command, vpeID: vpeID, doorbell: doorbell)
    }
  }

  /// Unmap a parked vPE only after the invalidating VMAPP and its VSYNC have
  /// completed. A resident vPE is refused because the architectural ordering
  /// is first GICR_VPENDBASER.Valid=0 and Dirty clear, then VMAPP.Valid=0.
  public mutating func unmapVpe(_ vpe: inout GICv4Vpe, last: Bool = true) -> Bool {
    guard vpe.residency == .parked else { return false }
    let unmap = GICv4Command.unmapVpe(vpe: vpe.id, last: last)
    let batch = synchronizedBatch(unmap, GICv4Command.sync(vpe: vpe.id))
    guard synchronized(batch) else { return false }
    return vpe.unmapped()
  }

  /// Mirror one assigned-device interrupt route onto the physical ITS. The
  /// caller must already have validated the device/event widths for the
  /// machine and the guest INTID width for the vPE tables; this coordinator
  /// preserves synchronization, not device-assignment policy.
  public mutating func mapRoute(device: UInt32, event: UInt32, vpe: GICv4Vpe, intid: UInt32)
    -> Bool
  {
    guard let command = GICv4Command.mapInterrupt(
      device: device, event: event, vpe: vpe.id, intid: intid)
    else { return false }
    let batch = synchronizedBatch(command, GICv4Command.sync(vpe: vpe.id))
    return synchronized(batch)
  }

  /// Retarget a synchronized physical route after the guest retargeted its
  /// own vLPI. The vPE operand is the new target vPE.
  public mutating func moveRoute(device: UInt32, event: UInt32, vpe: GICv4Vpe) -> Bool {
    let command = GICv4Command.moveInterrupt(device: device, event: event, vpe: vpe.id)
    let batch = synchronizedBatch(command, GICv4Command.sync(vpe: vpe.id))
    return synchronized(batch)
  }

  /// Invalidate one physical route's cached configuration after its newer
  /// physical-table byte has been published. This is the required completion
  /// lane when the redistributors do not report direct LPI invalidation: the
  /// packet is a normal physical-ITS INV for the assigned device/event, but
  /// the trailing synchronization is VSYNC for the target vPE rather than a
  /// processor-collection SYNC. Publication itself remains the caller's
  /// ordering responsibility because this coordinator never owns table memory.
  public mutating func invalidateRoute(device: UInt32, event: UInt32, vpe: GICv4Vpe) -> Bool {
    invalidateRoute(device: device, event: event, vpeID: vpe.id)
  }

  /// The identifier form used by machine route tables, which already own the
  /// immutable target identity and must not manufacture a live `GICv4Vpe`
  /// value merely to name it in the synchronizing command.
  public mutating func invalidateRoute(device: UInt32, event: UInt32, vpeID: UInt16) -> Bool {
    let command = GICv4Command.invalidateInterrupt(device: device, event: event)
    let batch = synchronizedBatch(command, GICv4Command.sync(vpe: vpeID))
    return synchronized(batch)
  }

  /// Discard a physical route and synchronize the discard before the caller
  /// releases the interrupt's software bookkeeping.
  public mutating func discardRoute(device: UInt32, event: UInt32, vpe: GICv4Vpe) -> Bool {
    discardRoute(device: device, event: event, vpeID: vpe.id)
  }

  /// The identifier form used when the route owner rather than the caller's
  /// live vCPU object is the authority for the target identity.
  public mutating func discardRoute(device: UInt32, event: UInt32, vpeID: UInt16) -> Bool {
    let command = GICv4Command.discard(device: device, event: event)
    let batch = synchronizedBatch(command, GICv4Command.sync(vpe: vpeID))
    return synchronized(batch)
  }

  /// Reload every cached vLPI configuration of a vPE after wholesale guest
  /// property-table replacement.
  public mutating func invalidateAll(vpe: GICv4Vpe) -> Bool {
    let batch = synchronizedBatch(
      GICv4Command.invalidateAll(vpe: vpe.id), GICv4Command.sync(vpe: vpe.id))
    return synchronized(batch)
  }
}
