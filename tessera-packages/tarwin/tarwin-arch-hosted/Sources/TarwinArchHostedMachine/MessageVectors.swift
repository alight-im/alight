import KCore

// Message-signalled interrupts on the hosted machine (Tarwin.md section 18.2
// item 3). The machine is the interrupt controller and the interrupt
// remapper: vectors are allocated to a device slot, routed to the CPU the
// driver's thread runs on, and a message is delivered only when the slot
// that signals it is the slot the vector is allocated to. Capability
// parsing and the device's own table writes belong to the device layer.

/// The pool of message vectors. Ownership changes only under `monitor`, so
/// an allocation or a release is all or nothing.
final class HostedMessageVectorState: @unchecked Sendable {
  let monitor = HostMonitor()
  /// Free lines, taken from the end.
  var free: [Int]
  let blocked = KernelAtomicUInt64(0)

  init(first: Int, count: Int) {
    var free: [Int] = []
    free.reserveCapacity(count)
    var line = first + count
    while line > first {
      line -= 1
      free.append(line)
    }
    self.free = free
  }
}

extension HostedMachine {
  /// True when `line` names a message vector rather than a wired line.
  public func isMessageVector(_ line: Int) -> Bool {
    line >= lineCount && line < totalLineCount
  }

  /// Message vectors not allocated to any slot.
  public var freeMessageVectorCount: Int {
    messages.monitor.withLock { messages.free.count }
  }

  /// Messages refused by remapping: signalled by a slot that does not hold
  /// the vector it named.
  public var blockedMessageCount: UInt64 { messages.blocked.loadAcquire() }

  /// Allocates `count` vectors to device slot `slot` (nonzero), unmasked
  /// and routed to `target`. The result holds their line numbers, which a
  /// delivery reports as `.line` and `completeLine` takes. Nil, changing
  /// nothing, when the pool holds fewer than `count`. The cost is
  /// proportional to `count`, not to the pool or to what is allocated.
  public func allocateMessageVectors(slot: UInt64, count: Int, target: Int) -> [Int]? {
    guard slot != 0, count > 0, target >= 0, target < cpuCount else { return nil }
    messages.monitor.lock()
    defer { messages.monitor.unlock() }
    guard messages.free.count >= count else { return nil }
    var taken: [Int] = []
    taken.reserveCapacity(count)
    for _ in 0..<count {
      let line = messages.free.removeLast()
      _ = withLine(line) { state in
        state.owner = slot
        state.target = target
        state.trigger = .edge
        state.lineClass = .ordinary
        state.enabled = true
        state.latched = false
        state.asserted = false
        state.inService = false
        state.wake = false
        state.guestFile = nil
        // A pending bit an earlier holder left on a CPU is not this
        // holder's delivery.
        state.posted = false
      }
      taken.append(line)
    }
    return taken
  }

  /// Returns vectors held by `slot` to the pool. False, releasing none,
  /// when any of them is not held by `slot`. A delivery pending or in
  /// service is dropped, and its completion is then refused.
  @discardableResult
  public func releaseMessageVectors(slot: UInt64, _ vectors: [Int]) -> Bool {
    guard slot != 0 else { return false }
    messages.monitor.lock()
    defer { messages.monitor.unlock() }
    for line in vectors {
      guard isMessageVector(line), withLine(line, { $0.owner == slot }) == true else { return false }
    }
    for line in vectors {
      let released = withLine(line) { state -> Bool in
        // Named twice in one release.
        guard state.owner == slot else { return false }
        state.owner = 0
        state.enabled = false
        state.latched = false
        state.inService = false
        state.posted = false
        state.guestFile = nil
        return true
      }
      if released == true { messages.free.append(line) }
    }
    return true
  }

  private func withMessageVector(
    slot: UInt64, _ line: Int, _ body: (inout HostedLineState) -> Void
  ) -> Bool {
    guard slot != 0, isMessageVector(line) else { return false }
    return withLine(line) { state -> Bool in
      guard state.owner == slot else { return false }
      body(&state)
      return true
    } ?? false
  }

  /// The device behind `slot` signals `vector`. Delivered as an edge to
  /// the CPU the vector is routed to; latched once while the vector is
  /// masked or in service. False, counted as blocked and delivering
  /// nothing, when `slot` does not hold the vector: a device cannot raise
  /// another device's interrupt.
  @discardableResult
  public func signalMessage(from slot: UInt64, vector line: Int) -> Bool {
    var guest: (file: HostedGuestInterruptFile, interrupt: UInt32)?
    let delivered = withMessageVector(slot: slot, line) { state in
      state.latched = true
      guest = deliverMessage(line, &state)
    }
    if let guest { guest.file.post(guest.interrupt) }
    if !delivered { _ = messages.blocked.wrappingAddRelease(1) }
    return delivered
  }

  /// Routes a vector to another CPU, as when the driver's thread moves. A
  /// delivery still pending on the old CPU is delivered on the new one.
  @discardableResult
  public func routeMessageVector(slot: UInt64, _ line: Int, to target: Int) -> Bool {
    guard target >= 0, target < cpuCount else { return false }
    return withMessageVector(slot: slot, line) { state in
      if state.guestFile != nil {
        // Back from a guest: what was latched masked is delivered here.
        state.guestFile = nil
        state.target = target
        pendIfDeliverable(line, &state)
        return
      }
      guard state.target != target else { return }
      state.target = target
      if state.posted {
        cpus[target].post(Self.firstLineVector + line, nonMaskable: false, wake: state.wake)
      }
    }
  }

  /// Masks or unmasks a vector. A message signalled while it is masked is
  /// delivered when it is unmasked.
  @discardableResult
  public func setMessageVectorMasked(slot: UInt64, _ line: Int, masked: Bool) -> Bool {
    var guest: (file: HostedGuestInterruptFile, interrupt: UInt32)?
    let changed = withMessageVector(slot: slot, line) { state in
      state.enabled = !masked
      guest = deliverMessage(line, &state)
    }
    if let guest { guest.file.post(guest.interrupt) }
    return changed
  }

  /// The slot a message vector is allocated to; nil when it is free or
  /// `line` is not a message vector.
  public func messageVectorOwner(_ line: Int) -> UInt64? {
    guard isMessageVector(line), let owner = withLine(line, { $0.owner }), owner != 0 else {
      return nil
    }
    return owner
  }

  /// The CPU an allocated message vector is routed to; nil while it is
  /// remapped to a guest (`messageVectorGuestTarget`).
  public func messageVectorTarget(_ line: Int) -> Int? {
    guard isMessageVector(line) else { return nil }
    return withLine(line) { $0.owner != 0 && $0.guestFile == nil ? $0.target : nil } ?? nil
  }
}
