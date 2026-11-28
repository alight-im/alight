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
      let adopted = manager.adoptRunningService(service, binding: snapshots.bindNewProcess())
      #expect(adopted)
    }
    #expect(snapshots.activate(target) == .activated(retired: nil))

    let restarted = manager.restartServices(&snapshots, retired: &retired)
    #expect(restarted)
    let stops = manager.control.stops
    let starts = manager.control.starts
    #expect(stops == [2, 1, 0])
    #expect(starts == [0, 1, 2])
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
      let adopted = manager.adoptRunningService(service, binding: snapshots.bindNewProcess())
      #expect(adopted)
    }
    #expect(snapshots.activate(target) == .activated(retired: nil))

    let restarted = manager.restartServices(&snapshots, retired: &retired)
    #expect(!restarted)
    let stops = manager.control.stops
    let starts = manager.control.starts
    #expect(stops == [2, 1, 0])
    #expect(starts == [0, 2])
    let one = manager.binding(of: 1)
    #expect(one.flatMap { snapshots.root(of: $0) } == base)
    let zero = manager.binding(of: 0)
    #expect(zero.flatMap { snapshots.root(of: $0) } == target)
    let two = manager.binding(of: 2)
    #expect(two.flatMap { snapshots.root(of: $0) } == target)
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
      let adopted = manager.adoptRunningService(service, binding: snapshots.bindNewProcess())
      #expect(adopted)
    }
    #expect(snapshots.activate(target) == .activated(retired: nil))

    let restarted = manager.restartServices(&snapshots, retired: &retired)
    #expect(!restarted)
    let starts = manager.control.starts
    #expect(starts == [0, 1, 2])
    let state = manager.serviceState(of: 1)
    #expect(state == .stopped)
    let lost = manager.binding(of: 1)
    #expect(lost == nil)
    let zero = manager.binding(of: 0)
    #expect(zero.flatMap { snapshots.root(of: $0) } == target)
    let two = manager.binding(of: 2)
    #expect(two.flatMap { snapshots.root(of: $0) } == target)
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
    let adopted = manager.adoptRunningService(0, binding: binding)
    #expect(adopted)
    let duplicate = manager.adoptRunningService(0, binding: snapshots.bindNewProcess())
    #expect(!duplicate)
    let unknown = manager.adoptRunningService(1, binding: snapshots.bindNewProcess())
    #expect(!unknown)
    // The one adopted service restarts normally even while the processes
    // whose adoption was rejected keep their own live uses of the snapshot.
    var retired = RetiredSnapshots()
    let restarted = manager.restartServices(&snapshots, retired: &retired)
    #expect(restarted)
    #expect(snapshots.root(of: binding) == root)
  }
}
