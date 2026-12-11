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
    guard doorbell >= 8192,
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

  /// Discard a physical route and synchronize the discard before the caller
  /// releases the interrupt's software bookkeeping.
  public mutating func discardRoute(device: UInt32, event: UInt32, vpe: GICv4Vpe) -> Bool {
    let command = GICv4Command.discard(device: device, event: event)
    let batch = synchronizedBatch(command, GICv4Command.sync(vpe: vpe.id))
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
