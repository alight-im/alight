import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// A machine made of host threads: each test thread is one kernel thread
/// slot, sleeping is a condition wait and the clock is the host's. What the
/// call context is given is exactly what a kernel gives it.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let threadCount: Int

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  private(set) var destroyed: [UInt64] = []
  private(set) var lastClosed: [UInt64] = []
  private(set) var invalidatedNames: [UInt64] = []
  private(set) var signalChanges = 0
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(events: Int, threads: Int = 8, cpus: Int = 8, userWords: Int = 512) {
    threadCount = threads
    ends = Array(repeating: nil, count: threads)
    blockedTickets = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, cpus)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    var index = 1
    while index < events * 2 { index *= 2 }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, index),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let state = UnsafeMutablePointer<ProcessCallState>.allocate(capacity: 1)
    let table = HandleTable(storage: slab(HandleCell.self, handles), salt: 5)!
    state.initialize(to: ProcessCallState(table: table, koid: koids.pointee.issue()!, job: 1))
    return state
  }

  func context(_ process: UnsafeMutablePointer<ProcessCallState>, thread: Int, objectWait: Bool = false)
    -> KernelCallContext<Machine>
  {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(host: self, threadSlot: thread, cpuSlot: thread, objectWait: objectWait))
  }

  func isBlocked(_ thread: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return blockedTickets[thread] != nil
  }

  func counts() -> (destroyed: [UInt64], lastClosed: [UInt64], invalidated: [UInt64], changes: Int) {
    condition.lock()
    defer { condition.unlock() }
    return (destroyed, lastClosed, invalidatedNames, signalChanges)
  }

  fileprivate func record(_ body: (Host) -> Void) {
    condition.lock()
    body(self)
    condition.unlock()
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, _):
      blockedTickets[ticket.slot] = ticket
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    case .move: break
    }
    condition.unlock()
  }

  fileprivate func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = DispatchTime.now().uptimeNanoseconds
      if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        // The timer: expiry goes through the wait table, which decides
        // whether the deadline or a wake came first.
        condition.unlock()
        _ = queue.pointee.finish(
          ticket, reason: .timeout, change: { self.schedule($0, deadline: .max) })
        condition.lock()
      }
    }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    blockedTickets[ticket.slot] = nil
    condition.unlock()
    return end
  }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= Host.userBase, address - Host.userBase + bytes <= UInt64(host.wordCount * 8)
      else { return nil }
      return Int(address - Host.userBase)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { UnsafeRawPointer(host.words).load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map {
        UnsafeRawPointer(host.words).loadUnaligned(fromByteOffset: $0, as: UInt64.self)
      }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    let copy: Copy
    let address: UInt64
    let width: UInt32
    var physical: WaitAddress {
      WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
    }
    func load() -> UInt64? {
      var value: UInt64 = 0
      for index in 0..<UInt64(width) {
        guard let byte = copy.loadUserByte(from: address + index) else { return nil }
        value |= UInt64(byte) << (index * 8)
      }
      return value
    }
  }

  struct Machine: CallMachine {
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    /// Which wait table this thread's call sleeps in; a kernel knows it from
    /// the call it dispatched.
    let objectWait: Bool
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(copy: copy, address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      host.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      host.park(
        ticket,
        queue: objectWait ? host.space.pointee.objectWaits : host.space.pointee.addressWaits)
    }
    /// The owner of every other object here answers version 1 of its topic
    /// with the object's koid.
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      guard version == 1 else { return .unsupported }
      guard bytesAvailable >= 8 else { return .bufferTooSmall(8) }
      return copy.storeUserWord(object.pointee.koid, to: address) ? .written(8) : .fault
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      let koid = header.pointee.koid
      host.record { $0.destroyed.append(koid) }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) { host.record { $0.lastClosed.append(koid) } }
    func invalidated(process: UInt64, name: UInt64) {
      host.record { $0.invalidatedNames.append(name) }
    }
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
      host.record { $0.signalChanges += 1 }
    }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

let cancelled = waitCallCompletion(.cancelled).status
let timedOut = waitCallCompletion(.timeout).status
