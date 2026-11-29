import Foundation
import TarwinABI
import TarwinMM
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

/// One kernel-visible Memory object: a window onto an object in the shared
/// memory-object space. Root objects have base 0; slices carry the window
/// they were minted with. Several kernel records can share one space object
/// (a Shared slice and its parent), so the space object is destroyed only
/// when the last record referencing it dies. Contiguous backing is genuinely
/// unsupported in the hosted harness: the memory space is constructed without
/// a contiguous reserve, so entitled creation fails honestly with OutOfMemory
/// rather than fabricating contiguity the arena does not have.
final class HostedMemoryObject {
  let space: MemoryObjectHandle
  var base: UInt64 = 0
  var length: UInt64
  let options: UInt32
  let ownerProcess: TarwindProcessID
  /// A slice is a window onto backing it does not own; it is never resizable,
  /// even at window offset zero, because resizing would reach the parent's
  /// storage rather than the window.
  var isSlice = false
  init(space: MemoryObjectHandle, length: UInt64, options: UInt32, owner: TarwindProcessID) {
    self.space = space
    self.length = length
    self.options = options
    ownerProcess = owner
  }
}

extension KernelState {
  static let memoryPageSize: UInt64 = 16384
  static let memorySpacePages = 1024
  static let memoryObjectCapacity = 128
  static let memoryObjectPageCapacity = 1024

  /// Recompute one process's exact job footprint: hosted task space plus the
  /// visible length of every memory object the process still owns. Charging
  /// visible length is the conservative reading of the job memory limit;
  /// committed-byte refinement belongs to the pressure work.
  func rechargeFootprint(_ owner: TarwindProcessID, _ record: KernelProcess) -> Bool {
    var bytes: UInt64 = record.hosted?.space.footprint ?? 0
    for object in memoryObjects.values where object.ownerProcess == owner {
      bytes &+= object.length
    }
    return jobTree.pointee.resizeFootprint(record.execution.pointee.member, to: bytes)
  }

  /// Destroy the space object once the last kernel record referencing it is
  /// gone. The caller removes the dying record from memoryObjects first, so
  /// the remaining-record scan is exact.
  func releaseMemorySpaceObject(_ space: MemoryObjectHandle) {
    if !memoryObjects.values.contains(where: { $0.space.slot == space.slot }) {
      _ = memorySpace.destroy(space)
    }
  }

  /// Retire hook: the header behind a memory object is dead. The record
  /// disappears with it and the owner job's footprint drops.
  func retireMemoryObject(koid: UInt64) {
    guard let object = memoryObjects.removeValue(forKey: koid) else { return }
    releaseMemorySpaceObject(object.space)
    if let record = processes[object.ownerProcess] {
      _ = rechargeFootprint(object.ownerProcess, record)
    }
  }
}

extension CallContext: MemoryObjectContext {
  var memoryPageSize: UInt64 { KernelState.memoryPageSize }

  /// Resolve a memory handle with the needed rights to its kernel record.
  private enum MemoryLookup {
    case found(HostedMemoryObject)
    case failed(MemoryObjectOutcome)
  }

  private func memoryRecord(_ handle: UInt64, need: UInt64) -> MemoryLookup {
    switch process.handleReader.pinWithinEpoch(handle, kind: TarwinKind.memory, need: need) {
    case .invalidHandle: return .failed(.invalidHandle)
    case .wrongType: return .failed(.wrongType)
    case .accessDenied: return .failed(.accessDenied)
    case .found(let grant):
      let object = state.memoryObjects[grant.header.pointee.koid]
      grant.drop { state.retired.append($0) }
      if let object { return .found(object) }
      return .failed(.invalidHandle)
    }
  }

  /// Mint the object header and install it in the caller's table. On install
  /// failure the freshly created space object is destroyed before the header
  /// reference is dropped, so no storage leaks.
  private func publishMemoryObject(_ object: HostedMemoryObject, created: Bool)
    -> MemoryObjectOutcome
  {
    guard let header = ObjectHeader(
      source: state.source, ownerJob: process.execution.pointee.job.id,
      kind: TarwinKind.memory, maximumRights: TarwinRights.defaultCreated | TarwinRights.map)
    else { return .outOfMemory }
    let stored = state.arena.store(consume header)
    state.headers.append(stored)
    let installed = process.withHandlesWriter { table -> UInt64? in
      if case .installed(let name) = table.install(
        UnsafePointer(stored), rights: stored.pointee.maximumRights)
      { return name }
      return nil
    }
    guard let name = installed else {
      state.headers.removeAll { $0 == stored }
      if stored.pointee.release() == .destroy { state.retired.append(UnsafePointer(stored)) }
      if created { _ = state.memorySpace.destroy(object.space) }
      return .quotaExceeded
    }
    state.memoryObjects[stored.pointee.koid] = object
    return .handle(name)
  }

  /// Undo a just-published object whose quota charge failed: close the caller
  /// handle, which retires the header and runs the ordinary retire path.
  private func rollbackPublication(_ name: UInt64) {
    _ = process.withHandlesWriter { table in
      table.close(name) { state.retired.append($0) }
    }
    state.drainRetired()
  }

  func memoryCreate(size: UInt64, options: UInt32) -> MemoryObjectOutcome {
    if options & 0x2 != 0 {
      if let entitlements = process.launchEntitlements, !entitlements.contains("tessera.driver") {
        return .notEntitled
      }
      // The hosted harness wires no contiguous reserve into the memory space,
      // so contiguity genuinely cannot be backing-guaranteed here; the object
      // must not be silently downgraded to anonymous.
      return .outOfMemory
    }
    guard let space = state.memorySpace.create(
      kind: .anonymous, pages: Int(size / KernelState.memoryPageSize))
    else { return .outOfMemory }
    let object = HostedMemoryObject(space: space, length: size, options: options, owner: id)
    let outcome = publishMemoryObject(object, created: true)
    if case .handle(let name) = outcome {
      guard let record = state.processes[id], state.rechargeFootprint(id, record) else {
        rollbackPublication(name)
        return .quotaExceeded
      }
    }
    return outcome
  }

  func memoryResize(memory: UInt64, size: UInt64) -> MemoryObjectOutcome {
    let object: HostedMemoryObject
    switch memoryRecord(memory, need: TarwinRights.manage) {
    case .failed(let failure): return failure
    case .found(let found): object = found
    }
    guard !object.isSlice, object.options & 0x1 != 0 else { return .invalidArgument }
    guard state.memorySpace.resize(object.space, pages: Int(size / KernelState.memoryPageSize))
    else { return .busy }
    object.length = size
    if let record = state.processes[id] { _ = state.rechargeFootprint(id, record) }
    return .ok
  }

  func memorySlice(parent: UInt64, offset: UInt64, length: UInt64, options: UInt32)
    -> MemoryObjectOutcome
  {
    let parentObject: HostedMemoryObject
    switch memoryRecord(parent, need: TarwinRights.duplicate) {
    case .failed(let failure): return failure
    case .found(let found): parentObject = found
    }
    guard length != 0, offset <= parentObject.length, length <= parentObject.length - offset
    else { return .outOfRange }
    let spaceHandle: MemoryObjectHandle
    let created: Bool
    if options == 0 {
      spaceHandle = parentObject.space
      created = false
    } else {
      guard let cloned = state.memorySpace.clone(parentObject.space) else { return .outOfMemory }
      spaceHandle = cloned
      created = true
    }
    let object = HostedMemoryObject(
      space: spaceHandle, length: length, options: parentObject.options, owner: id)
    object.base = parentObject.base + offset
    object.isSlice = true
    let outcome = publishMemoryObject(object, created: created)
    if case .handle(let name) = outcome {
      guard let record = state.processes[id], state.rechargeFootprint(id, record) else {
        rollbackPublication(name)
        return .quotaExceeded
      }
    }
    return outcome
  }

  func memoryRead(memory: UInt64, offset: UInt64, into: UInt64, count: UInt64) -> MemoryObjectOutcome {
    let object: HostedMemoryObject
    switch memoryRecord(memory, need: TarwinRights.read) {
    case .failed(let failure): return failure
    case .found(let found): object = found
    }
    guard offset <= object.length, count <= object.length - offset else { return .outOfRange }
    guard count != 0 else { return .ok }
    guard let span = process.span(into, count: count) else { return .invalidArgument }
    return state.memorySpace.read(object.space, offset: Int(object.base + offset), into: span)
      ? .ok : .outOfMemory
  }

  func memoryWrite(memory: UInt64, offset: UInt64, from: UInt64, count: UInt64) -> MemoryObjectOutcome {
    let object: HostedMemoryObject
    switch memoryRecord(memory, need: TarwinRights.write) {
    case .failed(let failure): return failure
    case .found(let found): object = found
    }
    guard offset <= object.length, count <= object.length - offset else { return .outOfRange }
    guard count != 0 else { return .ok }
    guard let span = process.span(from, count: count) else { return .invalidArgument }
    return state.memorySpace.write(
      object.space, offset: Int(object.base + offset), from: UnsafeRawBufferPointer(span))
      ? .ok : .outOfMemory
  }
}
