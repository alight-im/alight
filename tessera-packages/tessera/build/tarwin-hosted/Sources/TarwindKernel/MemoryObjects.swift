import Foundation
import TarwinABI
import TarwinMM
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

/// Per-process user address space decision records. In the hosted harness no
/// guest page tables exist — the task host owns real translation — so these
/// records are exactly what tarwin-mm defines them as: the decision metadata
/// the memory call surface validates map/unmap/protect/reserve against.
final class UserSpaceBox {
  let space: UnsafeMutablePointer<UserAddressSpace>
  private let mappingsBuf: UnsafeMutableBufferPointer<MappingRecord>
  private let reservationsBuf: UnsafeMutableBufferPointer<ReservationRecord>
  init?() {
    let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 128)
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 32)
    guard let value = UserAddressSpace(
      mappings: mappings, reservations: reservations, architecture: .aarch64, userBits: 47)
    else {
      mappings.deallocate()
      reservations.deallocate()
      return nil
    }
    space = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    space.initialize(to: consume value)
    mappingsBuf = mappings
    reservationsBuf = reservations
  }
  /// Exact fixed address-space decision storage allocated for the process.
  /// The hosted harness has no guest page tables; these records are still
  /// real kernel metadata owned by the process for its whole lifetime.
  var decisionStorageBytes: UInt64 {
    UInt64(MemoryLayout<UserAddressSpace>.stride)
      + UInt64(mappingsBuf.count) * UInt64(MemoryLayout<MappingRecord>.stride)
      + UInt64(reservationsBuf.count) * UInt64(MemoryLayout<ReservationRecord>.stride)
  }
  deinit {
    space.deinitialize(count: 1)
    space.deallocate()
    mappingsBuf.deallocate()
    reservationsBuf.deallocate()
  }
}

extension KernelState {
  static let memoryPageSize: UInt64 = 16384
  static let memorySpacePages = 1024
  static let memoryObjectCapacity = 128
  static let memoryObjectPageCapacity = 1024
  static let memoryBindingCapacity = 256

  /// Header retirement does not end mappings or shared-slice ownership.
  func retireMemoryObject(koid: UInt64) {
      memoryComposition.retireBinding(koid)
    memoryComposition.reclaimRetiredBindings { memoryComposition.objects.destroy($0) }
  }

  /// Process exit drops address-space ownership independently of handles.
  func retireMemoryMappings(of process: KernelProcess) {
    guard let space = process.userSpace else { return }
    space.space.pointee.drainMappings { object, bytes in
      if memoryComposition.isInternalObject(object) {
        memoryComposition.noteInternalUnmapped(object, bytes: bytes)
      } else if let koid = memoryComposition.koid(forObject: object) {
        memoryComposition.noteUnmapped(koid, bytes: bytes)
      }
    }
    for candidate in memoryComposition.internalCleanupCandidates() {
      // Hosted file backing is not yet exposed, so internal objects here are
      // anonymous private clones and have no pager retention to release.
      guard candidate.backing == nil, memoryComposition.objects.destroy(candidate.object) else {
        continue
      }
      memoryComposition.clearInternalObject(candidate.object)
    }
    memoryComposition.reclaimRetiredBindings { memoryComposition.objects.destroy($0) }
  }

  /// Whole-object byte copy for kernel consumers. nil when the koid is not a
  /// live memory object or backing restoration fails.
  func readMemoryObjectBytes(koid: UInt64) -> [UInt8]? {
    guard let object = memoryComposition.object(forKoid: koid),
      let info = memoryComposition.objects.info(object)
    else { return nil }
    let count = info.pages * Int(KernelState.memoryPageSize)
    var bytes = [UInt8](repeating: 0, count: count)
    let ok = bytes.withUnsafeMutableBytes {
      memoryComposition.objects.read(object, offset: 0, into: $0)
    }
    return ok ? bytes : nil
  }

  /// Create a memory object holding exact bytes (page-rounded, zero-padded)
  /// and mint its kernel object header without installing any handle.
  /// Startup-entry assembly installs the header into the child's staging table
  /// with narrowed rights. On any failure nothing leaks.
  func createMemoryObject(bytes: [UInt8], ownerJob: UInt64)
    -> UnsafePointer<ObjectHeader>?
  {
    let pageSize = Int(KernelState.memoryPageSize)
    let pages = max(1, (bytes.count + pageSize - 1) / pageSize)
    guard let object = memoryComposition.objects.create(kind: .anonymous, pages: pages)
    else { return nil }
    let written = bytes.withUnsafeBytes {
      memoryComposition.objects.write(object, offset: 0, from: $0)
    }
    guard written else {
      _ = memoryComposition.objects.destroy(object)
      return nil
    }
    guard let header = ObjectHeader(
      source: source, ownerJob: ownerJob,
      kind: TarwinKind.memory, maximumRights: TarwinRights.defaultCreated | TarwinRights.map)
    else {
      _ = memoryComposition.objects.destroy(object)
      return nil
    }
    let stored = arena.store(consume header)
    headers.append(stored)
    guard memoryComposition.bind(koid: stored.pointee.koid, object: object, options: 0)
    else {
      headers.removeAll { $0 == stored }
      if stored.pointee.release() == .destroy { retired.append(UnsafePointer(stored)) }
      _ = memoryComposition.objects.destroy(object)
      return nil
    }
    return UnsafePointer(stored)
  }
}

/// The kernel-side memory call context: handle-table access, entitlements,
/// fault-recoverable user copies, object minting and the caller's address
/// space, exactly the integration the lane's provider composes. One instance
/// per dispatched call; everything runs inside the kernel lock.
final class HostedMemoryCallContext: MemoryCallContext {
  let state: KernelState
  let process: KernelProcess

  init(state: KernelState, process: KernelProcess) {
    self.state = state
    self.process = process
  }

  var memory: MemoryComposition { state.memoryComposition }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    visit(process.handleReader)
  }

  /// The lane gates contiguous creation and cache-policy changes on the
  /// caller's effective entitlement bits. Hosted entitlements are string
  /// sets; tessera.driver is the bit-carrying entitlement here, and
  /// unrestricted kernel authority (a nil set) carries every bit.
  func callerEntitlements() -> UInt64 {
    guard let entitlements = process.launchEntitlements else { return .max }
    return entitlements.contains("tessera.driver") ? .max : 0
  }

  // User copies are fault-recoverable and go through the same hosted-task or
  // test-buffer translation every other provider uses.
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    guard bytes >= 0 else { return nil }
    if bytes == 0 { return [] }
    if let hosted = process.hosted {
      guard let data = try? hosted.space.copyIn(at: address, count: bytes), data.count == bytes
      else { return nil }
      return Array(data)
    }
    guard let span = process.span(address, count: UInt64(bytes)) else { return nil }
    return Array(UnsafeRawBufferPointer(span))
  }

  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    if bytes.isEmpty { return true }
    if let hosted = process.hosted {
      let data = Data(bytes)
      return (try? hosted.space.copyOut(data, to: address)) != nil
    }
    guard let span = process.span(address, count: UInt64(bytes.count)) else { return false }
    bytes.withUnsafeBytes { source in
      span.copyMemory(from: source)
    }
    return true
  }

  /// Mint a memory kernel object and install a handle in the caller's table.
  /// The handle table's capacity failure is QuotaExceeded exactly as the lane
  /// documents.
  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    guard let header = ObjectHeader(
      source: state.source, ownerJob: process.execution.pointee.job.id,
      kind: TarwinKind.memory, maximumRights: TarwinRights.defaultCreated | TarwinRights.map)
    else { return nil }
    let stored = state.arena.store(consume header)
    state.headers.append(stored)
    let installed = process.withHandlesWriter { table -> UInt64? in
      if case .installed(let name) = table.install(
        UnsafePointer(stored), rights: rights)
      { return name }
      return nil
    }
    guard let name = installed else {
      state.headers.removeAll { $0 == stored }
      if stored.pointee.release() == .destroy { state.retired.append(UnsafePointer(stored)) }
      return nil
    }
    // The installed handle owns the reference; the creation reference must
    // not keep the object alive after its last handle closes.
    if stored.pointee.release() == .destroy { state.retired.append(UnsafePointer(stored)) }
    return (stored.pointee.koid, name)
  }

  func discardMintedMemory(_ handle: UInt64) -> Bool {
    process.withHandlesWriter { table in
      table.close(handle) { state.retired.append($0) }
    }
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {
    state.retired.append(object)
  }

  /// File-backed mappings fail closed in the hosted kernel: no File kernel
  /// objects exist here at all (the TRFS pager boundary is lane-blocked), so
  /// there is never a stable backing to acquire.
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
  func releaseFileBacking(_ backing: MemoryFileBacking) {}

  /// Private-map clones and their destruction carry the composition's
  /// compressed/swap ownership in the full kernel; the hosted harness wires
  /// neither compression nor swap, so the plain object-space operations are
  /// exactly the composition's ownership here.
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    state.memoryComposition.objects.clone(object)
  }
  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool {
    state.memoryComposition.objects.destroy(object)
  }

  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    body(process.userSpace!.space.pointee)
  }

  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    state.processes.values.contains { record in
      guard let space = record.userSpace else { return false }
      return space.space.pointee.objectRangeIsMapped(object, offset: offset, length: length)
    }
  }
}
