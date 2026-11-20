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
  var intid: UInt32 = 0
  var priority: UInt8 = 0x80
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

/// One virtual ITS. Device tables are sized in powers of two, as ITT memory
/// is, and allocations are naturally aligned in the translation pool. Every
/// mutation first validates the complete input; command failure cannot remove
/// an old mapping or publish half of a new one. Because translations are read
/// from this coherent table rather than cached, INV/INVALL do not mutate
/// state; they still validate their operands.
public struct VGicv3ITS {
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

  /// MAPD's logical effect. `eventBits` is the size of the event namespace
  /// (`1 << eventBits` events). Devices cannot be remapped while valid; a
  /// driver must explicitly unmap after discarding every event.
  public mutating func mapDevice(_ device: UInt32, eventBits: UInt8) -> Bool {
    guard validDevice(device), eventBits <= 12, !devices[Int(device)].valid else { return false }
    let entries = 1 << Int(eventBits)
    guard let base = allocate(entries: entries) else { return false }
    devices[Int(device)] = VGicItsDeviceEntry(valid: true, base: base, entries: UInt16(entries))
    return true
  }

  public mutating func unmapDevice(_ device: UInt32) -> Bool {
    guard validDevice(device) else { return false }
    let entry = devices[Int(device)]
    guard entry.valid else { return false }
    var index = Int(entry.base)
    while index < Int(entry.base) + Int(entry.entries) {
      if slots[index].occupied { return false }
      index += 1
    }
    release(base: Int(entry.base), entries: Int(entry.entries))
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
    return true
  }

  public mutating func unmapCollection(_ collection: UInt32) -> Bool {
    guard validCollection(collection), collections[Int(collection)].valid else { return false }
    var index = 0
    while index < itsTranslationCount {
      if slots[index].occupied && slots[index].collection == UInt8(collection) { return false }
      index += 1
    }
    collections[Int(collection)] = VGicItsCollectionEntry()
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
    guard validCollection(collection), collections[Int(collection)].valid,
      validLpi(intid), let index = slotIndex(device: device, event: event),
      !slots[index].occupied, !intidInUse(intid)
    else { return false }
    slots[index] = VGicItsSlot(
      occupied: true, enabled: false, pending: false, active: false,
      device: UInt16(device), event: event,
      collection: UInt8(collection), intid: intid, priority: 0x80)
    return true
  }

  /// DISCARD: remove the translation and any pending edge it carried. The
  /// slot remains allocated to the device and can be reused immediately. An
  /// active interrupt cannot be discarded because its priority still owns the
  /// target CPU interface until end-of-interrupt.
  public mutating func discardInterrupt(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied,
      !slots[index].active
    else { return false }
    slots[index] = VGicItsSlot()
    return true
  }

  /// CLEAR drops a latched edge without dropping the translation.
  public mutating func clearInterrupt(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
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

  /// MOVI's atomic logical effect. Validation covers both endpoints before
  /// either visible field changes. Pending edges move with the translation;
  /// an active interrupt is refused because the CPU-interface acknowledge /
  /// end-of-interrupt pair belongs to the INTID that was presented.
  public mutating func moveInterrupt(
    device: UInt32, event: UInt32, collection: UInt32, intid: UInt32
  ) -> Bool {
    guard validCollection(collection), collections[Int(collection)].valid, validLpi(intid),
      let index = slotIndex(device: device, event: event), slots[index].occupied,
      !slots[index].active, !intidInUse(intid, except: index)
    else { return false }
    slots[index].collection = UInt8(collection)
    slots[index].intid = intid
    return true
  }

  public func translation(device: UInt32, event: UInt32) -> VGicItsTranslation? {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return nil
    }
    let slot = slots[index]
    let collection = collections[Int(slot.collection)]
    return VGicItsTranslation(
      device: device, event: event, collection: UInt32(slot.collection), intid: slot.intid,
      cpu: Int(collection.cpu), priority: slot.priority)
  }

  /// A device MSI/MSI-X edge. Unknown or discarded translations cannot latch
  /// state and therefore cannot become visible later.
  public mutating func postInterrupt(device: UInt32, event: UInt32) -> Bool {
    guard let index = slotIndex(device: device, event: event), slots[index].occupied else {
      return false
    }
    slots[index].pending = true
    return true
  }

  /// INV/INVALL validation. This implementation never caches guest translation
  /// memory, so there is no stale copy to invalidate; returning true records
  /// that the required synchronization point has been observed.
  public func invalidateInterrupt(device: UInt32, event: UInt32) -> Bool {
    slotIndex(device: device, event: event) != nil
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
        collections[Int(slot.collection)].valid,
        Int(collections[Int(slot.collection)].cpu) == cpu,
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
      collectionTarget(translation.collection) == translation.cpu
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
        collections[Int(slot.collection)].valid,
        Int(collections[Int(slot.collection)].cpu) == cpu
      {
        slots[index].active = false
        return true
      }
      index += 1
    }
    return false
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
        collections[Int(slot.collection)].valid,
        Int(collections[Int(slot.collection)].cpu) == cpu,
        slot.priority < best
      {
        best = slot.priority
      }
      index += 1
    }
    return best
  }
}
