#if os(macOS)
import CHostDarwin
import Darwin
import Foundation

/// The editable AArch64 user registers exposed by the hosted exception boundary.
public struct HostExceptionState: Sendable {
  public var pc: UInt64
  public var sp: UInt64
  public var x: [UInt64]
  /// Requires exactly x0 through x28; invalid resumed states terminate the faulting task.
  public init(pc: UInt64, sp: UInt64, x: [UInt64]) {
    self.pc = pc
    self.sp = sp
    self.x = x
  }
}

/// The port is borrowed only during the sink callback; threadID is the stable kernel identity.
public struct HostThreadIdentity: Sendable {
  public let port: UInt32
  public let threadID: UInt64
}

/// A decoded Mach exception with its two 64-bit codes and faulting register state.
public struct HostException: Sendable {
  /// Exception numbers match XNU's public EXC_* constants.
  public enum Kind: Int32, Sendable {
    case unknown = 0, badAccess = 1, badInstruction = 2, arithmetic = 3, software = 5
    case breakpoint = 6, guardViolation = 12
  }
  public let kind: Kind
  /// The original XNU exception number, including unrecognized numbers.
  public let rawKind: Int32
  public let code: UInt64
  public let subcode: UInt64
  public let faultAddress: UInt64
  public let state: HostExceptionState
  public let thread: HostThreadIdentity
  /// A Mach state/identity operation failure, or zero when decoding succeeded.
  public let handlingError: Int32
  public var pc: UInt64 { state.pc }
  public var sp: UInt64 { state.sp }
  public var x: [UInt64] { state.x }
}

/// A synchronous disposition applied before replying to the faulting thread.
public enum HostExceptionDisposition: Sendable {
  case resume(HostExceptionState)
  case terminate
}

/// Receives faults on the exception worker; termination kills the faulting task, not just its thread.
public protocol HostExceptionSink: Sendable {
  func handle(_ exception: HostException) -> HostExceptionDisposition
  /// Called before the host attempts to terminate the faulting task, even if decoding or resume fails.
  func taskWillTerminate(_ exception: HostException)
  /// Called after the host attempts to terminate the faulting task.
  func taskTerminationFinished(_ exception: HostException, status: Int32)
}

extension HostExceptionSink {
  public func taskWillTerminate(_ exception: HostException) {}
}

private final class ExceptionLoop: @unchecked Sendable {
  let port: HostPort
  private let control: HostPort
  private let controlSend: HostPort
  private let receiveSet: HostPortSet
  let sink: any HostExceptionSink
  private let lock = NSLock()
  private var stopped = false
  private var wakePosted = false
  init(sink: any HostExceptionSink) throws {
    port = try HostPort.receive()
    control = try HostPort.receive()
    controlSend = try control.makeSend()
    receiveSet = try HostPortSet()
    self.sink = sink
    try receiveSet.insert(port)
    try receiveSet.insert(control)
  }
  func stop() {
    lock.lock()
    let wake = !stopped
    if wake {
      stopped = true
      // The control port has its own queue, so a flood of exception requests
      // cannot crowd out shutdown. A nonblocking send is required because the
      // worker itself may be the thread releasing the service.
      let empty = UnsafeRawBufferPointer(start: nil, count: 0)
      wakePosted = (try? HostMachTransport.sendSimple(payload: empty,
        id: 0, to: controlSend, timeoutMilliseconds: 0)) != nil
    }
    lock.unlock()
  }
  private static func decode(_ event: th_exception) -> HostException {
    let kind = HostException.Kind(rawValue: event.kind) ?? .unknown
    let registers = withUnsafeBytes(of: event.x) { Array($0.bindMemory(to: UInt64.self)) }
    return HostException(kind: kind, rawKind: event.kind, code: event.code, subcode: event.subcode,
      faultAddress: event.fault_address,
      state: HostExceptionState(pc: event.pc, sp: event.sp, x: registers),
      thread: HostThreadIdentity(port: event.thread_port, threadID: event.thread_id),
      handlingError: event.handling_error)
  }

  private func receiveOnce(
    receiveName: UInt32, controlName: UInt32, timeoutMilliseconds: UInt32
  ) -> Int32 {
    th_exception_receive(receiveName, controlName, timeoutMilliseconds, { context, raw in
      guard let context, let raw else { return 0 }
      let loop = Unmanaged<ExceptionLoop>.fromOpaque(context).takeUnretainedValue()
      let exception = ExceptionLoop.decode(raw.pointee)
      guard exception.kind != .unknown else { return 0 }
      switch loop.sink.handle(exception) {
      case .terminate: return 0
      case .resume(let state):
        guard state.x.count == 29 else { return 0 }
        raw.pointee.pc = state.pc
        raw.pointee.sp = state.sp
        withUnsafeMutableBytes(of: &raw.pointee.x) { bytes in
          let words = bytes.bindMemory(to: UInt64.self)
          for i in 0..<29 { words[i] = state.x[i] }
        }
        return 1
      }
    }, { context, raw in
      guard let context, let raw else { return }
      let loop = Unmanaged<ExceptionLoop>.fromOpaque(context).takeUnretainedValue()
      loop.sink.taskWillTerminate(ExceptionLoop.decode(raw.pointee))
    }, { context, raw, status in
      guard let context, let raw else { return }
      let loop = Unmanaged<ExceptionLoop>.fromOpaque(context).takeUnretainedValue()
      let exception = ExceptionLoop.decode(raw.pointee)
      loop.sink.taskTerminationFinished(exception, status: status)
    }, Unmanaged.passUnretained(self).toOpaque())
  }

  private func drainAccepted() {
    while true {
      // Restoration has already cut over new faults. A short empty-read
      // timeout lets exception sends that were in flight during the cutover
      // arrive without turning shutdown into a fixed polling delay.
      let result = receiveOnce(receiveName: receiveSet.rawName, controlName: 0, timeoutMilliseconds: 1)
      if result != 0 { return }
    }
  }

  func run() {
    while true {
      lock.lock()
      let done = stopped && !wakePosted
      lock.unlock()
      if done { return }
      let result = receiveOnce(
        receiveName: receiveSet.rawName, controlName: control.rawName, timeoutMilliseconds: 100)
      if result == th_exception_timeout_code() { continue }
      if result == th_exception_stop_code() {
        drainAccepted()
        return
      }
      if result != 0 { return }
    }
  }
}

private struct HostExceptionInstallationKey: Hashable {
  let target: UInt32
  let task: Bool
}

private final class HostExceptionInstallation {
  var state: th_exception_port_state
  init(state: th_exception_port_state) { self.state = state }
}

/// Owns an EXCEPTION_DEFAULT/MACH_EXCEPTION_CODES receive loop with ARM_THREAD_STATE64 decoding.
/// Installations capture heterogeneous prior exception ports and restore them exactly once.
/// Releasing the service restores active installations before synchronously draining accepted requests.
public final class HostExceptionPort: @unchecked Sendable {
  private let loop: ExceptionLoop
  private let worker: HostThread
  private let installationsLock = NSLock()
  private var installations: [HostExceptionInstallationKey: HostExceptionInstallation] = [:]
  /// A borrowed receive name suitable for transfer as a send right to a cooperating task host.
  public var rawName: UInt32 { loop.port.rawName }
  /// Starts an exception worker; the sink must never synchronously wait for the faulting thread.
  public init(sink: any HostExceptionSink) throws {
    let loop = try ExceptionLoop(sink: sink)
    self.loop = loop
    worker = try HostCPU().startWorker(name: "tarwin.exceptions") { loop.run() }
  }
  /// Creates an owned send right for installation by a cooperating task host.
  public func makeSend() throws -> HostPort { try loop.port.makeSend() }
  /// Installs on a borrowed task port after capturing every prior handler this service replaces.
  public func install(task: UInt32) throws {
    try install(target: task, taskScope: true, operation: "task exception port")
  }
  /// Installs on a borrowed thread port, primarily for isolated runtime/probe threads.
  public func install(thread: UInt32) throws {
    try install(target: thread, taskScope: false, operation: "thread exception port")
  }
  /// Restores the handlers captured by the task installation.
  public func uninstall(task: UInt32) throws {
    try uninstall(target: task, taskScope: true, operation: "task exception restore")
  }
  /// Restores the handlers captured by the thread installation.
  public func uninstall(thread: UInt32) throws {
    try uninstall(target: thread, taskScope: false, operation: "thread exception restore")
  }

  private func install(target: UInt32, taskScope: Bool, operation: String) throws {
    installationsLock.lock()
    defer { installationsLock.unlock() }
    let key = HostExceptionInstallationKey(target: target, task: taskScope)
    guard installations[key] == nil else { throw HostError(operation, code: EEXIST) }
    var state = th_exception_port_state()
    let send = try makeSend()
    let result = withExtendedLifetime(send) {
      th_exception_install_save(target, send.rawName, taskScope ? 1 : 0, &state)
    }
    guard result == KERN_SUCCESS else { throw HostError(operation, code: result) }
    installations[key] = HostExceptionInstallation(state: state)
  }

  private func uninstall(target: UInt32, taskScope: Bool, operation: String) throws {
    installationsLock.lock()
    defer { installationsLock.unlock() }
    let key = HostExceptionInstallationKey(target: target, task: taskScope)
    guard let installation = installations.removeValue(forKey: key) else {
      throw HostError(operation, code: ENOENT)
    }
    let result = th_exception_restore_saved(&installation.state)
    guard result == KERN_SUCCESS else { throw HostError(operation, code: result) }
  }

  deinit {
    installationsLock.lock()
    let pending = Array(installations.values)
    installations.removeAll()
    installationsLock.unlock()
    // Restore first so new faults rejoin the prior handler chain. The control
    // wake then stops acceptance, and the worker drains already delivered
    // requests before it exits.
    for installation in pending { _ = th_exception_restore_saved(&installation.state) }
    loop.stop()
    if !worker.isCurrent { worker.waitUntilFinished() }
  }
}
#endif
