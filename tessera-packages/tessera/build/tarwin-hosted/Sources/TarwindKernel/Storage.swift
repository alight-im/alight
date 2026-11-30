import Foundation
import TarwinABI
import TarwinArchHosted
import TarwinIPCChannels
import TarwinNetHosted
import TarwinObject
import TarwinSync
import TarwinTime

final class Arena {
  private var cleanup: [() -> Void] = []
  func raw(count: Int, alignment: Int = 16) -> UnsafeMutableRawBufferPointer {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: alignment)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    cleanup.append { bytes.deallocate() }
    return bytes
  }
  func store<T: ~Copyable>(_ value: consuming T) -> UnsafeMutablePointer<T> {
    let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
    p.initialize(to: value)
    cleanup.append { p.deinitialize(count: 1); p.deallocate() }
    return p
  }
  func uninitialized<T: ~Copyable>(_ type: T.Type, count: Int) -> UnsafeMutableBufferPointer<T> {
    let p = UnsafeMutablePointer<T>.allocate(capacity: count)
    cleanup.append { p.deallocate() }
    return .init(start: p, count: count)
  }
  func initialized<T>(_ value: T, count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = uninitialized(T.self, count: count)
    buffer.initialize(repeating: value)
    cleanup.append { buffer.deinitialize() }
    return buffer
  }
  deinit { for release in cleanup.reversed() { release() } }
}

final class KernelProcess {
  let networkIdentity = UUID().uuidString
  var verifiedAppID: String?
  /// nil means unrestricted kernel authority; a launched child carries the
  /// derived set (parent intersection executable-declared) and can never
  /// exceed its parent.
  var launchEntitlements: Set<String>?
  var networkEntitlements = NetEntitlements()
  var networkAppID: String { verifiedAppID ?? networkIdentity }
  var network = HostedNetwork(policy: NetPolicy(rules: [NetRule(.deny)]))
  var hasNetworkGrant = false
  var deviceGrants: Set<String> = []
  var namespaces: [UInt64: NamespaceGrant] = [:]
  /// Per-thread TLS base register values, keyed by the logical thread id the
  /// gate carries. The architectural register install itself is trap/host
  /// machinery; these records are the kernel's ownership of the value exactly
  /// like address-space decision records are its ownership of mappings.
  var tlsBases: [UInt64: UInt64] = [:]
  var networkDecisions: [TarwindNetDecision] = []
  var hosted: HostedTaskInstance?
  /// Latest kernel-generated pressure notice. The lifecycle service owns
  /// user-space delivery; this state is the kernel-side handoff.
  var lastPressureNotice: HostPressureLevel?
  var hasRealtimeSchedulingGrant = false
  /// tessera.power.wake grant record, same pattern as the realtime scheduling
  /// grant: installed by grant machinery, consulted by the timer Wake flag.
  var hasPowerWakeGrant = false
  let name: String
  /// Object identity and spec lifecycle state. ProcessExecution owns the sole
  /// handle namespace so launch startup authority and syscall-visible handles
  /// cannot diverge.
  let processHeader: UnsafeMutablePointer<ObjectHeader>
  let execution: UnsafeMutablePointer<ProcessExecution>
  /// The process's user address-space decision records, consumed by the
  /// memory call surface. Present for every process, hosted task or not:
  /// the records are decision metadata, not execution machinery.
  let userSpace: UserSpaceBox?
  var buffers: [TarwindKernelBuffer] = []
  init?(
    name: String, arena: Arena, salt: UInt8,
    processHeader: UnsafeMutablePointer<ObjectHeader>, job: JobKey, tree: borrowing JobTree
  ) {
    self.name = name
    self.processHeader = processHeader
    userSpace = UserSpaceBox()
    let cells = arena.uninitialized(HandleCell.self, count: 256)
    self.cells = cells
    let threadSlots = arena.initialized(ThreadSlot(), count: 256)
    self.threadSlots = threadSlots
    guard let lifecycle = ProcessExecution(
      header: UnsafePointer(processHeader), job: job, tree: tree,
      slots: threadSlots, cells: cells, salt: salt,
      initialMap: processHeader.pointee.koid)
    else { return nil }
    execution = arena.store(consume lifecycle)
  }
  private let cells: UnsafeMutableBufferPointer<HandleCell>
  private let threadSlots: UnsafeMutableBufferPointer<ThreadSlot>
  /// Exact fixed handle-table storage allocated for this process. The hosted
  /// composition preallocates the table at process creation, so every slot's
  /// storage is kernel memory whether or not a handle currently occupies it.
  var handleTableStorageBytes: UInt64 {
    UInt64(cells.count) * UInt64(MemoryLayout<HandleCell>.stride)
  }
  /// Fixed process execution, thread-table and job-membership storage. Like
  /// the handle table, this storage is allocated with the process and cannot
  /// move or shrink.
  var executionMetadataStorageBytes: UInt64 {
    UInt64(threadSlots.count) * UInt64(MemoryLayout<ThreadSlot>.stride)
      + UInt64(MemoryLayout<ProcessExecution>.stride)
      + UInt64(MemoryLayout<JobMember>.stride)
  }
  deinit { cells.deinitialize() }
  func withHandles<R>(_ tree: borrowing JobTree, _ body: (inout HandleTable) -> R) -> R? {
    execution.pointee.withHandles(tree: tree, body)
  }
  func withHandlesWriter<R>(_ body: (inout HandleTable) -> R) -> R {
    execution.pointee.withHandlesWriter(body)
  }
  var handleReader: HandleReadView { execution.pointee.handleReader }
  func span(_ address: UInt64, count: UInt64) -> UnsafeMutableRawBufferPointer? {
    if count == 0 { return .init(start: nil, count: 0) }
    for buffer in buffers where address >= buffer.address {
      let offset = address - buffer.address
      if offset <= UInt64(buffer.count), count <= UInt64(buffer.count) - offset {
        return .init(rebasing: buffer.bytes[Int(offset)..<Int(offset + count)])
      }
    }
    return nil
  }
}

final class HostedThreadRegistration {
  let header: UnsafeMutablePointer<ObjectHeader>
  let process: TarwindProcessID
  var terminated = false
  var exitCode: Int64?
  /// Current scheduling decision records, mirroring what the heart enforces:
  /// the base class and, for realtime threads, the admitted policy. Thread.info
  /// reports these once the objectInfo topic is wired.
  var qos: UInt32 = 0
  var realtimePolicy: (period: UInt64, computation: UInt64, constraint: UInt64)?
  /// CPU nanoseconds frozen after the machine thread stops. A missing sample
  /// means the host died before its final accounting could be captured.
  var finalCpuTime: UInt64?
  /// The owning process object's koid, captured at registration: the process
  /// record can be reaped while thread handles still borrow observer
  /// authority, and Thread.info keeps reporting the identity regardless.
  var processKoid: UInt64 = 0
  init(header: UnsafeMutablePointer<ObjectHeader>, process: TarwindProcessID) {
    self.header = header
    self.process = process
  }
}

final class PendingCall {
  let id: TarwindContinuationID
  let process: TarwindProcessID
  let threadID: TarwinThreadID
  let ticket: SleepTicket
  let object: UnsafePointer<ObjectHeader>?
  let mask: UInt32
  let name: UInt64
  let completionAddress: UInt64?
  let completionCapacity: UInt32?
  var isPortWait: Bool { completionAddress != nil }
  /// Thread.sleep waits ride the address queue on a private never-woken key;
  /// their timeout is the success path, unlike every other wait.
  var isSleep = false
  var timer: TimerKey?
  init(id: TarwindContinuationID, process: TarwindProcessID, threadID: TarwinThreadID,
    ticket: SleepTicket, object: UnsafePointer<ObjectHeader>?, mask: UInt32, name: UInt64,
    completionAddress: UInt64? = nil, completionCapacity: UInt32? = nil) {
    self.id = id; self.process = process; self.threadID = threadID; self.ticket = ticket
    self.object = object; self.mask = mask; self.name = name
    self.completionAddress = completionAddress; self.completionCapacity = completionCapacity
  }
}

final class WaitStorage {
  let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
  private let buckets = UnsafeMutablePointer<AddressBucket>.allocate(capacity: 16)
  private let sleepers = UnsafeMutablePointer<AddressSleeper>.allocate(capacity: 64)
  init() {
    for i in 0..<16 { (buckets + i).initialize(to: AddressBucket()) }
    for i in 0..<64 { (sleepers + i).initialize(to: AddressSleeper()) }
    queue.initialize(to: AddressQueue(buckets: .init(start: buckets, count: 16),
      sleepers: .init(start: sleepers, count: 64), pageBytes: 4096)!)
  }
  deinit {
    queue.deinitialize(count: 1); queue.deallocate()
    buckets.deinitialize(count: 16); buckets.deallocate()
    sleepers.deinitialize(count: 64); sleepers.deallocate()
  }
}
