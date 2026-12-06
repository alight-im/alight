import Foundation
import TarwinABI
import TarwinLaunchKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

func perOperation(_ rounds: Int, _ body: () -> Void) -> Double {
  let start = DispatchTime.now().uptimeNanoseconds
  body()
  return Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds)
}

/// A launch must not cost more as the pool grows or as more requests wait
/// in it, and its cost in the handles it carries must be linear.
final class LaunchBenchmarks: XCTestCase {
  /// One launch, taken and answered, in a small pool and in one 512 times
  /// larger whose other records all hold waiting requests.
  func testALaunchBesideManyWaitingRequestsBenchmark() {
    var costs: [Double] = []
    for records in [4, 2048] {
      let host = Host(records: records, perProcess: UInt32(records), portSlots: records + 8)
      var world = LaunchTests.World(host, launcherHandles: records + 16)
      let rights =
        TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.duplicate
        | TarwinRights.transfer
      let processObject = host.make(TarwinKind.process)
      let channelObject = host.make(TarwinKind.channel)
      // Fill the pool but for one record, and take those so the list of
      // unanswered requests is long too.
      var held: [UInt64] = []
      for _ in 0..<records - 1 {
        XCTAssertEqual(world.parent.launch(world.executable.name).code, 0)
        held.append(world.launcher.next(world.resource).request!.handle(tag: 14)!)
      }
      let rounds = 2_000
      var failures = 0
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            if world.parent.launch(world.executable.name).code != 0 { failures += 1 }
            guard let request = world.launcher.next(world.resource).request else {
              failures += 1
              continue
            }
            _ = world.launcher.handles.invoke(TarwinCall.handleClose, [request.entries[0].handle])
            let process = world.launcher.install(processObject, rights: rights)
            let channel = world.launcher.install(
              channelObject, rights: TarwinRights.read | TarwinRights.transfer)
            let answered = world.launcher.complete(
              world.resource, request.id, process: process, channel: channel)
            guard answered.first == 1, let completion = host.take() else {
              failures += 1
              continue
            }
            _ = world.parent.handles.invoke(TarwinCall.handleClose, [completion.result0])
            _ = world.parent.handles.invoke(TarwinCall.handleClose, [completion.result1])
          }
        })
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(held.count, records - 1)
      print("LaunchBenchmarks launch, take and answer, pool of \(records): \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// Terminating a parent settles its own launch chain. In particular it
  /// must not scan a long queue of requests belonging to other parents: the
  /// queue can be as wide as the machine's launch traffic while termination
  /// remains proportional to the records it actually settles.
  func testTerminationCancellationBesideOtherParentsBenchmark() {
    var costs: [Double] = []
    for records in [8, 2048] {
      var samples: [Double] = []
      for _ in 0..<3 {
        let host = Host(records: records, perProcess: UInt32(records), portSlots: records + 8)
        var world = LaunchTests.World(host, launcherHandles: 32)
        var other = Caller(host, memory: 16_384)
        let otherExecutable = other.object(
          TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)
        for index in 0..<records - 2 {
          XCTAssertEqual(
            other.launch(otherExecutable.name, name: "other\(index)").code, 0)
        }
        XCTAssertEqual(world.parent.launch(world.executable.name, name: "target").code, 0)
        samples.append(perOperation(1) { host.end(world.parent.process) })
        XCTAssertEqual(world.parent.process.pointee.pendingLaunches.load(ordering: .relaxed), 0)
      }
      costs.append(samples.min()!)
      print("LaunchBenchmarks terminate beside \(records - 2) other launches: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// A launch that gives its child the most handles a launch can carry.
  func testALaunchCarryingTheMostHandlesBenchmark() {
    let host = Host(records: 2, perProcess: 2)
    var parent = Caller(host, handles: 512, memory: 0)
    var launcher = Caller(host, handles: 512, memory: 8192)
    let resource = launcher.install(host.launchResource, rights: ResourceDirectory.maximumRights)
    let executable = parent.object(TarwinKind.node, rights: TarwinRights.read | TarwinRights.execute)
    let object = host.make(TarwinKind.memory)
    let rounds = 200
    var failures = 0
    var names = [UInt64](repeating: 0, count: 256)
    var total = 0.0
    for _ in 0..<rounds {
      for index in names.indices {
        names[index] = parent.install(object, rights: TarwinRights.read | TarwinRights.transfer)
      }
      let entries = names.enumerated().map {
        (tag: UInt32(4096 + $0.offset), rights: UInt32(0), handle: $0.element)
      }
      var request: Request?
      total += perOperation(1) {
        if parent.launch(executable.name, entries: entries).code != 0 { failures += 1 }
        request = launcher.next(resource).request
      }
      guard let request, request.entries.count == 257 else {
        failures += 1
        continue
      }
      for entry in request.entries {
        _ = launcher.handles.invoke(TarwinCall.handleClose, [entry.handle])
      }
      _ = launcher.complete(resource, request.id, status: 90)
      _ = host.take()
    }
    XCTAssertEqual(failures, 0)
    print("LaunchBenchmarks launch and take of 256 handles: \(total / Double(rounds)) ns")
    // Linear in the handles: well under ten microseconds a handle.
    XCTAssertLessThan(total / Double(rounds), 256 * 10_000)
  }
}

extension HandleCalls {
  mutating func invoke(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}
