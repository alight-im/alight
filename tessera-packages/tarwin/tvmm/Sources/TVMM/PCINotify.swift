// All methods address pinned ranges of a single VM; the composition root
// retains the pin for the operation. load16/store16Release are indivisible
// little-endian accesses with acquire/release ordering on shared guest RAM.
public protocol PinnedQueueMemory {
  func load16Acquire(_ guest: UInt64) -> UInt16
  func store16Release(_ guest: UInt64, _ value: UInt16)
  func read(_ guest: UInt64, count: Int) -> [UInt8]
  func store32(_ guest: UInt64, _ value: UInt32)
  // Full fence between used publication and reading driver event suppression.
  func beforeNotificationCheck()
}

extension QueuePump {
  // Service a kick under this queue's lock. The transfer closure pins the
  // validated payload ranges independently and returns only after completion.
  public mutating func notify(
    _ layout: SplitQueueLayout, in ram: GuestAperture, eventIndex: Bool,
    indirectDescriptors: Bool = false,
    memory: some PinnedQueueMemory, transfer: ([Segment]) -> UInt64?,
    interrupt: () -> Void
  ) -> PumpResult {
    notify(
      layout, in: ram, eventIndex: eventIndex, indirectDescriptors: indirectDescriptors,
      memory: memory,
      attempt: { transfer($0).map(QueueTransfer.complete) ?? .invalid }, interrupt: interrupt)
  }

  // A waiting head stays owned by the device, with neither ring advanced.
  // The caller rearms host readiness and retries; a second guest kick is not required.
  public mutating func notify(
    _ layout: SplitQueueLayout, in ram: GuestAperture, eventIndex: Bool,
    indirectDescriptors: Bool = false,
    memory: some PinnedQueueMemory, attempt: ([Segment]) -> QueueTransfer,
    interrupt: () -> Void
  ) -> PumpResult {
    guard layout.enabled, slots == Int(layout.size), layout.valid(in: ram, eventIndex: eventIndex)
    else { return .broken }
    let previous = nextUsed
    var final = PumpResult.drained
    let n = slots
    for _ in 0..<min(n, 64) {
      let result = serviceOne(
        { UInt64(memory.load16Acquire(layout.driver + 2)) },
        { UInt64(memory.load16Acquire(layout.driver + 4 + $0 * 2)) },
        { head in
          descriptorChain(
            n, head, ram,
            indirectAllowed: indirectDescriptors,
            readIndirect: { memory.read($0, count: $1) }
          ) {
            memory.read(layout.descriptor + UInt64($0 * 16), count: 16)
          }
        },
        attempt,
        { slot, head, used in
          let entry = layout.device + 4 + slot * 8
          memory.store32(entry, UInt32(head))
          memory.store32(entry + 4, UInt32(used))
        },
        { memory.store16Release(layout.device + 2, UInt16($0)) })
      if result == .broken || result == .waiting {
        final = result
        break
      }
      if result == .drained { break }
      final = .progress
    }
    if nextUsed != previous {
      memory.beforeNotificationCheck()
      let notify =
        eventIndex
        ? needEvent(
          UInt64(memory.load16Acquire(layout.driver + 4 + UInt64(layout.size) * 2)), nextUsed,
          previous)
        : memory.load16Acquire(layout.driver) & 1 == 0
      if notify { interrupt() }
    }
    if eventIndex {
      // Even when a later chain is waiting or malformed, earlier chains this
      // kick consumed have advanced the index the driver compares with its
      // notification threshold.
      memory.store16Release(layout.device + 4 + UInt64(layout.size) * 8, UInt16(nextAvail))
      memory.beforeNotificationCheck()
    }
    guard final != .broken && final != .waiting else { return final }
    // The caller schedules a continuation without waiting for another kick.
    return UInt64(memory.load16Acquire(layout.driver + 2)) != nextAvail ? .reschedule : final
  }
}

/// What `QueuePump.peek` found a number of places past the next chain.
enum PeekedChain {
  case chain(head: UInt64, segments: [Segment])
  /// The driver has made no chain available there.
  case none
  case broken
}

extension QueuePump {
  // A device that answers one transfer across several chains (virtio-net's
  // mergeable receive buffers) looks at the chains it will need before it
  // takes any, then takes them together: a transfer the available chains
  // cannot hold leaves both rings as they were.

  /// The chain `ahead` places past the next one to take, not taken.
  mutating func peek(
    _ layout: SplitQueueLayout, in ram: GuestAperture, memory: some PinnedQueueMemory,
    eventIndex: Bool = false, indirectDescriptors: Bool = false, ahead: Int
  ) -> PeekedChain {
    if broken { return .broken }
    guard layout.enabled, slots == Int(layout.size), layout.valid(in: ram, eventIndex: eventIndex),
      slots >= 1, slots <= 32768, slots & (slots - 1) == 0
    else {
      broken = true
      return .broken
    }
    let available = UInt64(memory.load16Acquire(layout.driver + 2))
    let pending = (65536 + available - nextAvail) & 65535
    guard pending <= UInt64(slots) else {
      broken = true
      return .broken
    }
    guard ahead >= 0, UInt64(ahead) < pending else { return .none }
    let place = (nextAvail + UInt64(ahead)) % UInt64(slots)
    let head = UInt64(memory.load16Acquire(layout.driver + 4 + place * 2))
    guard head < UInt64(slots) else {
      broken = true
      return .broken
    }
    let count = slots
    let decoded = descriptorChain(
      count, Int(head), ram,
      indirectAllowed: indirectDescriptors,
      readIndirect: { memory.read($0, count: $1) }
    ) {
      memory.read(layout.descriptor + UInt64($0 * 16), count: 16)
    }
    guard case .success(let segments) = decoded else {
      broken = true
      return .broken
    }
    return .chain(head: head, segments: segments)
  }

  /// Take the next `chains.count` chains, which were peeked in this order,
  /// as used with the lengths given, and publish them together.
  mutating func complete(
    _ layout: SplitQueueLayout, memory: some PinnedQueueMemory,
    eventIndex: Bool = false,
    chains: [(head: UInt64, used: UInt64)]
  ) {
    for (index, chain) in chains.enumerated() {
      let entry = layout.device + 4 + ((nextUsed + UInt64(index)) % UInt64(slots)) * 8
      memory.store32(entry, UInt32(chain.head))
      memory.store32(entry + 4, UInt32(truncatingIfNeeded: chain.used))
    }
    nextUsed = (nextUsed + UInt64(chains.count)) & 65535
    nextAvail = (nextAvail + UInt64(chains.count)) & 65535
    memory.store16Release(layout.device + 2, UInt16(nextUsed))
    if eventIndex {
      memory.store16Release(layout.device + 4 + UInt64(layout.size) * 8, UInt16(nextAvail))
    }
  }

  /// Whether the driver is to be told of what was used since `previous`.
  func wantsInterrupt(
    _ layout: SplitQueueLayout, memory: some PinnedQueueMemory,
    eventIndex: Bool = false, since previous: UInt64
  ) -> Bool {
    guard nextUsed != previous else { return false }
    memory.beforeNotificationCheck()
    if eventIndex {
      return needEvent(
        UInt64(memory.load16Acquire(layout.driver + 4 + UInt64(layout.size) * 2)), nextUsed,
        previous)
    }
    return memory.load16Acquire(layout.driver) & 1 == 0
  }
}
