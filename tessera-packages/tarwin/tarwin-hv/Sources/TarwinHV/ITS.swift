// §23.4 vGICv3 ITS translation state. Logical device/collection tables are
// kernel-owned rather than guest-controlled memory. The translation pool is a
// fixed resource of the VM object; lookup is the device's base plus event
// number, never a search through every event ever used by the VM.

private let itsDeviceCount = 256
private let itsCollectionCount = 256
private let itsTranslationCount = 4096

private struct VGicItsDeviceEntry {
  var valid = false
  var base: UInt16 = 0
  var entries: UInt16 = 0
}

private struct VGicItsCollectionEntry {
  var valid = false
  var cpu: UInt16 = .max
}

private struct VGicItsSlot {
  var occupied = false
  var enabled = false
  var pending = false
  var active = false
  var device: UInt16 = 0
  var event: UInt32 = 0
  var collection: UInt8 = 0
  /// The effective redistributor target. Normally this follows the
  /// collection mapping, but MOVALL can move interrupt state without making
  /// the collection table name a different redistributor. `UInt16.max` is
  /// no target; cpuCount is bounded at 512, so the sentinel is unambiguous.
  var cpu: UInt16 = .max
  var intid: UInt32 = 0
  var priority: UInt8 = 0x80
  /// The priority latched when the CPU interface acknowledged the active
  /// interrupt. A later configuration invalidation updates the cached
  /// pending/delivery priority in `priority`; it cannot retroactively change
  /// the running priority of an interrupt already acknowledged, because that
  /// running priority is CPU-interface state until priority drop.
  var activePriority: UInt8 = 0
}

public struct VGicItsTranslation: Equatable {
  public let device: UInt32
  public let event: UInt32
  public let collection: UInt32
  public let intid: UInt32
  public let cpu: Int
  public let priority: UInt8

  public init(
    device: UInt32, event: UInt32, collection: UInt32, intid: UInt32, cpu: Int,
    priority: UInt8
  ) {
    self.device = device
    self.event = event
    self.collection = collection
    self.intid = intid
    self.cpu = cpu
    self.priority = priority
  }
}


/// The routing scope one successfully executed virtual ITS command changed.
/// Cache-synchronization commands (INV/INVALL), edge-triggering commands
/// (CLEAR/INT) and SYNC never produce a scope: none of them changes which
/// vCPU or vLPI a device/event routes to. Direct-injection reconciliation
/// is keyed on this evidence because mirroring individual commands would
/// duplicate work the idempotent reconciliation already covers.
public enum VGicItsReconcileScope: Equatable {
  /// MAPTI/MAPI installed or rewrote one translation, MOVI retargeted it,
  /// or DISCARD removed it.
  case key(device: UInt32, event: UInt32)
  /// MAPD installed, replaced or removed a device's translation table,
  /// invalidating every event translation the device previously had.
  case device(UInt32)
  /// MAPC mapped, retargeted or unmapped a collection. Every translation
  /// naming it gained or lost its redistributor target with the operation.
  case collection(UInt32)
  /// MOVALL moved every translation targeting the source processor.
  case retargeted(from: Int, to: Int)
}

/// One virtual ITS. Device tables are sized in powers of two, as ITT memory
/// is, and allocations are naturally aligned in the translation pool. Every
/// mutation first validates the complete input; command failure cannot remove
/// an old mapping or publish half of a new one. Translations themselves are
/// read from this coherent table rather than cached, but each slot's enable
/// and priority are the cached consequence of architectural guest-memory LPI
/// configuration bytes. INV/INVALL therefore require a redistributor-memory
/// synchronization environment; the environmentless executor fails those
/// commands closed rather than claiming a synchronization point it cannot
/// prove.
public struct VGicv3ITS {
  /// The GITS_TYPER shape matching this implementation's fixed logical
  /// tables: physical LPIs, eight-bit DeviceIDs and CollectionIDs, twelve-bit
  /// EventIDs, processor-number targets and an eight-byte implementation
  /// translation entry. The tables themselves remain kernel-owned, so the
  /// entry size is a memory-layout fact for the guest's allocation rather
  /// than a format this implementation reads.
  public static var implementedTyper: UInt64 {
    UInt64(1) | UInt64(7) << 4 | UInt64(11) << 8 | UInt64(7) << 13
      | UInt64(7) << 32 | UInt64(1) << 36
  }

  public let cpuCount: Int
  public let lpiLimit: UInt32
  private var devices: InlineArray<256, VGicItsDeviceEntry>
  private var collections: InlineArray<256, VGicItsCollectionEntry>
  private var slots: InlineArray<4096, VGicItsSlot>
  private var freeWords: InlineArray<64, UInt64>

  public init?(cpuCount: Int, lpiLimit: UInt32) {
    guard cpuCount > 0 && cpuCount <= 512, lpiLimit > 8192 else { return nil }
    self.cpuCount = cpuCount
    self.lpiLimit = lpiLimit
    devices = .init(repeating: VGicItsDeviceEntry())
    collections = .init(repeating: VGicItsCollectionEntry())
    slots = .init(repeating: VGicItsSlot())
    freeWords = .init(repeating: UInt64.max)
  }

  private func validLpi(_ id: UInt32) -> Bool { id >= 8192 && id < lpiLimit }
  private func validDevice(_ device: UInt32) -> Bool { device < UInt32(itsDeviceCount) }
  private func validCollection(_ collection: UInt32) -> Bool {
    collection < UInt32(itsCollectionCount)
  }

  /// A device-carrying first word carries the opcode in bits [7:0] and the
  /// DeviceID in bits [63:32]; every other low-half bit is RES0 in the
  /// architectural packet encoding.
  private func deviceWordIsExact(_ word: UInt64) -> Bool {
    word & 0x0000_0000_ffff_ff00 == 0
  }

  /// Commands that do not carry a DeviceID have no first-word operand beyond
  /// the opcode at all.
  private func controlWordIsExact(_ word: UInt64) -> Bool {
    word >> 8 == 0
  }

  /// This vITS exposes linear processor-number targets (GITS_TYPER.PTA=0):
  /// a target names the vCPU index in command bits [31:16]. Bits [51:32]
  /// are RES0 in that form. `lowHalf` is the collection field where one is
  /// architecturally present, and `validBit` the V bit where one is present.
  private func targetWordShapeIsExact(
    _ word: UInt64, lowHalf: Bool, validBit: Bool
  ) -> Bool {
    var allowed = UInt64(0xffff) << 16
    if lowHalf { allowed |= 0xffff }
    if validBit { allowed |= UInt64(1) << 63 }
    return word & ~allowed == 0
  }

  private func targetNumber(_ word: UInt64) -> Int? {
    let target = Int((word >> 16) & 0xffff)
    return target >= 0 && target < cpuCount ? target : nil
  }

  /// The operands of an INV packet after exact wire-shape validation. INV
  /// shares the device/event form of CLEAR and INT, but is decoded separately
  /// so cache-synchronization execution cannot accidentally accept one of
  /// those different commands as invalidation evidence.
  private func invCommandOperands(_ command: ItsCommand) -> (device: UInt32, event: UInt32)? {
    guard command[0] & 0xff == 0x0c, deviceWordIsExact(command[0]),
      command[1] >> 32 == 0, command[2] == 0, command[3] == 0
    else { return nil }
    return (UInt32(command[0] >> 32), UInt32(command[1] & 0xffff_ffff))
  }

  /// The collection operand of an INVALL packet after exact wire-shape
  /// validation. Whether that collection currently has a redistributor target
  /// is execution evidence, not packet shape, and is checked by the executor.
  private func invallCommandCollection(_ command: ItsCommand) -> UInt32? {
    guard command[0] & 0xff == 0x0d, controlWordIsExact(command[0]),
      command[1] == 0, command[2] >> 16 == 0, command[3] == 0
    else { return nil }
    return UInt32(command[2] & 0xffff)
  }

  private func bit(_ index: Int) -> UInt64 { UInt64(1) << UInt64(index % 64) }
  private func slotFree(_ index: Int) -> Bool {
    freeWords[index / 64] & bit(index) != 0
  }
  private mutating func markSlot(_ index: Int, free: Bool) {
    if free { freeWords[index / 64] |= bit(index) } else { freeWords[index / 64] &= ~bit(index) }
  }

  /// First-fit natural-aligned power-of-two allocation. The scan is bounded
  /// by the fixed 64-word pool bitmap; failure is definite and changes nothing.
  private mutating func allocate(entries: Int) -> UInt16? {
    var start = 0
    while start + entries <= itsTranslationCount {
      let misalignment = start % entries
      if misalignment != 0 {
        start += entries - misalignment
        continue
      }
      var index = start
      var fits = true
      while index < start + entries {
        if !slotFree(index) { fits = false; break }
        index += 1
      }
      if fits {
        index = start
        while index < start + entries {
          markSlot(index, free: false)
          index += 1
        }
        return UInt16(start)
      }
      start += entries
    }
    return nil
  }

  private mutating func release(base: Int, entries: Int) {
    var index = base
    while index < base + entries {
      markSlot(index, free: true)
      index += 1
    }
  }

  private mutating func destroyDeviceTranslations(_ entry: VGicItsDeviceEntry) {
    var index = Int(entry.base)
    while index < Int(entry.base) + Int(entry.entries) {
      slots[index] = VGicItsSlot()
      index += 1
    }
    release(base: Int(entry.base), entries: Int(entry.entries))
  }

  /// MAPD's logical effect. `eventBits` is the size of the event namespace
  /// (`1 << eventBits` events). The wire encoding stores eventBits - 1, so
  /// zero is not an architectural namespace width. Mapping an already mapped
  /// device is not an
  /// alias or a no-op: it invalidates the old translation state before the
  /// replacement is installed. If replacement allocation fails, the old
  /// mapping is not restored; that ordering is architectural invalidation,
  /// not a transactional database update.
  public mutating func mapDevice(_ device: UInt32, eventBits: UInt8) -> Bool {
    guard validDevice(device), eventBits >= 1, eventBits <= 12 else { return false }
    let old = devices[Int(device)]
    if old.valid { destroyDeviceTranslations(old) }
    let entries = 1 << Int(eventBits)
    guard let base = allocate(entries: entries) else {
      devices[Int(device)] = VGicItsDeviceEntry()
      return false
    }
    devices[Int(device)] = VGicItsDeviceEntry(valid: true, base: base, entries: UInt16(entries))
    return true
  }

  /// Unmap a device. Like MAPD replacement, this invalidates every
  /// translation in its ITT rather than refusing merely because edges exist.
  /// Unmapping a device that was already unmapped is architecturally
  /// complete: there is no second mapping to invalidate.
  public mutating func unmapDevice(_ device: UInt32) -> Bool {
    guard validDevice(device) else { return false }
    let entry = devices[Int(device)]
    if entry.valid { destroyDeviceTranslations(entry) }
    devices[Int(device)] = VGicItsDeviceEntry()
    return true
  }

  public func deviceIsMapped(_ device: UInt32) -> Bool {
    validDevice(device) && devices[Int(device)].valid
  }

  /// MAPC's logical effect. The kernel stores the resolved vCPU index, not a
  /// guest-spelled redistributor address. Retargeting a live collection is
  /// coherent immediately in this implementation.
  public mutating func mapCollection(_ collection: UInt32, cpu: Int) -> Bool {
    guard validCollection(collection), cpu >= 0 && cpu < cpuCount else { return false }
    collections[Int(collection)] = VGicItsCollectionEntry(valid: true, cpu: UInt16(cpu))
    // Mapping or retargeting a collection is newer routing evidence than a
    // preceding MOVALL for translations still naming that collection.
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].collection == UInt8(collection) {
        slots[index].cpu = UInt16(cpu)
      }
      index += 1
    }
    return true
  }

  /// Unmap a collection target. Translations naming the collection are not
  /// destroyed: the architectural collection number remains in their ITTEs
  /// and can be mapped again later. While unmapped they simply have no
  /// redistributor target, so posting cannot latch a stranded edge.
  public mutating func unmapCollection(_ collection: UInt32) -> Bool {
    guard validCollection(collection) else { return false }
    collections[Int(collection)] = VGicItsCollectionEntry()
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].collection == UInt8(collection) {
        slots[index].cpu = .max
      }
      index += 1
    }
    return true
  }

  public func collectionTarget(_ collection: UInt32) -> Int? {
    guard validCollection(collection), collections[Int(collection)].valid else { return nil }
    return Int(collections[Int(collection)].cpu)
  }

  private func slotIndex(device: UInt32, event: UInt32) -> Int? {
    guard validDevice(device), devices[Int(device)].valid else { return nil }
    let entry = devices[Int(device)]
    guard event < UInt32(entry.entries) else { return nil }
    return Int(entry.base) + Int(event)
  }

  private func intidInUse(_ intid: UInt32, except exceptIndex: Int? = nil) -> Bool {
    var index = 0
    while index < itsTranslationCount {
      if index != exceptIndex, slots[index].occupied, slots[index].intid == intid { return true }
      index += 1
    }
    return false
  }

  /// MAPI/MAPTI's common translation installation. A physical INTID carried
  /// by MAPTI must already be in the virtual LPI namespace accepted by this
  /// VM; assigning a physical or special PPI/SPI ID is refused rather than
  /// synthesized into software state. LPI INTIDs are one global namespace, so
  /// two device/event pairs may never publish the same virtual INTID.
  public mutating func mapInterrupt(
    device: UInt32, event: UInt32, collection: UInt32, intid: UInt32
  ) -> Bool {
    // MAPI/MAPTI name a collection even before that collection has a
    // redistributor target. The ITTE records the collection number; only
    // delivery requires a mapped target. This is why the command error space
    // has no MAPTI unmapped-collection error.
    guard validCollection(collection),
      validLpi(intid), let index = slotIndex(device: device, event: event),
      !slots[index].occupied, !intidInUse(intid)
    else { return false }
    let target = collections[Int(collection)]
    slots[index] = VGicItsSlot(
      occupied: true, enabled: false, pending: false, active: false,
      device: UInt16(device), event: event,
      collection: UInt8(collection), cpu: target.valid ? target.cpu : .max,
      intid: intid, priority: 0x80)
    return true
  }

  /// DISCARD: remove the translation and any pending edge it carried. The
  /// slot remains allocated to the device and can be reused immediately. An
  /// active interrupt cannot be discarded because its priority still owns the
  /// target CPU interface until end-of-interrupt.
  public mutating func discardInterrupt(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied,
      collections[Int(slots[index].collection)].valid,
      !slots[index].active
    else { return false }
    slots[index] = VGicItsSlot()
    return true
  }

  /// CLEAR drops a latched edge without dropping the translation.
  public mutating func clearInterrupt(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied,
      collections[Int(slots[index].collection)].valid
    else {
      return false
    }
    slots[index].pending = false
    return true
  }

  public mutating func setInterruptEnabled(device: UInt32, event: UInt32, _ value: Bool) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return false
    }
    slots[index].enabled = value
    return true
  }

  public mutating func setInterruptPriority(device: UInt32, event: UInt32, priority: UInt8)
    -> Bool
  {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return false
    }
    slots[index].priority = priority
    return true
  }

  /// Apply one already proven architectural configuration byte to one
  /// occupied translation. Both stores are simple field writes once the slot
  /// has been proven, so the pair is atomic to every observer serialized by
  /// the interrupt-controller lock: no ordering exists in which a proven
  /// priority is visible with a stale enable or the reverse.
  private mutating func applyConfiguration(
    device: UInt32, event: UInt32, enabled: Bool, priority: UInt8
  ) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return false
    }
    slots[index].enabled = enabled
    slots[index].priority = priority
    return true
  }

  /// MOVI's atomic logical effect. The command retargets the existing ITTE
  /// to another mapped collection; it carries no replacement INTID, so the
  /// virtual interrupt number necessarily moves unchanged with pending
  /// state. An active interrupt is refused because the CPU-interface
  /// acknowledge / end-of-interrupt pair belongs to the INTID that was
  /// presented.
  public mutating func moveInterrupt(device: UInt32, event: UInt32, collection: UInt32) -> Bool {
    guard validCollection(collection), collections[Int(collection)].valid,
      let index = slotIndex(device: device, event: event), slots[index].occupied,
      collections[Int(slots[index].collection)].valid,
      !slots[index].active
    else { return false }
    slots[index].collection = UInt8(collection)
    slots[index].cpu = collections[Int(collection)].cpu
    return true
  }

  public func translation(device: UInt32, event: UInt32) -> VGicItsTranslation? {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return nil
    }
    let slot = slots[index]
    guard slot.cpu != .max else { return nil }
    return VGicItsTranslation(
      device: device, event: event, collection: UInt32(slot.collection), intid: slot.intid,
      cpu: Int(slot.cpu), priority: slot.priority)
  }

  /// Visit every occupied translation currently targeting `cpu`, in pool
  /// order. This is the enumeration primitive cache-synchronization passes
  /// need; it exposes copies rather than references, so visitors cannot
  /// mutate translation state behind the validation boundary. Because the
  /// pool is fixed, the pass is bounded independently of guest history.
  public func forEachTranslation(cpu: Int, _ body: (VGicItsTranslation) -> Void) {
    guard cpu >= 0 && cpu < cpuCount else { return }
    var index = 0
    while index < itsTranslationCount {
      let slot = slots[index]
      if slot.occupied, slot.cpu != .max, Int(slot.cpu) == cpu {
        body(
          VGicItsTranslation(
            device: UInt32(slot.device), event: slot.event,
            collection: UInt32(slot.collection), intid: slot.intid, cpu: cpu,
            priority: slot.priority))
      }
      index += 1
    }
  }

  /// Apply one exact cache-synchronization update to the translation of
  /// `intid` currently targeting `cpu`. Because the virtual LPI namespace is
  /// unique across the whole ITS, at most one occupied slot can match. The
  /// closure is evaluated only after that slot has been found; when no such
  /// translation exists there is no cached copy to invalidate and the update
  /// is already complete. A nil closure result is evidence failure: the slot
  /// keeps its previous exact enable and priority and false is reported.
  ///
  /// This is the selective operation a redistributor's single-LPI
  /// invalidation needs. It is deliberately separate from the device/event
  /// ITS INV path: redistributor invalidation names only an INTID and is a
  /// completed invalidation even when the interrupt is not currently
  /// translated, while an ITS command's device/event operands must exist.
  public mutating func updateConfiguration(
    cpu: Int, intid: UInt32,
    _ configuration: (UInt32) -> (enabled: Bool, priority: UInt8)?
  ) -> Bool {
    // An architectural LPI identifier outside this machine's implemented
    // limit cannot name a cached translation. It is therefore already a
    // completed no-op invalidation, whereas an identifier below the LPI
    // base is malformed and non-LPI configuration does not exist at all.
    guard cpu >= 0 && cpu < cpuCount, intid >= 8192, intid <= 0x00ff_ffff else {
      return false
    }
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].cpu != .max, Int(slots[index].cpu) == cpu,
        slots[index].intid == intid
      {
        guard let newer = configuration(intid) else { return false }
        slots[index].enabled = newer.enabled
        slots[index].priority = newer.priority
        return true
      }
      index += 1
    }
    return true
  }

  /// Invoke `body` for the INTID of every translation currently targeting
  /// `cpu`, in the same fixed translation-pool order as the mutating
  /// synchronization pass, without changing any cached state. False from
  /// `body` stops the pass and is the result. This read-only evidence pass
  /// exists for operations whose hardware half must complete only after every
  /// newer configuration byte has been published: they cannot use the
  /// committing pass as their first proof pass.
  public func forEachConfigurationTarget(cpu: Int, _ body: (UInt32) -> Bool) -> Bool {
    guard cpu >= 0 && cpu < cpuCount else { return false }
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].cpu != .max, Int(slots[index].cpu) == cpu,
        !body(slots[index].intid)
      {
        return false
      }
      index += 1
    }
    return true
  }

  /// Apply one exact cache-synchronization pass over every translation
  /// currently targeting `cpu`. The closure proves the newer configuration
  /// of one interrupt identifier — in the virtual composition, by reading
  /// the architectural LPI configuration byte of guest memory — or returns
  /// nil when that proof impossible. A nil stops the pass at that interrupt
  /// and reports failure: translations already synchronized keep their
  /// proven newer values, the interrupt whose evidence failed keeps its
  /// previous exact state, and no later translation is examined, so the
  /// caller never mistakes a partial pass for a completed invalidation.
  ///
  /// This iteration lives inside the type because applying proven values
  /// while visiting requires exclusive access to the slots throughout;
  /// performing both through the public enumeration closure would overlap
  /// the read access of the enumeration with the write access of every
  /// application.
  public mutating func updateConfigurations(
    cpu: Int, _ configuration: (UInt32) -> (enabled: Bool, priority: UInt8)?
  ) -> Bool {
    guard cpu >= 0 && cpu < cpuCount else { return false }
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].cpu != .max, Int(slots[index].cpu) == cpu {
        guard let newer = configuration(slots[index].intid) else { return false }
        slots[index].enabled = newer.enabled
        slots[index].priority = newer.priority
      }
      index += 1
    }
    return true
  }

  /// Apply the INVALL cache-synchronization pass of one architectural
  /// collection. The collection number remains the interrupt's architectural
  /// ownership even when MOVALL changed its effective redistributor target,
  /// so the pass cannot be approximated as every interrupt currently on that
  /// redistributor: doing so would examine foreign collections while leaving
  /// moved members of this collection stale. The closure receives both the
  /// virtual INTID and the exact current redistributor index because each
  /// redistributor can bind different configuration-table memory.
  ///
  /// A nil closure result stops at the first unproven byte and reports
  /// failure. Earlier proven updates remain exactly as synchronized, the
  /// failing interrupt retains its previous cached byte consequence, and no
  /// later slot is examined, so success is the only evidence of a completed
  /// architectural invalidation pass.
  public mutating func updateConfigurations(
    collection: UInt32,
    _ configuration: (UInt32, Int) -> (enabled: Bool, priority: UInt8)?
  ) -> Bool {
    guard validCollection(collection), collections[Int(collection)].valid else { return false }
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].collection == UInt8(collection),
        slots[index].cpu != .max
      {
        guard let newer = configuration(slots[index].intid, Int(slots[index].cpu)) else {
          return false
        }
        slots[index].enabled = newer.enabled
        slots[index].priority = newer.priority
      }
      index += 1
    }
    return true
  }

  /// A device MSI/MSI-X edge. Unknown or discarded translations cannot latch
  /// state and therefore cannot become visible later.
  public mutating func postInterrupt(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return false
    }
    // A translation whose collection has no redistributor target is not a
    // delivered pending edge. It becomes deliverable only if a later MAPC
    // gives that collection a target; a device edge arriving before then is
    // blocked rather than latched into unreachable state.
    guard slots[index].cpu != .max else { return false }
    slots[index].pending = true
    return true
  }

  /// Translation-operand validation for INV. This predicate is only the
  /// kernel-owned translation half of the command: it does not prove or apply
  /// the architectural guest-memory configuration byte. Full command execution
  /// uses `execute(command:lpiConfiguration:)`; this predicate remains for
  /// table-management code that needs to know whether the device/event pair
  /// names a translation slot.
  public func invalidateInterrupt(device: UInt32, event: UInt32) -> Bool {
    slotIndex(device: device, event: event) != nil
  }

  /// True when a live translation slot exists for the pair, regardless of
  /// whether its collection currently has a redistributor target. Physical
  /// edge delivery needs this target-independent fact: a blocked edge of an
  /// existing translation and a spurious edge naming no translation at all
  /// are different machine evidence even though neither latches.
  public func translationExists(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event) else { return false }
    return slots[index].occupied
  }

  public func invalidateDevice(_ device: UInt32) -> Bool {
    validDevice(device) && devices[Int(device)].valid
  }

  public func invalidateAll() -> Bool { true }

  /// Highest-priority pending enabled LPI for one target. The fixed pool cap
  /// makes this scan independent of guest history; priority order is numerically
  /// lower first, with INTID order breaking ties deterministically.
  public func highestPending(
    cpu: Int, priorityMask: UInt8, runningPriority: UInt8
  ) -> VGicItsTranslation? {
    guard cpu >= 0 && cpu < cpuCount else { return nil }
    var best: VGicItsTranslation?
    var index = 0
    while index < itsTranslationCount {
      let slot = slots[index]
      if slot.occupied, slot.pending, slot.enabled,
        slot.cpu != .max, Int(slot.cpu) == cpu,
        slot.priority < priorityMask, slot.priority < runningPriority
      {
        let candidate = VGicItsTranslation(
          device: UInt32(slot.device), event: slot.event,
          collection: UInt32(slot.collection), intid: slot.intid, cpu: cpu,
          priority: slot.priority)
        if best == nil || candidate.priority < best!.priority
          || (candidate.priority == best!.priority && candidate.intid < best!.intid)
        {
          best = candidate
        }
      }
      index += 1
    }
    return best
  }

  private func acknowledgementIndex(of translation: VGicItsTranslation) -> Int? {
    guard let index = slotIndex(device: translation.device, event: translation.event),
      slots[index].occupied, slots[index].pending,
      slots[index].collection == UInt8(translation.collection),
      slots[index].intid == translation.intid,
      slots[index].priority == translation.priority,
      slots[index].cpu != .max, Int(slots[index].cpu) == translation.cpu
    else { return nil }
    return index
  }

  public func canAcknowledge(_ translation: VGicItsTranslation) -> Bool {
    acknowledgementIndex(of: translation) != nil
  }

  /// Acknowledge an exact pending edge. Requiring the complete tuple prevents
  /// a stale CPU-interface read from consuming a newer reuse of the same slot.
  /// Acknowledgement makes the edge active; end-of-interrupt releases it.
  public mutating func acknowledge(_ translation: VGicItsTranslation) -> Bool {
    guard let index = acknowledgementIndex(of: translation) else { return false }
    slots[index].pending = false
    slots[index].active = true
    slots[index].activePriority = slots[index].priority
    return true
  }

  /// End the unique active LPI with this INTID on this CPU. Since duplicate
  /// INTIDs are rejected at mapping time, no device or event tuple is needed
  /// for ownership and a stale tuple cannot end another interrupt.
  public mutating func endOfInterrupt(cpu: Int, intid: UInt32) -> Bool {
    guard cpu >= 0 && cpu < cpuCount, validLpi(intid) else { return false }
    var index = 0
    while index < itsTranslationCount {
      let slot = slots[index]
      if slot.occupied, slot.active, slot.intid == intid,
        slot.cpu != .max, Int(slot.cpu) == cpu
      {
        slots[index].active = false
        return true
      }
      index += 1
    }
    return false
  }

  /// MOVALL's logical effect: move the effective redistributor target of
  /// every translation currently targeting `source` to `destination` without
  /// rewriting any collection mapping. The distinction matters when a later
  /// MAPC retargets a collection: that newer collection operation again
  /// determines the targets of translations naming it, while the collection
  /// identifiers observed by the guest never move merely because MOVALL did.
  public mutating func moveAllInterrupts(from source: Int, to destination: Int) -> Bool {
    guard source >= 0 && source < cpuCount, destination >= 0 && destination < cpuCount
    else { return false }
    if source == destination { return true }
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied, slots[index].cpu != .max, Int(slots[index].cpu) == source {
        slots[index].cpu = UInt16(destination)
      }
      index += 1
    }
    return true
  }

  /// Execute one architectural 32-byte ITS command packet synchronously.
  /// The packet is the little-endian command-queue wire encoding; because
  /// the translation state is kernel-owned and every operation here is
  /// atomic, execution has no asynchronous command cache or partial-commit
  /// state. False is the virtual command-error outcome: operands naming no
  /// representable device, event, collection or target fail before mutation,
  /// reserved/unknown opcodes are not interpreted as other commands, and the
  /// implementation never silently drops a command it did not execute.
  ///
  /// This environmentless form executes only commands whose effects are
  /// wholly kernel-owned. INV and INVALL fail closed here: their architectural
  /// effect depends on guest memory this form cannot read, so reporting
  /// success would manufacture a synchronization point. Use the overload
  /// carrying `VGicv3LpiConfigurationEnvironment` for production command
  /// execution.
  public mutating func execute(command: ItsCommand) -> Bool {
    let opcode = command[0] & 0xff
    let device = UInt32(command[0] >> 32)
    let event = UInt32(command[1] & 0xffff_ffff)
    let physical = UInt32(command[1] >> 32)
    let collection = UInt32(command[2] & 0xffff)
    let validBit = UInt64(1) << 63
    let valid = command[2] & validBit != 0

    switch opcode {
    case 0x08:  // MAPD
      // Word one carries eventID-bits - 1 in bits [4:0]. Word two carries
      // the 256-byte-aligned ITT address identity-positioned in bits
      // [51:8]; this vITS owns authoritative translations rather than
      // reading that memory, but the wire shape is still exact.
      let ittMask = UInt64(0x000f_ffff_ffff_ff00)
      guard deviceWordIsExact(command[0]), command[1] & ~UInt64(0x1f) == 0,
        command[2] & ~(ittMask | validBit) == 0, command[3] == 0
      else { return false }
      if valid {
        let eventBits = UInt8(command[1] & 0x1f) + 1
        return mapDevice(device, eventBits: eventBits)
      }
      return unmapDevice(device)
    case 0x09:  // MAPC
      guard controlWordIsExact(command[0]), command[1] == 0, command[3] == 0,
        targetWordShapeIsExact(command[2], lowHalf: true, validBit: true)
      else { return false }
      if valid {
        guard let target = targetNumber(command[2]) else { return false }
        return mapCollection(collection, cpu: target)
      }
      return unmapCollection(collection)
    case 0x0a:  // MAPTI
      guard deviceWordIsExact(command[0]), command[2] >> 16 == 0, command[3] == 0
      else { return false }
      return mapInterrupt(device: device, event: event, collection: collection, intid: physical)
    case 0x0b:  // MAPI: the virtual INTID is the event number.
      guard deviceWordIsExact(command[0]), command[1] >> 32 == 0,
        command[2] >> 16 == 0, command[3] == 0
      else { return false }
      return mapInterrupt(device: device, event: event, collection: collection, intid: event)
    case 0x01:  // MOVI
      guard deviceWordIsExact(command[0]), command[1] >> 32 == 0,
        command[2] >> 16 == 0, command[3] == 0
      else { return false }
      return moveInterrupt(device: device, event: event, collection: collection)
    case 0x0f, 0x04, 0x03:  // DISCARD, CLEAR, INT
      guard deviceWordIsExact(command[0]), command[1] >> 32 == 0,
        command[2] == 0, command[3] == 0
      else { return false }
      switch opcode {
      case 0x0f: return discardInterrupt(device: device, event: event)
      case 0x04: return clearInterrupt(device: device, event: event)
      default: return postInterrupt(device: device, event: event)
      }
    case 0x0c:  // INV requires guest-memory synchronization evidence.
      return false
    case 0x0e:  // MOVALL: source in word two, destination in word three.
      // This virtual implementation uses linear processor-number targets.
      // The processor-number MOVALL form is outside the architecture's
      // guaranteed contract, but its input is undefined rather than a
      // different command; handling it with the same exact logical movement
      // keeps virtual CPU hot-unplug deterministic without claiming that a
      // physical PTA=0 ITS must accept it.
      guard controlWordIsExact(command[0]), command[1] == 0,
        targetWordShapeIsExact(command[2], lowHalf: false, validBit: false),
        targetWordShapeIsExact(command[3], lowHalf: false, validBit: false),
        let source = targetNumber(command[2]), let destination = targetNumber(command[3])
      else { return false }
      return moveAllInterrupts(from: source, to: destination)
    case 0x0d:  // INVALL requires guest-memory synchronization evidence.
      return false
    case 0x05:  // SYNC: synchronous translation state is always complete.
      guard controlWordIsExact(command[0]), command[1] == 0, command[3] == 0,
        targetWordShapeIsExact(command[2], lowHalf: false, validBit: false),
        targetNumber(command[2]) != nil
      else { return false }
      return true
    default:
      return false
    }
  }

  /// Execute one architectural command with the redistributor configuration
  /// memory needed by INV and INVALL. Every other command has exactly the
  /// kernel-owned behavior of `execute(command:)`. INV synchronizes the one
  /// translation named by the packet through the configuration table of its
  /// current target redistributor. INVALL synchronizes every translation
  /// architecturally owned by its collection, including one MOVALL moved to
  /// another redistributor, and never foreign collections that merely happen
  /// to target the same CPU.
  ///
  /// A configuration byte that cannot be proved is a command-execution
  /// failure. No default enable, priority or wider-table fallback is
  /// invented; because INV/INVALL mutate no translation routing state,
  /// failure before the first byte application leaves the interrupt exactly
  /// as it was, while a later INVALL failure leaves only earlier proven bytes
  /// synchronized and never claims completion.
  public mutating func execute<Configuration: VGicv3LpiConfigurationEnvironment>(
    command: ItsCommand, lpiConfiguration: inout Configuration
  ) -> Bool {
    switch command[0] & 0xff {
    case 0x0c:  // INV
      guard let operands = invCommandOperands(command),
        let translation = translation(device: operands.device, event: operands.event),
        let newer = lpiConfiguration.configurationByte(
          cpu: translation.cpu, intid: translation.intid)
      else { return false }
      return applyConfiguration(
        device: operands.device, event: operands.event,
        enabled: newer.enabled, priority: newer.priority)
    case 0x0d:  // INVALL
      guard let collection = invallCommandCollection(command),
        collectionTarget(collection) != nil
      else { return false }
      return updateConfigurations(collection: collection) { intid, cpu in
        guard let newer = lpiConfiguration.configurationByte(cpu: cpu, intid: intid) else {
          return nil
        }
        return (newer.enabled, newer.priority)
      }
    default:
      return execute(command: command)
    }
  }

  /// Execute one architectural command with both guest-memory configuration
  /// evidence and the machine's direct-injection cache boundary. The closure
  /// is invoked only after the newer byte has been proven and before the
  /// virtual cache slot that byte will update is committed. It returns true
  /// when no additional hardware cache exists for `(cpu, intid)` or when that
  /// cache's invalidation is complete; false makes the command fail without
  /// committing the slot currently being synchronized. In INVALL the same
  /// partial-synchronization evidence rules as the environment-only executor
  /// apply to translations already committed before a later failure.
  ///
  /// This hook is deliberately scalar and hardware-neutral. It receives the
  /// exact configuration evidence already proven from guest memory so the
  /// caller can publish its physical-table encoding into the vPE table before
  /// any hardware invalidation; rereading or reconstructing it behind the
  /// synchronization boundary would not be the same evidence. The caller
  /// knows which virtual interrupt routes are direct-injected and whether a
  /// route needs that publication and a redistributor invalidate or no
  /// hardware operation at all. Non-INV/INVALL commands have no LPI
  /// configuration-cache effect and execute exactly as the environment-only form without consulting the
  /// hook.
  public mutating func execute<Configuration: VGicv3LpiConfigurationEnvironment>(
    command: ItsCommand, lpiConfiguration: inout Configuration,
    invalidateDirect: (Int, UInt32, VGicv3LpiConfigurationByte) -> Bool
  ) -> Bool {
    switch command[0] & 0xff {
    case 0x0c:  // INV
      guard let operands = invCommandOperands(command),
        let translation = translation(device: operands.device, event: operands.event),
        let newer = lpiConfiguration.configurationByte(
          cpu: translation.cpu, intid: translation.intid),
        invalidateDirect(translation.cpu, translation.intid, newer)
      else { return false }
      return applyConfiguration(
        device: operands.device, event: operands.event,
        enabled: newer.enabled, priority: newer.priority)
    case 0x0d:  // INVALL
      guard let collection = invallCommandCollection(command),
        collectionTarget(collection) != nil
      else { return false }
      return updateConfigurations(collection: collection) { intid, cpu in
        guard let newer = lpiConfiguration.configurationByte(cpu: cpu, intid: intid),
          invalidateDirect(cpu, intid, newer)
        else { return nil }
        return (newer.enabled, newer.priority)
      }
    default:
      return execute(command: command, lpiConfiguration: &lpiConfiguration)
    }
  }


  /// The routing scope a successfully executed command changed, purely from
  /// its wire operands. This classification is valid only after execution
  /// success: a command the executor refused changed nothing regardless of
  /// what its operands claim, and a shape-invalid command never executes.
  /// Operand validity evidence deliberately stays in the executor rather
  /// than being duplicated here.
  public static func reconcileScope(of command: ItsCommand) -> VGicItsReconcileScope? {
    let device = UInt32(command[0] >> 32)
    let event = UInt32(command[1] & 0xffff_ffff)
    switch command[0] & 0xff {
    case 0x08: return .device(device)
    case 0x09: return .collection(UInt32(command[2] & 0xffff))
    case 0x0a, 0x0b, 0x01, 0x0f: return .key(device: device, event: event)
    case 0x0e:
      return .retargeted(
        from: Int((command[2] >> 16) & 0xffff), to: Int((command[3] >> 16) & 0xffff))
    default: return nil
    }
  }

  /// Numerically highest priority (lowest value) among this CPU's active

  /// LPIs, or 0xff when none exists. The fixed translation-pool bound keeps
  /// the scan independent of guest history.
  public func activePriority(cpu: Int) -> UInt8 {
    guard cpu >= 0 && cpu < cpuCount else { return 0xff }
    var best: UInt8 = 0xff
    var index = 0
    while index < itsTranslationCount {
      let slot = slots[index]
      if slot.occupied, slot.active,
        slot.cpu != .max, Int(slot.cpu) == cpu,
        slot.activePriority < best
      {
        best = slot.activePriority
      }
      index += 1
    }
    return best
  }
}
