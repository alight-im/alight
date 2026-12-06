import Darwin
import Foundation
import TarwinKernelGate
import TarwindKernel
import Testing

private final class RegistrationTestHost: TarwindHost {
  func bootStage(_ name: String) {}
  func ready() {}
  func console(_ line: String) {}
  func panic(record: [UInt8]) { Issue.record("kernel panicked") }
}

@Test func registrationRefusesInvalidAndDuplicateEndpoints() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let kernel = try Tarwind.boot(.init(
    diskPath: directory.appendingPathComponent("disk").path,
    systemImagePath: directory.appendingPathComponent("image").path,
    panicRecordPath: directory.appendingPathComponent("panic").path,
    taskExecutablePath: ""), host: RegistrationTestHost())
  defer { kernel.shutdown() }
  let service = try HostedSystemCallGate(kernel: kernel, launchHooks: HostedKernelLaunchHooks())
  defer { service.close() }
  #expect(service.workerCount == max(1, ProcessInfo.processInfo.activeProcessorCount))
  let workerDeadline = Date().addingTimeInterval(5)
  while service.runningWorkerCount < service.workerCount && Date() < workerDeadline {
    Thread.sleep(forTimeInterval: 0.001)
  }
  #expect(service.runningWorkerCount == service.workerCount)
  let process = kernel.createKernelProcess(name: "registration-test")
  let otherProcess = kernel.createKernelProcess(name: "registration-other")

  var gate: mach_port_t = 0
  try #require(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &gate) == KERN_SUCCESS)
  defer { dropRegistrationReceive(gate) }
  var otherGate: mach_port_t = 0
  try #require(
    mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &otherGate) == KERN_SUCCESS)
  defer { dropRegistrationReceive(otherGate) }

  expectRegistrationFailure(.invalidEndpoint) {
    try service.register(process: process, gateReceive: 0, pid: getpid())
  }
  try service.register(process: process, gateReceive: gate, pid: getpid())
  #expect(service.isRegistered(process: process))
  #expect(service.waitingCount(for: process) == 0)

  expectRegistrationFailure(.duplicateProcess) {
    try service.register(process: process, gateReceive: otherGate, pid: getpid())
  }
  expectRegistrationFailure(.duplicateGatePort) {
    try service.register(process: otherProcess, gateReceive: gate, pid: getpid())
  }
  expectRegistrationFailure(.duplicateTask) {
    try service.register(process: otherProcess, gateReceive: otherGate, pid: getpid())
  }
  #expect(!service.isRegistered(process: otherProcess))

  service.close()
  #expect(service.runningWorkerCount == 0)
  #expect(!service.isRegistered(process: process))
}

private func expectRegistrationFailure(
  _ expected: HostedSystemCallGateError, _ body: () throws -> Void
) {
  do {
    try body()
    Issue.record("gate registration unexpectedly succeeded")
  } catch {
    #expect(error as? HostedSystemCallGateError == expected)
  }
}

private func dropRegistrationReceive(_ port: mach_port_t) {
  _ = mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
}
