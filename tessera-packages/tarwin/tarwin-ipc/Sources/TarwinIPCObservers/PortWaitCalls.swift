import TarwinABI
import TarwinIPC
import TarwinObject
import TarwinSyscall

/// Terminal result of parking a waiter previously enrolled under the port lock.
public enum PortWaitEnd {
  case woken, timeout, cancelled
}

/// The result of opening the handle-name pin of a port wait. `pinned` is
/// the attempt body run inside that pin (or inside no pin, in a composition
/// without handle-close cancellation); `refused` is the pin resolution's own
/// failure before the attempt body could run.
public enum PortWaitPin<Outcome> {
  case pinned(Outcome)
  case refused(CallResult)
}

/// The implementation owns the waiter slots and their timers. Enrollment is
/// always under the observed port's lock, so a completion cannot post between
/// the empty-queue check and enrollment. A successful ticket is consumed by
/// park exactly once; the header reference stays alive until that consumption.
public protocol PortWaitScheduler {
  associatedtype Ticket
  mutating func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket?
  mutating func parkWaiter(_ ticket: Ticket) -> PortWaitEnd
  /// Enrollment that also knows the handle name the caller waits through,
  /// for an implementation that cancels the wait when that name is closed
  /// (Tarwin §9.1). `Port.wait` enrolls through this form.
  mutating func enrollWaiter(
    named name: UInt64, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket?
  /// Run a port-wait attempt inside the handle-name pin that makes a close
  /// of that name cancel the sleep (Tarwin §9.1). The pin is opened before
  /// the port and table locks of `body`, so a kernel implementation can
  /// revalidate the publication after `body` has dropped those locks. The
  /// enrollment closure `body` receives must be the only operation that
  /// enrolls the waiter; it remains valid only inside `body`. The object
  /// pointer is the pin's resolution, or nil in an implementation without
  /// handle-close cancellation.
  mutating func withPinnedWaiter<Outcome>(
    named name: UInt64,
    _ body: (
      UnsafePointer<ObjectHeader>?,
      (UnsafePointer<ObjectHeader>, UInt64, UInt64) -> Ticket?
    ) -> Outcome
  ) -> PortWaitPin<Outcome>
  /// A waiter that was woken for a completion left `Port.wait` without
  /// taking one (its name was closed between the wake and its return). An
  /// implementation that wakes one waiter per completion wakes the next
  /// here, so the completion is not left to a sleeping port.
  mutating func passWake(_ ticket: Ticket)
}

extension PortWaitScheduler {
  public mutating func enrollWaiter(
    named name: UInt64, on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Ticket? {
    unsafe enrollWaiter(on: port, deadline: deadline, now: now)
  }

  /// Scheduler implementations outside a kernel object space have no handle
  /// pin to open; enrollment is the protocol operation unchanged.
  public mutating func withPinnedWaiter<Outcome>(
    named name: UInt64,
    _ body: (
      UnsafePointer<ObjectHeader>?,
      (UnsafePointer<ObjectHeader>, UInt64, UInt64) -> Ticket?
    ) -> Outcome
  ) -> PortWaitPin<Outcome> {
    .pinned(unsafe body(nil) { port, deadline, now in
      unsafe enrollWaiter(named: name, on: port, deadline: deadline, now: now)
    })
  }

  public mutating func passWake(_ ticket: Ticket) {}
}

/// Pin the writable completion array before taking port or table locks. The
/// body receives a nonfaulting kernel alias of exactly the requested bytes.
public protocol PortWaitUserOutput {
  var userRange: Range<UInt64> { get }
  mutating func withWritableCompletions(
    _ bytes: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult?
}

/// The outcome of the first step of `Port.wait`. `blocked` carries the
/// scheduler ticket of an already-enrolled waiter, which the caller parks
/// without dropping; a completed outcome is the call's whole result and no
/// wait remains.
public enum PortWaitBegin<Ticket> {
  case completed(CallResult)
  case blocked(Ticket)
}

private func portWaitFailure(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

private func portSpan(_ address: UInt64, _ count: UInt64, within range: Range<UInt64>)
  -> Range<UInt64>?
{
  guard count != 0, address & 7 == 0, range.contains(address),
    count <= range.upperBound - address
  else { return nil }
  return address..<(address + count)
}

private func writeLittleEndian<T: FixedWidthInteger>(
  _ value: T, at base: UnsafeMutableRawPointer, offset: Int
) {
  var little = value.littleEndian
  withUnsafeBytes(of: &little) { bytes in
    unsafe (base + offset).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
  }
}

/// Serialize LibTessera §5.2 explicitly; Swift object layout is not ABI.
func writeCompletion(_ packet: PortPacket, at base: UnsafeMutableRawPointer) {
  unsafe writeLittleEndian(packet.key, at: base, offset: 0)
  unsafe writeLittleEndian(packet.error, at: base, offset: 8)
  unsafe writeLittleEndian(packet.subsystem, at: base, offset: 12)
  unsafe writeLittleEndian(packet.errorFlags, at: base, offset: 14)
  unsafe writeLittleEndian(packet.detail, at: base, offset: 16)
  unsafe writeLittleEndian(packet.kind, at: base, offset: 24)
  unsafe writeLittleEndian(packet.flags, at: base, offset: 28)
  unsafe writeLittleEndian(packet.result0, at: base, offset: 32)
  unsafe writeLittleEndian(packet.result1, at: base, offset: 40)
  unsafe writeLittleEndian(packet.aux, at: base, offset: 48)
  unsafe writeLittleEndian(packet.timestamp, at: base, offset: 56)
}

/// The `Port.wait` system call in split form: `begin` validates, pins,
/// authorizes and dequeues under the port lock, and the caller parks a
/// blocked outcome exactly once, because the thread switch happens outside
/// the system call frame in a trap-layer composition.
public enum SplitPortWaitCalls {
  /// Validate, pin, authorize and dequeue. A blocked result is already
  /// enrolled; the caller must park it without dropping the waiter.
  public static func begin<Space: PortNamespace, Memory: PortWaitUserOutput,
    Scheduler: PortWaitScheduler
  >(
    space: inout Space, memory: inout Memory, scheduler: inout Scheduler,
    words: UnsafeBufferPointer<UInt64>
  ) -> PortWaitBegin<Scheduler.Ticket> {
    func finish(_ code: UInt32) -> PortWaitBegin<Scheduler.Ticket> {
      .completed(portWaitFailure(code))
    }
    guard words.count == 4 else { return finish(1) }
    let name = unsafe words[0]
    let address = unsafe words[1]
    guard let max = unsafe UInt32(exactly: words[2]), max != 0 else { return finish(1) }
    let deadline = unsafe words[3]
    // §9.3.2: prove handle type and Wait authority before touching user
    // memory. Authorization is repeated under the final port/table locks;
    // this preflight only fixes error ordering and never substitutes for it.
    let preflight = space.withPort(named: name) { entry, table, _, _ in
      let status = entry.authorize(name, need: 1 << 7, table: table)
      return status == 0 ? CallResult() : portWaitFailure(status)
    }
    guard preflight.status == 0 else { return .completed(preflight) }
    let byteCount = UInt64(max) * 64
    guard let output = portSpan(address, byteCount, within: memory.userRange) else {
      return finish(1)
    }
    var outcome: PortWaitBegin<Scheduler.Ticket>? = nil
    var operationResult: CallResult? = nil
    let written = unsafe memory.withWritableCompletions(output) { buffer in
      guard buffer.count == Int(byteCount), let base = buffer.baseAddress else {
        return portWaitFailure(1)
      }
      let pinnedOutcome: PortWaitPin<PortWaitBegin<Scheduler.Ticket>> = unsafe scheduler
        .withPinnedWaiter(named: name) { pinned, enroll in
        var ticket: Scheduler.Ticket?
        let result = space.withPort(named: name) { entry, table, work, now in
          let auth = entry.authorize(name, need: 1 << 7, table: table)
          guard auth == 0 else { return portWaitFailure(auth) }
          // The pin and this final resolution must still name the same port.
          // A close or replacement between them makes the call fail before a
          // waiter is committed rather than pinning the sleep to another object.
          if let pinnedPort = unsafe pinned, unsafe pinnedPort != entry.header {
            return portWaitFailure(2)
          }
          // Ring ownership is exclusive: consuming a published ring record here
          // would corrupt the shared-memory consumer's ordering. Ring users use
          // the ring; synchronous wait remains available on ringless ports.
          guard !entry.hasCompletionRing else { return portWaitFailure(22) }
          var count = 0
          let id = unsafe entry.header.pointee.koid
          entry.withQueue(notify: { work.portEvent($0) }) { queue in
            while count < Int(max),
              let packet = queue.take(rearm: { work.portEvent(.rearm(id, $0)) })
            {
              unsafe writeCompletion(packet, at: base + count * 64)
              count += 1
            }
          }
          if count != 0 { return CallResult(first: UInt64(count)) }
          if deadline == 0 || (deadline != .max && now >= deadline) {
            return portWaitFailure(25)
          }
          guard let enrolled = unsafe enroll(entry.header, deadline, now)
          else { return portWaitFailure(30) }
          ticket = enrolled
          return CallResult()
        }
        operationResult = result
        if let ticket { return .blocked(ticket) }
        return .completed(result)
      }
      switch pinnedOutcome {
      case .pinned(let result): outcome = result
      case .refused(let result):
        outcome = .completed(result)
        operationResult = result
      }
      return operationResult ?? portWaitFailure(1)
    }
    guard written != nil, let outcome else { return finish(1) }
    return outcome
  }
}

/// Blocking Port.wait provider. The split form is available for trap
/// architectures whose thread switch must happen outside the syscall frame.
public struct PortWaitCalls<Space: PortNamespace, Memory: PortWaitUserOutput,
  Scheduler: PortWaitScheduler
>: CallProvider {
  public var space: Space, memory: Memory, scheduler: Scheduler
  public init(space: Space, memory: Memory, scheduler: Scheduler) {
    self.space = space
    self.memory = memory
    self.scheduler = scheduler
  }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.portWait ? 4 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.portWait else { return portWaitFailure(10) }
    // The ticket of the wake this call has still to make use of.
    var woken: Scheduler.Ticket? = nil
    while true {
      switch unsafe SplitPortWaitCalls.begin(
        space: &space, memory: &memory, scheduler: &scheduler, words: words)
      {
      case .completed(let result):
        if let ticket = woken, result.status != 0 { scheduler.passWake(ticket) }
        return result
      case .blocked(let ticket):
        // Blocking again means the completion of an earlier wake was taken.
        woken = nil
        switch scheduler.parkWaiter(ticket) {
        case .woken:
          woken = ticket
          continue
        case .timeout: return portWaitFailure(25)
        case .cancelled: return portWaitFailure(26)
        }
      }
    }
  }
}
