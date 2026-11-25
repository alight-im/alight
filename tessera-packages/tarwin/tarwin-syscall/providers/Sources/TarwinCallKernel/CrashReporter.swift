import TarwinObject
import TarwinSync
import TarwinObjectCalls
import TarwinSyscall

/// What `Crash.setReporter` asks of the rest of the kernel (LibTessera 20.2).
public protocol CrashReporterMachine: CallMachine {
  /// Whether `process` may register a crash reporter: its image's signed
  /// note grants `tessera.debug.crash` and its job's ceiling keeps it
  /// (Tarwin §9.5). The name is not one of section 25.4's, so it sets no bit
  /// of the process's mask and is answered by the exact-name query on the
  /// note. Called with no lock held.
  func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool
}

extension KernelTaskContext: CrashReporterContext where M: CrashReporterMachine {
  /// `Crash.setReporter`: the channel named by `name` in the caller's table,
  /// held with Write, becomes the calling process's crash reporter in place
  /// of the one it had. The handle is resolved before the entitlement is
  /// asked, as every call that names an object does. A kernel with no
  /// exception space bound and a process that is already terminating are
  /// `badState`: nothing is left to report. A full record pool is
  /// `outOfMemory`.
  ///
  /// One handle lookup in the read epoch and one hashed insertion; the cost
  /// does not grow with the reporters or lanes other processes hold.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the lookup runs in the object space's read epoch and the
  // channel is followed only while the grant holds its reference.
  public mutating func registerCrashReporter(named name: UInt64) -> CrashReporterLookup {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let pinned = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: TarwinRights.write)
    }
    switch consume pinned {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      var result = CrashReporterLookup.notEntitled
      if unsafe machine.permitsCrashReporter(of: process) {
        result = .badState
        if let exceptions = unsafe tasks.pointee.exceptions {
          switch unsafe exceptions.pointee.bindReporter(
            ofProcess: process.pointee.header, to: grant.header, machine: machine)
          {
          case .bound: result = .registered
          case .exhausted: result = .outOfMemory
          // The grant holds the channel live, so it is neither gone nor of
          // another kind: what is left is the process terminating.
          case .badState, .handlerGone, .notAChannel: result = .badState
          }
        }
      }
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return result
    }
  }
}
