import TarwinABI
import TarwinIPCServices

/// The test machine for the boot driver: fixed channel pairs, an event log
/// proving the ordering the spec requires, and a write transport binding
/// one peer end. Nothing here allocates in the operations under test; the
/// arrays are the host test's storage, standing in for the kernel's pinned
/// slabs.
final class BootHarness {
  struct Pair {
    var child: Int
    var peer: Int
  }

  enum Event: Equatable {
    case makePair
    case install(end: Int, process: UInt64)
    case reserve(end: Int, bytes: Int, handles: Int)
    case preflight(UInt64)
    case publish(end: Int, bytes: Int, handles: Int)
    case withdraw(end: Int)
    case releaseConsumed(endpoint: UInt64)
    case close(end: Int)
  }

  var events: [Event] = []
  var pairs: [Pair] = []
  var installed: [Int: UInt64] = [:]
  /// The messages published per end: bytes plus the handles they moved.
  var published: [Int: (bytes: [UInt8], handles: [UInt64])] = [:]
  var releasedConsumed: [UInt64] = []
  var closed: [Int] = []
  var nextEnd = 1
  var failInstall = false
  var failPairs = false
  var failReserve = false

  /// Handles the harness's authority accepts; the boot path uses the
  /// trivially-true closure, so this set is for the write-plan tests.
  var transferable: Set<UInt64> = []

  func makeIdentity() -> StartupIdentity {
    StartupIdentity(flags: 1, app: 7, process: 42, job: 9)!
  }
}

struct HarnessWriter: StartupWriteTransport {
  let harness: BootHarness
  let end: Int

  struct Reservation {
    let end: Int
    let bytes: Int
    let handles: Int
  }

  func reserve(byteCount: Int, handles: UnsafeBufferPointer<UInt64>) -> Reservation? {
    harness.events.append(.reserve(end: end, bytes: byteCount, handles: handles.count))
    guard !harness.failReserve else { return nil }
    return Reservation(end: end, bytes: byteCount, handles: handles.count)
  }

  func withdraw(_ reservation: Reservation) {
    harness.events.append(.withdraw(end: end))
  }

  func publish(
    _ reservation: Reservation, bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<UInt64>
  ) {
    harness.events.append(.publish(end: end, bytes: bytes.count, handles: handles.count))
    var copy: [UInt8] = []
    for index in bytes.indices { copy.append(bytes[index]) }
    var movedHandles: [UInt64] = []
    for index in handles.indices { movedHandles.append(handles[index]) }
    harness.published[end] = (copy, movedHandles)
  }
}

extension BootHarness: EarlyBootMachine {
  typealias End = Int
  typealias Write = HarnessWriter

  func makePair(for process: UInt64) -> (child: Int, peer: Int)? {
    events.append(.makePair)
    if failPairs { return nil }
    let child = nextEnd
    let peer = nextEnd + 1
    nextEnd += 2
    pairs.append(Pair(child: child, peer: peer))
    return (child, peer)
  }

  func koid(of end: Int) -> UInt64 {
    UInt64(end) &* 1_000_003 &+ 17
  }

  func writer(for peer: Int) -> HarnessWriter {
    HarnessWriter(harness: self, end: peer)
  }

  func installInitial(_ child: Int, of process: UInt64) -> Bool {
    events.append(.install(end: child, process: process))
    if failInstall { return false }
    installed[child] = process
    return true
  }

  func releaseConsumedEndpoint(_ endpoint: UInt64) {
    events.append(.releaseConsumed(endpoint: endpoint))
    releasedConsumed.append(endpoint)
  }

  func closeKernelEnd(_ end: Int) {
    events.append(.close(end: end))
    closed.append(end)
  }

  func closeKernelEndpoint(_ endpoint: UInt64) {
    for pair in pairs where koid(of: pair.peer) == endpoint {
      closeKernelEnd(pair.peer)
      return
    }
    preconditionFailure("terminal cleanup named an endpoint this harness never created")
  }
}

/// Storage helper: a pinned slab of slots plus the three bucket arrays, in
/// the shape the table's initializer demands.
struct TableStorage {
  let slots: UnsafeMutableBufferPointer<BootServiceSlot>
  let names: UnsafeMutableBufferPointer<Int32>
  let endpoints: UnsafeMutableBufferPointer<Int32>
  let processes: UnsafeMutableBufferPointer<Int32>

  init(count: Int) {
    slots = .allocate(capacity: count)
    slots.initialize(repeating: BootServiceSlot())
    names = .allocate(capacity: count)
    endpoints = .allocate(capacity: count)
    processes = .allocate(capacity: count)
  }

  func makeTable() -> BootServiceTable {
    BootServiceTable(
      slots: slots, nameBuckets: names, endpointBuckets: endpoints,
      processBuckets: processes)!
  }

  func destroy() {
    slots.deinitialize()
    slots.deallocate()
    names.deallocate()
    endpoints.deallocate()
    processes.deallocate()
  }
}

/// A service name as stable bytes for the duration of a test.
func nameBytes(_ string: String) -> UnsafeRawBufferPointer {
  let buffer = UnsafeMutableRawBufferPointer.allocate(
    byteCount: string.utf8.count, alignment: 1)
  string.withCString { pointer in
    UnsafeMutableRawBufferPointer(buffer)
      .copyMemory(from: UnsafeRawBufferPointer(start: pointer, count: string.utf8.count))
  }
  return UnsafeRawBufferPointer(buffer)
}
