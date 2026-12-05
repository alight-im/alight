import CHostDarwin
import Darwin
import Dispatch
import Foundation
import TarwinArchHosted

if CommandLine.arguments.contains("--fault-only") {
  th_deliberate_fault()
  _exit(7)
}
if CommandLine.arguments.contains("--usage-probe") {
  runUsageProbe()
}
if CommandLine.arguments.contains("--remote-terminate") {
  try runRemoteTerminationProbe()
  exit(0)
}
if CommandLine.arguments.contains("--hosted-launch-probe") {
  exit(runHostedLaunchProbe())
}
if CommandLine.arguments.contains("--restore") {
  try runExceptionRestorationProbe()
  exit(0)
}
if CommandLine.arguments.contains("--drain-release") {
  try runDrainReleaseProbe()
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


private final class DrainReleaseState: @unchecked Sendable {
  private let firstEntered = DispatchSemaphore(value: 0)
  private let openFirst = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var entries = 0
  private var completions = 0

  func enter() {
    lock.lock()
    entries += 1
    let first = entries == 1
    lock.unlock()
    if first {
      firstEntered.signal()
      openFirst.wait()
    }
  }

  func exit() {
    lock.lock()
    completions += 1
    lock.unlock()
  }

  func waitForFirstEntry() {
    firstEntered.wait()
  }

  func releaseFirst() {
    openFirst.signal()
  }

  func completionCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return completions
  }
}

private final class DrainReleaseServiceBox {
  var service: HostExceptionPort?
}

private struct DrainReleaseSink: HostExceptionSink {
  let state: DrainReleaseState

  func handle(_ exception: HostException) -> HostExceptionDisposition {
    guard exception.kind == .badAccess, exception.faultAddress == 0x1000,
      exception.handlingError == KERN_SUCCESS
    else { _exit(20) }
    state.enter()
    defer { state.exit() }
    var resumed = exception.state
    resumed.pc += 4
    return .resume(resumed)
  }

  func taskTerminationFinished(_ exception: HostException, status: Int32) {
    _exit(21)
  }
}

private func runDrainReleaseProbe() throws {
  let cpu = HostCPU()
  let state = DrainReleaseState()
  let expectedPrior = copiedBadAccessHandler(target: mach_task_self_, taskScope: true)
  defer {
    if expectedPrior != MACH_PORT_NULL { mach_port_deallocate(mach_task_self_, expectedPrior) }
  }
  let box = DrainReleaseServiceBox()
  box.service = try HostExceptionPort(sink: DrainReleaseSink(state: state))
  do {
    guard let installedService = box.service else { throw HostError("missing drain service", code: EINVAL) }
    try installedService.install(task: mach_task_self_)
  }

  let first = try cpu.startWorker(name: "tarwin.probe.first-fault") { th_deliberate_fault() }
  state.waitForFirstEntry()
  let second = try cpu.startWorker(name: "tarwin.probe.second-fault") { th_deliberate_fault() }

  // The first sink invocation owns the receive worker. Give the second fault
  // time to reach the exception queue, then release the service while another
  // worker opens the first sink after the release has had time to begin.
  usleep(100_000)
  let opener = try cpu.startWorker(name: "tarwin.probe.open-gate") {
    usleep(20_000)
    state.releaseFirst()
  }
  box.service = nil
  expectBadAccessHandler(target: mach_task_self_, taskScope: true, expected: expectedPrior, code: 23)
  guard state.completionCount() == 2 else { _exit(24) }
  opener.waitUntilFinished()
  first.waitUntilFinished()
  second.waitUntilFinished()
  guard state.completionCount() == 2 else { _exit(22) }
  print("exception release drain confirmed")
}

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

/// Spends observable user CPU while holding dirty resident pages through
/// exit, giving the parent's final wait accounting real work to report.
private func runUsageProbe() -> Never {
  let byteCount = 2 * 1024 * 1024
  var firstByte: UInt64 = 0
  if let allocation = malloc(byteCount) {
    let words = allocation.assumingMemoryBound(to: UInt64.self)
    let wordCount = byteCount / MemoryLayout<UInt64>.size
    for index in 0..<wordCount {
      words[index] = UInt64(index) &* 0x9e37_79b9_7f4a_7c15
    }
    var checksum: UInt64 = 0
    for index in 0..<wordCount {
      checksum = checksum &+ words[index]
    }
    firstByte = checksum
  }
  _exit(firstByte == UInt64.max ? 1 : 0)
}

/// Validates the exact launch environment of `HostProcess` without relying on
/// inherited output descriptors: every failure is a distinct process status,
/// and success proves the bootstrap right by sending an empty Mach message.
private func runHostedLaunchProbe() -> Int32 {
  let arguments = CommandLine.arguments
  guard arguments.count >= 4, let inheritedFD = Int32(arguments[2]),
    let messageID = Int32(arguments[3])
  else { return 30 }
  var failure: Int32 = 0
  for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
    if fcntl(descriptor, F_GETFD) != -1 || errno != EBADF { failure = 31 }
  }
  if failure == 0, fcntl(inheritedFD, F_GETFD) != -1 || errno != EBADF { failure = 32 }
  if failure == 0 && environ.pointee != nil { failure = 33 }
  if failure == 0 && th_signal_state_is_clean() == 0 { failure = 36 }

  var bootstrap: mach_port_t = 0
  guard task_get_special_port(mach_task_self_, TASK_BOOTSTRAP_PORT, &bootstrap) == KERN_SUCCESS,
    bootstrap != 0
  else { return 34 }
  var message = mach_msg_header_t()
  message.msgh_bits = UInt32(MACH_MSG_TYPE_COPY_SEND)
  message.msgh_size = mach_msg_size_t(MemoryLayout<mach_msg_header_t>.size)
  message.msgh_remote_port = bootstrap
  message.msgh_local_port = 0
  message.msgh_id = messageID
  let sent = mach_msg(&message, MACH_SEND_MSG, message.msgh_size, 0, 0, 0, 0)
  guard sent == KERN_SUCCESS else { return 35 }
  return failure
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
