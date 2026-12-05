import TarwinNet
import TarwinPower

/// Answers `WakeSourceRegistry.matchPacket` for the device named in the
/// first argument. The binding set supplies that device itself, so a
/// composition cannot accidentally attach one device's tap with a match
/// closure that reads another device's pattern chain.
public typealias PacketWakeDeviceMatch =
  (_ device: UInt64, _ sleep: UInt64, _ count: Int, _ byteAt: (Int) -> UInt8) -> WakeEvent?

/// One fixed slot of a kernel-matched packet-wake device table. The caller
/// allocates and default-initializes these slots with the rest of the device
/// composition; the table fills them as devices are added.
public struct PacketWakeBindingSlot {
  fileprivate var device: UInt64 = 0
  fileprivate var next: Int = -1
  fileprivate var worker: NetWorker?
  fileprivate var watch: UnsafeMutablePointer<PacketWakeWatch>?
  fileprivate var binding: UnsafeMutablePointer<PacketWakeDeviceBinding>?
  public init() {}
}

/// The fixed per-device dispatch table behind a sleep path's network-pattern
/// wake operations. `WakeSourceRegistry` arms and disarms every registration;
/// each kernel-matched device has one worker tap, one watch and one
/// noncopyable `PacketWakeDeviceBinding`. This table finds that device state
/// through an intrusive hash chain and invokes the binding, so a composition
/// does not scan every interface or duplicate the sharing rules in each
/// arm/disarm callback.
///
/// The table is caller-serialized: its sleep operations are made from the
/// registry's serialized arm and disarm callbacks, and device insertion or
/// removal is a composition-time operation ordered with them. Lookup follows
/// only the device's hash chain, not unrelated interfaces or empty capacity.
/// Device zero is not representable; wake timers may use device zero, but a
/// network-pattern registration names a real device.
public struct PacketWakeBindingSet: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<PacketWakeBindingSlot>
  private let buckets: UnsafeMutableBufferPointer<Int>
  private let gate: UnsafePointer<WakeGate>
  private var freeHead: Int = -1
  public private(set) var count: Int = 0
  public var limit: Int { slots.count }

  /// `slots` and `buckets` are caller-pinned fixed storage. The slots are
  /// default-initialized `PacketWakeBindingSlot` values and the buckets are
  /// initialized to -1; the bucket count is a power of two. `gate` is the
  /// pinned wake gate of the sleep controller whose tokens are armed here.
  // Invariant: the caller keeps the storage and gate alive and pinned for
  // the life of the table, and serializes every use as documented above.
  public init?(
    slots: UnsafeMutableBufferPointer<PacketWakeBindingSlot>,
    buckets: UnsafeMutableBufferPointer<Int>,
    gate: UnsafePointer<WakeGate>
  ) {
    guard buckets.count > 0, buckets.count & (buckets.count - 1) == 0 else { return nil }
    for index in 0..<buckets.count where buckets[index] != -1 { return nil }
    for index in 0..<slots.count {
      guard slots[index].device == 0, slots[index].next == -1,
        slots[index].worker == nil, slots[index].watch == nil, slots[index].binding == nil
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].next = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.buckets = buckets
    self.gate = gate
  }

  /// Device identifiers are often consecutive or aligned addresses, so the
  /// bucket comes from the high bits of a multiplicative hash.
  private func bucket(_ device: UInt64) -> Int {
    let mixed = device &* 0x9e37_79b9_7f4a_7c15
    return Int((mixed >> 32) & UInt64(buckets.count - 1))
  }

  private func find(_ device: UInt64) -> Int? {
    var slot = buckets[bucket(device)]
    var visited = 0
    while slot >= 0 {
      guard slots.indices.contains(slot), visited <= count else { return nil }
      visited += 1
      if slots[slot].device == device { return slot }
      slot = slots[slot].next
    }
    return nil
  }

  /// Whether device state for `device` is pinned in this table.
  public func hasDevice(_ device: UInt64) -> Bool {
    find(device) != nil
  }

  /// Whether `source` is a network pattern this table can arm or disarm.
  /// A composition routes other sources to their board operations; in
  /// particular a network device that matches in hardware is not added to
  /// this table and keeps its hardware arming path.
  public func handles(_ source: WakeSource) -> Bool {
    source.kind == .networkPattern && hasDevice(source.device)
  }

  /// Add one kernel-matched device at composition time. `watch` and
  /// `binding` are pinned beside the worker for the life of the table.
  /// False, changing nothing, for device zero, a duplicate or a full table.
  @discardableResult
  public mutating func addDevice(
    _ device: UInt64, worker: NetWorker,
    watch: UnsafeMutablePointer<PacketWakeWatch>,
    binding: UnsafeMutablePointer<PacketWakeDeviceBinding>
  ) -> Bool {
    guard device != 0, freeHead >= 0, find(device) == nil else { return false }
    let slot = freeHead
    freeHead = slots[slot].next
    slots[slot].device = device
    slots[slot].worker = worker
    slots[slot].watch = watch
    slots[slot].binding = binding
    let chain = bucket(device)
    slots[slot].next = buckets[chain]
    buckets[chain] = slot
    count += 1
    return true
  }

  /// Remove one device whose binding has nothing armed. False, changing
  /// nothing, when the device is absent or a sleep still needs its tap;
  /// removing then would lose the resume path's exact disarm accounting.
  @discardableResult
  public mutating func removeDevice(_ device: UInt64) -> Bool {
    guard let slot = find(device),
      let binding = slots[slot].binding,
      binding.pointee.armedPatternCount == 0,
      binding.pointee.attachedSleep == 0
    else { return false }

    let chain = bucket(device)
    var current = buckets[chain]
    var previous = -1
    while current >= 0, current != slot {
      previous = current
      current = slots[current].next
    }
    guard current == slot else { return false }
    if previous >= 0 {
      slots[previous].next = slots[slot].next
    } else {
      buckets[chain] = slots[slot].next
    }

    slots[slot].device = 0
    slots[slot].worker = nil
    slots[slot].watch = nil
    slots[slot].binding = nil
    slots[slot].next = freeHead
    freeHead = slot
    count -= 1
    return true
  }

  /// Arm `source` for `token` through its device's binding. The first armed
  /// pattern of that device attaches the worker tap and opens the watch;
  /// later patterns share both. `kick` and `woke` have the same meaning as
  /// in `NetWorker.beginPacketWake`. `match` receives the device from this
  /// table and must answer `WakeSourceRegistry.matchPacket` for that device
  /// under the registry's lock when a packet arrives after arming.
  ///
  /// False, changing nothing, when the source is not a network pattern,
  /// its device is not in the table, or the binding or worker refuses. A
  /// composition should use `handles` first when another platform operation
  /// may own the source; this false answer is then not a failure of that
  /// operation.
  @discardableResult
  public func arm(
    _ source: WakeSource, token: UInt64,
    kick: @escaping () -> Void,
    match: @escaping PacketWakeDeviceMatch,
    woke: ((WakeEvent) -> Void)? = nil
  ) -> Bool {
    guard source.kind == .networkPattern, let slot = find(source.device),
      let worker = slots[slot].worker, let watch = slots[slot].watch,
      let binding = slots[slot].binding
    else { return false }
    let device = source.device
    return binding.pointee.arm(
      source, device: device, token: token, worker: worker,
      watch: UnsafePointer(watch), gate: gate,
      kick: kick,
      match: { sleep, count, byteAt in
        match(device, sleep, count, byteAt)
      },
      woke: woke)
  }

  /// Disarm `source` for `token` through its device's binding. The worker
  /// tap and watch close only with the device's last armed pattern of the
  /// sleep. False, changing nothing, when the source or device is not one
  /// this table armed or the worker refuses to untap.
  @discardableResult
  public func disarm(_ source: WakeSource, token: UInt64) -> Bool {
    guard source.kind == .networkPattern, let slot = find(source.device),
      let worker = slots[slot].worker, let watch = slots[slot].watch,
      let binding = slots[slot].binding
    else { return false }
    return binding.pointee.disarm(
      source, device: source.device, token: token, worker: worker,
      watch: UnsafePointer(watch))
  }

  /// Arm one admitted sleep in `registry`, routing every source this table
  /// handles through its device's binding and every other source to the
  /// board's operation. The board operation owns interrupts, wake timers,
  /// hardware-matching network devices and any network pattern whose device
  /// is not in this table; it answers false when it cannot arm that source.
  /// A refusal is rolled back by the registry in reverse order with the same
  /// routing, so one device's shared tap is never removed while another of
  /// its armed patterns still depends on it.
  ///
  /// `scratch` is the registry's pinned rollback storage, with at least its
  /// live registration count. `kick`, `match` and `woke` are retained by a
  /// worker tap for the length of the sleep and have the synchronization
  /// contract of `arm`: `match` must answer `registry.matchPacket` for the
  /// device the table supplies, under the composition's registry lock.
  @discardableResult
  public func armForSleep(
    registry: inout WakeSourceRegistry,
    token: UInt64,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    kick: @escaping () -> Void,
    match: @escaping PacketWakeDeviceMatch,
    woke: ((WakeEvent) -> Void)? = nil,
    armOther: (WakeSource, UInt64) -> Bool,
    disarmOther: (WakeSource, UInt64) -> Void
  ) -> Bool {
    registry.armForSleep(
      token: token, scratch: scratch,
      arm: { source, token in
        guard handles(source) else { return armOther(source, token) }
        return arm(
          source, token: token, kick: kick, match: match, woke: woke)
      },
      disarm: { source, token in
        guard handles(source) else {
          disarmOther(source, token)
          return
        }
        _ = disarm(source, token: token)
      })
  }

  /// Disarm one sleep in `registry` with the same routing as
  /// `armForSleep`. Network patterns this table handles end through their
  /// device bindings; every other source is the board operation's. The
  /// answer is the registry's: false while any platform disarm still has to
  /// be retried by the serialized recovery path.
  @discardableResult
  public func disarmForSleep(
    registry: inout WakeSourceRegistry,
    token: UInt64,
    disarmOther: (WakeSource, UInt64) -> Bool
  ) -> Bool {
    registry.disarmForSleep(token: token) { source, token in
      guard handles(source) else { return disarmOther(source, token) }
      return disarm(source, token: token)
    }
  }
}
