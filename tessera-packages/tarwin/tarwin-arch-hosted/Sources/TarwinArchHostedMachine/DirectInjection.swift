import KCore

// Direct injection of virtual interrupts (Tarwin.md sections 5.1 and 23.4):
// GICv4.1 direct injection, posted interrupts with APICv or AVIC, and IMSIC
// guest interrupt files. A guest CPU has an interrupt file the hardware
// reads itself: an interrupt posted to it, by the kernel, by another CPU
// or by a device whose message vector remapping sends there, reaches the
// guest without the guest leaving and without a host interrupt. While the
// guest CPU is not in the guest nothing can take the interrupt, so the
// file raises its doorbell line instead, which is how the kernel learns
// that a blocked guest CPU has work.

/// One guest CPU's interrupt file.
///
/// Interrupts are numbered `0 ..< interruptCount`. A posted interrupt is
/// pending until the guest acknowledges it or the kernel withdraws it;
/// there is no active state, so ending one is nothing the hardware
/// reports. A masked interrupt stays pending and is not delivered.
public final class HostedGuestInterruptFile: @unchecked Sendable {
  /// The most interrupts a file can have: every number is below
  /// `HostedGuestCPU.spuriousInterrupt`, which a guest reads for none.
  public static let maximumInterruptCount = 1023

  public let interruptCount: Int
  /// Weak: a message vector of the machine may hold the file.
  weak let machine: HostedMachine?

  private let lock = HostMonitor()
  private var pending: [UInt64]
  private var masked: [UInt64]
  /// Bit `w` is set while word `w` holds a pending, unmasked interrupt.
  private var summary: UInt64 = 0
  /// Pending and unmasked interrupts; read by the guest's CPU before
  /// every instruction, without the lock.
  private let deliverable = KernelAtomicUInt64(0)
  private var pendingTotal = 0
  private var resident = -1
  private var doorbell = -1
  private let direct = KernelAtomicUInt64(0)
  private let doorbells = KernelAtomicUInt64(0)

  init(machine: HostedMachine, interruptCount: Int) {
    self.machine = machine
    self.interruptCount = interruptCount
    let words = (interruptCount + 63) / 64
    pending = [UInt64](repeating: 0, count: words)
    masked = [UInt64](repeating: 0, count: words)
  }

  private func valid(_ interrupt: UInt32) -> Bool { Int(interrupt) < interruptCount }

  /// Changes one word under the lock and keeps the summary and the
  /// counts in step with it.
  private func update(word: Int, _ body: (inout UInt64, inout UInt64) -> Void) {
    let before = pending[word] & ~masked[word]
    let pendingBefore = pending[word].nonzeroBitCount
    body(&pending[word], &masked[word])
    let after = pending[word] & ~masked[word]
    pendingTotal += pending[word].nonzeroBitCount - pendingBefore
    if after != 0 { summary |= UInt64(1) << UInt64(word) } else { summary &= ~(UInt64(1) << UInt64(word)) }
    let delta = after.nonzeroBitCount - before.nonzeroBitCount
    if delta > 0 {
      _ = deliverable.wrappingAddRelease(UInt64(delta))
    } else if delta < 0 {
      _ = deliverable.wrappingAddRelease(0 &- UInt64(-delta))
    }
  }

  // MARK: The kernel's and the devices' side

  /// Posts an interrupt, from any thread. Posting one that is already
  /// pending changes nothing: a file holds an interrupt once. When the
  /// interrupt can be delivered and the guest CPU is not in the guest,
  /// the doorbell line is raised. False for a number the file does not
  /// have.
  @discardableResult
  public func post(_ interrupt: UInt32) -> Bool {
    guard valid(interrupt) else { return false }
    let bit = UInt64(1) << UInt64(interrupt % 64)
    lock.lock()
    let word = Int(interrupt / 64)
    let wasPending = pending[word] & bit != 0
    update(word: word) { pending, _ in pending |= bit }
    let ring = !wasPending && masked[word] & bit == 0 && resident < 0 ? doorbell : -1
    lock.unlock()
    // Outside the lock: raising a line takes the machine's line locks.
    if ring >= 0 {
      _ = doorbells.wrappingAddRelease(1)
      machine?.raiseLine(ring)
    }
    return true
  }

  /// Takes a pending interrupt back, as when the kernel moves it to a
  /// list register or saves the guest. False when it was not pending.
  @discardableResult
  public func withdraw(_ interrupt: UInt32) -> Bool {
    guard valid(interrupt) else { return false }
    let bit = UInt64(1) << UInt64(interrupt % 64)
    return lock.withLock {
      let word = Int(interrupt / 64)
      guard pending[word] & bit != 0 else { return false }
      update(word: word) { pending, _ in pending &= ~bit }
      return true
    }
  }

  /// Masks or unmasks an interrupt, which the guest asks of the kernel's
  /// emulated controller. Unmasking a pending one while the guest CPU is
  /// not in the guest raises the doorbell.
  @discardableResult
  public func setMasked(_ interrupt: UInt32, _ isMasked: Bool) -> Bool {
    guard valid(interrupt) else { return false }
    let bit = UInt64(1) << UInt64(interrupt % 64)
    lock.lock()
    let word = Int(interrupt / 64)
    let wasMasked = masked[word] & bit != 0
    update(word: word) { _, masked in
      if isMasked { masked |= bit } else { masked &= ~bit }
    }
    let ring = wasMasked && !isMasked && pending[word] & bit != 0 && resident < 0 ? doorbell : -1
    lock.unlock()
    if ring >= 0 {
      _ = doorbells.wrappingAddRelease(1)
      machine?.raiseLine(ring)
    }
    return true
  }

  public func isPending(_ interrupt: UInt32) -> Bool {
    guard valid(interrupt) else { return false }
    return lock.withLock { pending[Int(interrupt / 64)] & (UInt64(1) << UInt64(interrupt % 64)) != 0 }
  }

  public func isMasked(_ interrupt: UInt32) -> Bool {
    guard valid(interrupt) else { return false }
    return lock.withLock { masked[Int(interrupt / 64)] & (UInt64(1) << UInt64(interrupt % 64)) != 0 }
  }

  /// Pending interrupts, masked ones included.
  public var pendingCount: Int { lock.withLock { pendingTotal } }

  /// True while an interrupt is pending that the guest would take. The
  /// kernel reads this after the guest left and before it blocks the
  /// guest CPU: the doorbell reports only what arrives later.
  public var hasDeliverable: Bool { deliverable.loadAcquire() != 0 }

  /// The lowest-numbered pending interrupt at or above `start`, masked or
  /// not; nil when there is none. For saving a guest.
  public func nextPending(from start: UInt32 = 0) -> UInt32? {
    guard valid(start) else { return nil }
    return lock.withLock {
      var word = Int(start / 64)
      var bits = pending[word] & (UInt64.max << UInt64(start % 64))
      while bits == 0 {
        word += 1
        guard word < pending.count else { return nil }
        bits = pending[word]
      }
      return UInt32(word * 64 + bits.trailingZeroBitCount)
    }
  }

  /// The wired line raised when an interrupt becomes deliverable while
  /// the guest CPU is not in the guest; nil for none. The line is raised
  /// as an edge and delivered like any other, to the CPU the kernel
  /// enabled it for. False for a line the machine does not have.
  @discardableResult
  public func setDoorbell(line: Int?) -> Bool {
    if let line {
      guard let machine, line >= 0, line < machine.lineCount else { return false }
    }
    lock.withLock { doorbell = line ?? -1 }
    return true
  }

  /// The machine CPU that is in the guest with this file; nil when none.
  public var residentCPU: Int? { lock.withLock { resident < 0 ? nil : resident } }

  /// Interrupts the guest acknowledged out of the file: each reached it
  /// without the kernel.
  public var directDeliveryCount: UInt64 { direct.loadAcquire() }

  /// Times the doorbell line was raised.
  public var doorbellCount: UInt64 { doorbells.loadAcquire() }

  // MARK: The hardware's side

  /// The CPU enters the guest with this file. False when another CPU has.
  func load(cpu: Int) -> Bool {
    lock.withLock {
      guard resident < 0 else { return false }
      resident = cpu
      return true
    }
  }

  /// The CPU left the guest. A post is ordered against this by the lock:
  /// it either came first, and `hasDeliverable` shows it, or rings.
  func unload() { lock.withLock { resident = -1 } }

  /// Read before every guest instruction.
  var deliverableNow: Bool { deliverable.loadAcquire() != 0 }

  /// The guest acknowledges the lowest-numbered deliverable interrupt.
  func claim() -> UInt32? {
    guard deliverable.loadAcquire() != 0 else { return nil }
    return lock.withLock {
      guard summary != 0 else { return nil }
      let word = summary.trailingZeroBitCount
      let index = (pending[word] & ~masked[word]).trailingZeroBitCount
      update(word: word) { pending, _ in pending &= ~(UInt64(1) << UInt64(index)) }
      _ = direct.wrappingAddRelease(1)
      return UInt32(word * 64 + index)
    }
  }

  /// Acknowledges the lowest-numbered deliverable interrupt on behalf of a
  /// software guest executor.
  ///
  /// Real outer-guest execution calls the hardware-side claim inside
  /// `HostedVirtualizationUnit.enter`. Nested virtualization's inner guest is
  /// executed by software on the same hardware facts, so its port uses this
  /// public edge rather than withdrawing a bit (which would not count direct
  /// delivery) or scanning pending state without the mask and ordering rules.
  /// Kernel interrupt-controller code must keep using `nextPending` and
  /// `withdraw`; this operation consumes the interrupt as guest delivery.
  public func claimDeliverable() -> UInt32? {
    claim()
  }
}

extension HostedVirtualizationUnit {
  /// A new, empty interrupt file for one guest CPU, with interrupts
  /// `0 ..< interruptCount`. Nil when the unit has no direct injection,
  /// where the kernel hands every interrupt over in list registers, or
  /// for a count no file has.
  public func makeInterruptFile(interruptCount: Int = 256) -> HostedGuestInterruptFile? {
    guard
      hasDirectInjection, interruptCount > 0,
      interruptCount <= HostedGuestInterruptFile.maximumInterruptCount
    else { return nil }
    return HostedGuestInterruptFile(machine: machine, interruptCount: interruptCount)
  }
}

extension HostedMachine {
  /// What a message vector does with a message, called with its stripe
  /// held: pends it on its CPU, or names the guest interrupt to post once
  /// the stripe is released.
  func deliverMessage(
    _ line: Int, _ state: inout HostedLineState
  ) -> (file: HostedGuestInterruptFile, interrupt: UInt32)? {
    guard let file = state.guestFile else {
      pendIfDeliverable(line, &state)
      return nil
    }
    guard state.enabled, state.latched else { return nil }
    state.latched = false
    return (file, state.guestInterrupt)
  }

  /// Remaps a message vector to a guest: a message the slot signals is
  /// posted to `file` as `interrupt` and never interrupts the host
  /// (sections 18.2 and 23.4, device assignment). A message still pending
  /// on a CPU moves to the guest; one masked stays latched until the
  /// vector is unmasked. False when the slot does not hold the vector,
  /// the file is another machine's or has no such interrupt, or the
  /// vector's last delivery to the host is still in service.
  /// `routeMessageVector(slot:_:to:)` sends the vector back to a CPU.
  @discardableResult
  public func routeMessageVector(
    slot: UInt64, _ line: Int, toGuest file: HostedGuestInterruptFile, interrupt: UInt32
  ) -> Bool {
    guard slot != 0, isMessageVector(line), file.machine === self, Int(interrupt) < file.interruptCount
    else { return false }
    var guest: (file: HostedGuestInterruptFile, interrupt: UInt32)?
    let routed =
      withLine(line) { state -> Bool in
        guard state.owner == slot, !state.inService else { return false }
        state.guestFile = file
        state.guestInterrupt = interrupt
        if state.posted {
          state.posted = false
          state.latched = true
        }
        guest = deliverMessage(line, &state)
        return true
      } ?? false
    if let guest { guest.file.post(guest.interrupt) }
    return routed
  }

  /// The guest interrupt file and interrupt a message vector is remapped
  /// to; nil when it is routed to a CPU, free or no message vector.
  public func messageVectorGuestTarget(
    _ line: Int
  ) -> (file: HostedGuestInterruptFile, interrupt: UInt32)? {
    guard isMessageVector(line) else { return nil }
    return withLine(line) { state in
      state.guestFile.map { (file: $0, interrupt: state.guestInterrupt) }
    } ?? nil
  }
}
