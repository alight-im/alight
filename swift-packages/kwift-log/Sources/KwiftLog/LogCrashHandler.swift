import CKwiftLogCrash
import Foundation

/// Records a crash in the process's spool from inside the dying process
/// (docs: Logging, Crash capture).
///
/// Once installed, `SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGTRAP`, `SIGFPE` and
/// `SIGABRT` (every Swift trap, memory fault and abort) write a crash frame
/// to the spool, synchronize it, and pass the signal on to the handler that
/// was installed before (the Swift backtracer, or the default action and its
/// core dump). The frame holds the signal, its code, the fault address, the
/// time and, on Linux, the Swift runtime's fatal error message, read from
/// the runtime's own buffer. The handler itself is C and async-signal-safe;
/// everything it needs is reserved here.
public enum LogCrashHandler {
  /// Installs the handler, writing crash frames to `spool`. Installing
  /// again (for another spool) only redirects the frames.
  public static func install(spool: LogSpool) throws {
    let code = spool.withDescriptor { descriptor in
      kwiftlog_crash_install(descriptor, spool.source.incarnation)
    }
    guard code == 0 else { throw LogSpoolError.system(operation: "sigaction", path: spool.directory.path, code: code) }
  }
}
