import Darwin
import Foundation
import TarwinABI
import TarwinGateTransport
import TarwinHostedGate
import TarwinKernelGate
import TarwinSyscall
import TarwindKernel
import Testing

private final class BenchHost: TarwindHost {
  func bootStage(_ name: String) {}
  func ready() {}
  func console(_ line: String) {}
  func panic(record: [UInt8]) { Issue.record("kernel panicked") }
}

/// One booted hosted kernel shared by the benchmark's batches. The batch
/// harness below replaces the gate endpoint and dispatcher every time, so
/// population setup never measures process or kernel creation.
private final class GateBenchmarkKernel {
  let directory: URL
  let kernel: Tarwind
  let process: TarwindProcessID

  init() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    kernel = try Tarwind.boot(.init(
      diskPath: directory.appendingPathComponent("disk").path,
      systemImagePath: directory.appendingPathComponent("image").path,
      panicRecordPath: directory.appendingPathComponent("panic").path,
      taskExecutablePath: ""), host: BenchHost())
    process = kernel.createKernelProcess(name: "gate-benchmark")
  }

  deinit {
    kernel.shutdown()
    try? FileManager.default.removeItem(at: directory)
  }

  /// Nanoseconds of one batch of authorize + dispatch operations. Every
  /// measured call is submitted through the split-phase transport first and
  /// received by the real port-set boundary, but submission is outside the
  /// timed region; the measured region is exactly the gate's single-use
  /// authorization and kernel dispatch edge. Authorization is repeated after
  /// each dispatch so the outstanding-authorization population is the same
  /// at every measured operation.
  func batch(population: Int, rounds: Int) throws -> Double {
    var gate: mach_port_t = 0
    try #require(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &gate) == KERN_SUCCESS)
    defer { dropBenchmarkReceive(gate) }
    try #require(mach_port_insert_right(
      mach_task_self_, gate, gate, UInt32(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS)
    defer { _ = mach_port_deallocate(mach_task_self_, gate) }
    let ports = try GatePortSet()
    try #require(ports.insert(gate) == KERN_SUCCESS)
    defer { _ = ports.remove(gate) }
    let dispatch = KernelGateDispatch(gate: kernel.gate, process: process, port: gate, pid: getpid())
    defer { dispatch.close() }

    let fillers = max(0, population - rounds)
    if fillers != 0 {
      for thread in 1...fillers {
        try #require(dispatch.authorizeTrap(GateRequest(
          threadID: UInt64(thread), number: TarwinCall.timeRead, arguments: CallRegisters())))
      }
    }

    var calls: [ReceivedGateCall] = []
    var replyPorts: [mach_port_t] = []
    calls.reserveCapacity(rounds)
    replyPorts.reserveCapacity(rounds)
    defer {
      for port in replyPorts { dropBenchmarkReceive(port) }
    }
    for round in 0..<rounds {
      let thread = UInt64(fillers + round + 1)
      var replyPort: mach_port_t = 0
      try #require(
        mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &replyPort) == KERN_SUCCESS)
      replyPorts.append(replyPort)
      let request = GateRequest(
        threadID: thread, number: TarwinCall.timeRead, arguments: CallRegisters())
      try #require(dispatch.authorizeTrap(request))
      try GateClient.send(request, on: gate, replyPort: replyPort, timeout: 1_000).get()
      calls.append(try ports.receive(timeout: 1_000).get())
    }

    let start = Self.nanoseconds()
    for call in calls {
      guard dispatch.dispatch(call) == .replied else {
        Issue.record("a measured time read was not completed")
        return .infinity
      }
      try #require(dispatch.authorizeTrap(call.request))
    }
    return Double(Self.nanoseconds() - start) / Double(rounds)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
}

private func dropBenchmarkReceive(_ port: mach_port_t) {
  _ = mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
}

/// The verified trap edge must stay direct however many unrelated threads
/// are authorized at once: authorization, validation and kernel dispatch are
/// dictionary operations, never scans of the outstanding call population.
@Test func authorizedDispatchCostDoesNotGrowWithOutstandingAuthorizations() throws {
  let kernel = try GateBenchmarkKernel()
  func measure(_ population: Int) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      do { best = min(best, try kernel.batch(population: population, rounds: 256)) }
      catch {
        Issue.record("gate benchmark batch failed: \(error)")
        return .infinity
      }
    }
    return best
  }

  _ = measure(256)
  let small = measure(256)
  let large = measure(4096)
  print("gate authorize+dispatch: \(small) ns at 256 authorizations, \(large) ns at 4096")
  #expect(large < small * 4)
}
