import CHostDarwin
import Darwin
import Foundation
import TarwinArchHosted

private struct ProbeError: Error {
  let operation: String
  let code: Int32
}

/// The callback and the probe's main thread share results under the condition.
private final class RemoteSink: HostExceptionSink, @unchecked Sendable {
  private let condition = NSCondition()
  private var willTerminate = false
  private var result: (HostException.Kind, UInt64, Int32, Int32, Bool)?

  func handle(_ exception: HostException) -> HostExceptionDisposition {
    .terminate
  }

  func taskWillTerminate(_ exception: HostException) {
    condition.lock()
    willTerminate = true
    condition.unlock()
  }

  func taskTerminationFinished(_ exception: HostException, status: Int32) {
    condition.lock()
    result = (exception.kind, exception.thread.threadID, status, exception.handlingError, willTerminate)
    condition.signal()
    condition.unlock()
  }

  func wait() -> (HostException.Kind, UInt64, Int32, Int32, Bool)? {
    condition.lock()
    defer { condition.unlock() }
    let deadline = Date().addingTimeInterval(3)
    while result == nil && condition.wait(until: deadline) {}
    return result
  }
}

func runRemoteTerminationProbe() throws {
  let sink = RemoteSink()
  let exceptions = try HostExceptionPort(sink: sink)
  let send = try exceptions.makeSend()
  var attributes: posix_spawnattr_t?
  var status = posix_spawnattr_init(&attributes)
  guard status == 0 else { throw ProbeError(operation: "spawn attributes", code: status) }
  defer { posix_spawnattr_destroy(&attributes) }
  status = posix_spawnattr_setexceptionports_np(
    &attributes, exception_mask_t(EXC_MASK_BAD_ACCESS), send.rawName,
    EXCEPTION_DEFAULT | Int32(bitPattern: MACH_EXCEPTION_CODES), ARM_THREAD_STATE64)
  guard status == 0 else { throw ProbeError(operation: "exception port", code: status) }

  var child: pid_t = 0
  status = withExtendedLifetime(send) {
    CommandLine.arguments[0].withCString { path in
      "--fault-only".withCString { mode in
        var arguments: [UnsafeMutablePointer<CChar>?] = [
          UnsafeMutablePointer(mutating: path), UnsafeMutablePointer(mutating: mode), nil,
        ]
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        return posix_spawn(&child, path, nil, &attributes, &arguments, &environment)
      }
    }
  }
  guard status == 0 else { throw ProbeError(operation: "spawn faulting child", code: status) }
  var reaped = false
  defer {
    if !reaped {
      kill(child, SIGKILL)
      while waitpid(child, nil, 0) == -1 && errno == EINTR {}
    }
  }

  guard let completion = sink.wait() else {
    throw ProbeError(operation: "termination callback timed out", code: ETIMEDOUT)
  }
  guard completion.0 == .badAccess, completion.1 != 0 else {
    throw ProbeError(operation: "exception identity", code: KERN_FAILURE)
  }
  guard completion.2 == KERN_SUCCESS else {
    throw ProbeError(operation: "termination callback", code: completion.2)
  }
  guard completion.3 == KERN_SUCCESS else {
    throw ProbeError(operation: "exception handling", code: completion.3)
  }
  guard completion.4 else {
    throw ProbeError(operation: "pre-termination callback missing", code: KERN_FAILURE)
  }
  var childStatus: Int32 = 0
  var waited: pid_t
  repeat { waited = waitpid(child, &childStatus, 0) } while waited == -1 && errno == EINTR
  guard waited == child else { throw ProbeError(operation: "reap child", code: errno) }
  reaped = true
  guard childStatus != 0 else { throw ProbeError(operation: "child survived fault", code: childStatus) }
  print("remote task termination confirmed")
}
