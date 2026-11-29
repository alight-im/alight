#if !os(macOS)
import TarwinTaskProtocol
@testable import TarwinTaskTransport
import Testing

@Test func linuxTransportSurfaceFailsClosedAsUnsupported() {
  if case .failure(.unsupported) = TaskCommandTransport.call(.terminate, on: 1) {
  } else {
    Issue.record("unsupported transport did not fail closed")
  }
  #expect(throws: TaskTransportError.unsupported) {
    _ = try TaskSpawner.spawn(executable: "/bin/definitely-not-a-tarwin-task")
  }
  if case .failure(.unsupported) = TaskCheckIn.send(bootstrap: 1) {
  } else {
    Issue.record("unsupported check-in did not fail closed")
  }
  let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
  if case .failure(.unsupported) = task.suspendForTermination() {
  } else {
    Issue.record("unsupported task suspension did not fail closed")
  }
  #expect(task.threadCpuTime(kernelThreadID: 1) == .failure(.unsupported))
  if case .failure(.unsupported) = task.requestTermination() {
  } else {
    Issue.record("unsupported task termination did not fail closed")
  }
  #expect(task.reapIfExited() == .failure(.unsupported))
}
#endif
