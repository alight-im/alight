import TarwinBoot
import TarwinUpdate
import TarwinUpdateLive
import Testing

/// The service manager's process control, recording the order restarts use
/// and refusing the services a case names.
struct RestartControl: UpdateSystemServiceControl {
  let count: Int
  var stops: [Int] = []
  var starts: [Int] = []
  var refusedStops: [Int] = []
  var failedStarts: [Int] = []

  var systemServiceCount: Int { count }

  mutating func stopForUpdate(_ service: Int) -> Bool {
    stops.append(service)
    return !refusedStops.contains(service)
  }

  mutating func startFromSystemSnapshot(_ service: Int) -> Bool {
    starts.append(service)
    return !failedStarts.contains(service)
  }
}

private func makeRestart(
  services: Int, memory: UnsafeMutableRawBufferPointer
) -> SystemServiceRestart<RestartControl>? {
  guard let storage = SystemServiceRestartStorage(services: services, memory: memory)
  else { return nil }
  return SystemServiceRestart(control: RestartControl(count: services), storage: storage)
}

@Suite struct ServiceRestartTests {
  @Test func aRestartMovesEveryServiceToTheCurrentSnapshotInDependencyOrder() {
    let base = digest("service base")
    let target = digest("service target")
    let bytes = SystemServiceRestartStorage.bytes(services: 3)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    var manager = makeRestart(services: 3, memory: memory)!
    var snapshots = LiveSnapshots(bootRoot: base)
    var retired = RetiredSnapshots()
    for service in 0..<3 {
      #expect(manager.adoptRunningService(service, binding: snapshots.bindNewProcess()))
    }
    #expect(snapshots.activate(target) == .activated(retired: nil))

    #expect(manager.restartServices(&snapshots, retired: &retired))
    #expect(manager.control.stops == [2, 1, 0])
    #expect(manager.control.starts == [0, 1, 2])
    for service in 0..<3 {
      let binding = manager.binding(of: service)
      #expect(binding != nil)
      #expect(binding.flatMap { snapshots.root(of: $0) } == target)
    }
    #expect(retired.count == 1)
    #expect(retired[0] == base)
  }

  @Test func aServiceThatWillNotStopKeepsItsOldBindingWhileTheOthersRestart() {
    let base = digest("refused base")
    let target = digest("refused target")
    let bytes = SystemServiceRestartStorage.bytes(services: 3)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    var manager = makeRestart(services: 3, memory: memory)!
    manager.control.refusedStops = [1]
    var snapshots = LiveSnapshots(bootRoot: base)
    var retired = RetiredSnapshots()
    for service in 0..<3 {
      #expect(manager.adoptRunningService(service, binding: snapshots.bindNewProcess()))
    }
    #expect(snapshots.activate(target) == .activated(retired: nil))

    #expect(!manager.restartServices(&snapshots, retired: &retired))
    #expect(manager.control.stops == [2, 1, 0])
    #expect(manager.control.starts == [0, 2])
    #expect(manager.binding(of: 1).flatMap { snapshots.root(of: $0) } == base)
    #expect(manager.binding(of: 0).flatMap { snapshots.root(of: $0) } == target)
    #expect(manager.binding(of: 2).flatMap { snapshots.root(of: $0) } == target)
    #expect(retired.count == 0)
  }

  @Test func aStoppedServiceThatDoesNotStartStaysStoppedAndTheRestStillRun() {
    let base = digest("lost base")
    let target = digest("lost target")
    let bytes = SystemServiceRestartStorage.bytes(services: 3)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    var manager = makeRestart(services: 3, memory: memory)!
    manager.control.failedStarts = [1]
    var snapshots = LiveSnapshots(bootRoot: base)
    var retired = RetiredSnapshots()
    for service in 0..<3 {
      #expect(manager.adoptRunningService(service, binding: snapshots.bindNewProcess()))
    }
    #expect(snapshots.activate(target) == .activated(retired: nil))

    #expect(!manager.restartServices(&snapshots, retired: &retired))
    #expect(manager.control.starts == [0, 1, 2])
    #expect(manager.serviceState(of: 1) == .stopped)
    #expect(manager.binding(of: 1) == nil)
    #expect(manager.binding(of: 0).flatMap { snapshots.root(of: $0) } == target)
    #expect(manager.binding(of: 2).flatMap { snapshots.root(of: $0) } == target)
    #expect(retired.count == 1)
    #expect(retired[0] == base)
  }

  @Test func adoptionRejectsADuplicateOrUnknownServiceWithoutConsumingItsBinding() {
    let root = digest("adoption")
    let bytes = SystemServiceRestartStorage.bytes(services: 1)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    var manager = makeRestart(services: 1, memory: memory)!
    var snapshots = LiveSnapshots(bootRoot: root)
    let binding = snapshots.bindNewProcess()
    #expect(manager.adoptRunningService(0, binding: binding))
    #expect(!manager.adoptRunningService(0, binding: snapshots.bindNewProcess()))
    #expect(!manager.adoptRunningService(1, binding: snapshots.bindNewProcess()))
    // The one adopted service restarts normally even while the processes
    // whose adoption was rejected keep their own live uses of the snapshot.
    var retired = RetiredSnapshots()
    #expect(manager.restartServices(&snapshots, retired: &retired))
    #expect(snapshots.root(of: binding) == root)
  }
}
