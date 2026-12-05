import Darwin
import Foundation
import TarwinABI
import TarwinArchHosted
import TarwinHostedGate
import TarwinHostedImage
import TarwinKernelGate
import TarwinSyscall
import TarwinTaskProtocol
import TarwinTaskTransport
import TarwindKernel
import Testing

private final class TestHost: TarwindHost {
  func bootStage(_ name: String) {}
  func ready() {}
  func console(_ line: String) {}
  func panic(record: [UInt8]) { Issue.record("kernel panicked") }
}

@Test func spawnedTaskTrapsWaitsInKernelAndReadsTLSAfterReply() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let executable = try taskExecutable()
  let service = try HostedSystemCallGate.boot(.init(
    diskPath: directory.appendingPathComponent("disk").path,
    systemImagePath: directory.appendingPathComponent("image").path,
    panicRecordPath: directory.appendingPathComponent("panic").path,
    taskExecutablePath: executable), host: TestHost(), devices: HostDeviceRegistry())
  defer { service.kernel.shutdown() }
  defer { service.close() }
  let kernel = service.kernel
  let hooks = service.hooks
  let process = kernel.createKernelProcess(name: "hosted-trap-test")
  var create = TarwinCallRegisters(number: TarwinCall.eventCreate)
  guard case .completed(let event) = kernel.gate.call(process: process, registers: &create),
    event.status == 0 else { Issue.record("event creation failed"); return }

  let page = TaskWindow.pageSize
  let text = TaskWindow.base
  let veneer = text + page
  let data = veneer + page
  let stack = data + 2 * page - 16
  let tcb = data + 128
  let scratchValue: UInt64 = 0x1020_3040_5060_7080
  let image = try HostedTrapRewrite.rewrite(text: [
    0xd53b_d053,  // mrs x19, tpidr_el0
    0xf900_0293,  // str x19, [x20]
    0xd400_0001,  // svc #0
    0xf900_0680,  // str x0, [x20, #8]
    0xf900_0a82,  // str x2, [x20, #16]
    0xd53b_d055,  // mrs x21, tpidr_el0
    0xf900_0e95,  // str x21, [x20, #24]
    0xf900_1291,  // str x17, [x20, #32]
    0xd400_1001,  // unlisted svc #0x80; must never reach XNU
  ], at: text, listedTraps: [text + 8], veneersAt: veneer)

  let task = try service.spawn(process: process, executable: executable)

  func command(_ command: TaskCommand, entry: mach_port_t = 0) throws {
    try #require(try task.command(command, memoryEntry: entry, timeout: 2_000).get().status == KERN_SUCCESS)
  }
  try mapCode(image.text, at: text, page: page, command: command)
  try mapCode(image.veneers, at: veneer, page: page, command: command)

  var local: mach_vm_address_t = 0
  var dataSize = page * 2
  try #require(mach_vm_allocate(mach_task_self_, &local, dataSize, VM_FLAGS_ANYWHERE) == KERN_SUCCESS)
  defer { _ = mach_vm_deallocate(mach_task_self_, local, dataSize) }
  var dataEntry: mach_port_t = 0
  let rw = VM_PROT_READ | VM_PROT_WRITE
  try #require(mach_make_memory_entry_64(mach_task_self_, &dataSize, local, rw, &dataEntry, 0) == KERN_SUCCESS)
  defer { _ = mach_port_deallocate(mach_task_self_, dataEntry) }
  try command(.map(TaskMapping(
    address: data, length: dataSize, offset: 0, protection: UInt32(rw), copy: false)), entry: dataEntry)
  let report = try #require(UnsafePointer<UInt64>(bitPattern: UInt(local)))
  try command(.createThread(id: 1, entry: text, argument: 0, stack: stack, tls: tcb))
  let kernelThreadID = try task.threadIdentity(id: 1).get()
  hooks.enroll(process, image.gateTrapSites, [kernelThreadID: 1])
  var registers = InlineArray<31, UInt64>(repeating: 0)
  registers[0] = event.first
  registers[1] = 8
  registers[2] = .max
  registers[16] = TarwinCall.objectWait
  registers[17] = scratchValue
  registers[20] = data
  try command(.setThreadState(id: 1, state: TaskThreadState(
    registers: registers, stack: stack, pc: text, cpsr: 0)))
  try command(.resumeThread(id: 1))

  // The gate must have parked the thread in the kernel before the test signals;
  // otherwise this would only exercise a wait that happened to complete at entry.
  try #require(waitUntil(2) { report[0] == tcb })
  try #require(waitUntil(2) { service.waitingCount(for: process) == 1 })
  #expect(report[2] & 8 == 0)
  var signal = TarwinCallRegisters(number: TarwinCall.objectSignal, arguments: CallRegisters(event.first, 8))
  guard case .completed(let result) = kernel.gate.call(process: process, registers: &signal),
    result.status == 0 else { Issue.record("event signal failed"); return }

  // Completion is pumped by the composed gate service rather than by this test.
  try #require(waitUntil(2) { report[2] & 8 == 8 })
  try #require(waitUntil(4) { !kernel.containsProcess(process) })
  try #require(waitUntil(2) { !service.isRegistered(process: process) })
  #expect(report[1] == 0)
  #expect(report[3] == tcb)
  #expect(report[4] == scratchValue)
}

private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if condition() { return true }
    usleep(1_000)
  }
  return condition()
}

private func mapCode(
  _ words: [UInt32], at address: UInt64, page: UInt64,
  command: (TaskCommand, mach_port_t) throws -> Void
) throws {
  var local: mach_vm_address_t = 0
  try #require(mach_vm_allocate(mach_task_self_, &local, page, VM_FLAGS_ANYWHERE) == KERN_SUCCESS)
  defer { _ = mach_vm_deallocate(mach_task_self_, local, page) }
  let destination = try #require(UnsafeMutableRawPointer(bitPattern: UInt(local)))
  words.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
  sys_icache_invalidate(destination, Int(page))
  let rx = VM_PROT_READ | VM_PROT_EXECUTE
  try #require(mach_vm_protect(mach_task_self_, local, page, 0, rx) == KERN_SUCCESS)
  var length = page
  var entry: mach_port_t = 0
  try #require(mach_make_memory_entry_64(mach_task_self_, &length, local, rx, &entry, 0) == KERN_SUCCESS)
  defer { _ = mach_port_deallocate(mach_task_self_, entry) }
  try command(.map(TaskMapping(
    address: address, length: length, offset: 0, protection: UInt32(rx), copy: false)), entry)
}

private func taskExecutable() throws -> String {
  var image = Dl_info()
  try #require(dladdr(#dsohandle, &image) != 0)
  let name = try #require(image.dli_fname)
  var directory = URL(fileURLWithPath: String(cString: name)).deletingLastPathComponent()
  while directory.path != "/" {
    let executable = directory.appendingPathComponent("tarwin-task").path
    if FileManager.default.isExecutableFile(atPath: executable) { return executable }
    directory.deleteLastPathComponent()
  }
  throw CocoaError(.fileNoSuchFile)
}
