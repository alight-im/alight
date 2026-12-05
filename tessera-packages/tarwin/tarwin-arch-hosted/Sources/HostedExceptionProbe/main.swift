import CHostDarwin
import Darwin
import TarwinArchHosted

if CommandLine.arguments.contains("--fault-only") {
  th_deliberate_fault()
  _exit(7)
}
if CommandLine.arguments.contains("--remote-terminate") {
  try runRemoteTerminationProbe()
  exit(0)
}
if CommandLine.arguments.contains("--restore") {
  try runExceptionRestorationProbe()
  exit(0)
}

struct Sink: HostExceptionSink {
  let terminate: Bool
  func taskTerminationFinished(_ exception: HostException, status: Int32) {
    if status != KERN_SUCCESS || exception.handlingError != KERN_SUCCESS { _exit(3) }
  }
  func handle(_ exception: HostException) -> HostExceptionDisposition {
    guard exception.kind == .badAccess, exception.faultAddress == 0x1000,
      exception.pc != 0, exception.sp != 0, exception.x.count == 29,
      exception.thread.port != 0, exception.thread.threadID != 0
    else { _exit(2) }
    let message = Array("EXC_BAD_ACCESS faultAddress=0x1000 registers=29 threadID=\(exception.thread.threadID)\n".utf8)
    message.withUnsafeBytes { _ = write(STDOUT_FILENO, $0.baseAddress, $0.count) }
    if terminate { return .terminate }
    var state = exception.state
    state.pc += 4
    return .resume(state)
  }
}

let exceptions = try HostExceptionPort(sink: Sink(terminate: CommandLine.arguments.contains("--terminate")))
let thread = mach_thread_self()
try exceptions.install(thread: thread)
mach_port_deallocate(mach_task_self_, thread)
withExtendedLifetime(exceptions) { th_deliberate_fault() }
print("resumed after fault")
exit(0)

private func copiedBadAccessHandler(target: mach_port_t, taskScope: Bool) -> mach_port_t {
  var handler: mach_port_t = 0
  let result = th_exception_copy_handler(target, exception_mask_t(EXC_MASK_BAD_ACCESS), taskScope ? 1 : 0, &handler)
  guard result == KERN_SUCCESS else { _exit(4) }
  return handler
}

private func expectBadAccessHandler(target: mach_port_t, taskScope: Bool, expected: mach_port_t, code: Int32) {
  let handler = copiedBadAccessHandler(target: target, taskScope: taskScope)
  if handler != MACH_PORT_NULL { mach_port_deallocate(mach_task_self_, handler) }
  guard handler == expected else { _exit(code) }
}

private func runExceptionRestorationProbe() throws {
  let prior = try HostPort.receive()
  let priorSend = try prior.makeSend()
  let thread = mach_thread_self()
  let priorInstalled = withExtendedLifetime(priorSend) {
    th_exception_install_mask(thread, priorSend.rawName, 0, exception_mask_t(EXC_MASK_BAD_ACCESS))
  }
  guard priorInstalled == KERN_SUCCESS else { _exit(5) }
  expectBadAccessHandler(target: thread, taskScope: false, expected: prior.rawName, code: 6)

  let explicit = try HostExceptionPort(sink: Sink(terminate: false))
  try explicit.install(thread: thread)
  expectBadAccessHandler(target: thread, taskScope: false, expected: explicit.rawName, code: 7)
  try explicit.uninstall(thread: thread)
  expectBadAccessHandler(target: thread, taskScope: false, expected: prior.rawName, code: 8)

  do {
    let automatic = try HostExceptionPort(sink: Sink(terminate: false))
    try automatic.install(thread: thread)
    expectBadAccessHandler(target: thread, taskScope: false, expected: automatic.rawName, code: 9)
    withExtendedLifetime(automatic) {}
  }
  expectBadAccessHandler(target: thread, taskScope: false, expected: prior.rawName, code: 10)

  let priorTask = try HostPort.receive()
  let priorTaskSend = try priorTask.makeSend()
  let task = mach_task_self_
  let priorTaskInstalled = withExtendedLifetime(priorTaskSend) {
    th_exception_install_mask(task, priorTaskSend.rawName, 1, exception_mask_t(EXC_MASK_BAD_ACCESS))
  }
  guard priorTaskInstalled == KERN_SUCCESS else { _exit(11) }
  expectBadAccessHandler(target: task, taskScope: true, expected: priorTask.rawName, code: 12)

  let explicitTask = try HostExceptionPort(sink: Sink(terminate: false))
  try explicitTask.install(task: task)
  expectBadAccessHandler(target: task, taskScope: true, expected: explicitTask.rawName, code: 13)
  try explicitTask.uninstall(task: task)
  expectBadAccessHandler(target: task, taskScope: true, expected: priorTask.rawName, code: 14)

  do {
    let automaticTask = try HostExceptionPort(sink: Sink(terminate: false))
    try automaticTask.install(task: task)
    expectBadAccessHandler(target: task, taskScope: true, expected: automaticTask.rawName, code: 15)
    withExtendedLifetime(automaticTask) {}
  }
  expectBadAccessHandler(target: task, taskScope: true, expected: priorTask.rawName, code: 16)

  _ = th_exception_install_mask(thread, mach_port_t(MACH_PORT_NULL), 0, exception_mask_t(EXC_MASK_BAD_ACCESS))
  _ = th_exception_install_mask(task, mach_port_t(MACH_PORT_NULL), 1, exception_mask_t(EXC_MASK_BAD_ACCESS))
  mach_port_deallocate(mach_task_self_, thread)
  withExtendedLifetime(prior) {}
  withExtendedLifetime(priorTask) {}
  print("exception port restoration confirmed")
}
