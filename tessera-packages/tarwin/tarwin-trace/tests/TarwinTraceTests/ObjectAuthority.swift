import TarwinObject
import TarwinSyscall
import Testing

@testable import TarwinTrace

private func performanceAuthorityObject(
  _ source: borrowing KoidSource
) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(
    to: ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!)
  return pointer
}

@Test func performanceSessionResourceAuthorityIsExactAndCannotBeWidened() {
  let ids = KoidSource()
  let debug = performanceAuthorityObject(ids)
  let probe = performanceAuthorityObject(ids)
  defer {
    for object in [debug, probe] {
      #expect(object.pointee.release() == .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
    }
  }
  let storage = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
    capacity: TarwinResourceKind.kindCount)
  storage.initialize(repeating: ResourceSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var directory = ResourceDirectory(slots: storage) else {
    Issue.record("resource directory rejected empty storage")
    return
  }
  #expect(directory.register(debug.pointee, kind: .debug) == .created)
  #expect(directory.register(probe.pointee, kind: .probe) == .created)

  let wrongRejected: Bool
  switch createSystemPerformanceSession(
    TarwinCall.performanceSessionCreate, 99, 7,
    debugResource: probe.pointee, resources: directory)
  {
  case .none: wrongRejected = true
  case .some: wrongRejected = false
  }
  #expect(wrongRejected)

  guard
    let system = createSystemPerformanceSession(
      TarwinCall.performanceSessionCreate, 99, 7,
      debugResource: debug.pointee, resources: directory)
  else {
    Issue.record("debug resource did not authorize system session")
    return
  }
  #expect(system.scope == .system && system.owner == 7)

  guard
    let process = createOwnedPerformanceSession(
      TarwinCall.performanceSessionCreate, .process, 99, 7, 7)
  else {
    Issue.record("owner did not authorize process session")
    return
  }
  #expect(process.scope == .process && process.target == 99)

  let systemRejected: Bool
  switch createOwnedPerformanceSession(
    TarwinCall.performanceSessionCreate, .system, 99, 7, 7)
  {
  case .none: systemRejected = true
  case .some: systemRejected = false
  }
  #expect(systemRejected)

  let ownerRejected: Bool
  switch createOwnedPerformanceSession(
    TarwinCall.performanceSessionCreate, .process, 99, 8, 7)
  {
  case .none: ownerRejected = true
  case .some: ownerRejected = false
  }
  #expect(ownerRejected)
}
