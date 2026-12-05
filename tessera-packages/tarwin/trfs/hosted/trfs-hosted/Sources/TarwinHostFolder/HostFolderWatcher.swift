#if os(macOS)
import CoreServices
import Darwin
import Dispatch
#else
import Glibc
#endif
import Synchronization

/// Outside-change notification for one granted folder (ST-078). On macOS an
/// FSEvents stream watches the granted tree recursively; any batch of
/// events — creations, removals, renames, content or attribute changes at
/// any depth — raises one coalesced pending state, which the server reports
/// as the overflow record: the kernel's watches rescan rather than
/// reconstruct an ordering the host does not supply. Reporting overflow for
/// every change batch is the truthful answer of a server that cannot hold
/// every event: nothing is invented, and no change is ever dropped, because
/// the pending state is cleared only when a record is written into a share.
///
/// The stream's path is recovered from the granted descriptor with
/// F_GETPATH, so a folder handed over XPC as a bare descriptor is watched
/// exactly like one opened by name. Each event batch also writes one byte
/// to a nonblocking pipe; `wakeupFD` is the read end. The driving process
/// polls it beside the ring's wait and steps the server when it reads
/// bytes, so a parked watch completes promptly instead of waiting for
/// unrelated traffic. The pipe is a latency hint only: correctness never
/// depends on it, and a full pipe is not an error.
///
/// On Linux there is no truthful recursive watcher here yet, so creation
/// fails and the volume answers `unsupported` once, exactly as the wire
/// contract provides for a server with nothing outside the kernel's
/// mediation to report.
final class HostFolderWatcher: @unchecked Sendable {
  /// Read end of the wakeup pipe. Bytes appear once per outside-change
  /// batch; the driver drains it and steps the server.
  let wakeupFD: Int32
  private let writeFD: Int32
  private let state = Mutex((pending: false, batch: UInt64(0)))
  #if os(macOS)
  private var stream: FSEventStreamRef?
  private let queue = DispatchQueue(label: "trfs.host-folder-watch")
  #endif

  #if os(macOS)
  private static func path(of fd: Int32) -> String? {
    var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &bytes) == 0, let end = bytes.firstIndex(of: 0) else { return nil }
    return String(decoding: bytes[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }
  #endif

  init?(rootFD: Int32) {
    #if !os(macOS)
    // No truthful recursive watcher exists here yet: creation fails, and
    // the volume answers the watch request `unsupported` once, as the wire
    // contract provides for a server with nothing to report.
    return nil
    #endif
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return nil }
    writeFD = fds[1]
    wakeupFD = fds[0]
    for fd in fds {
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    _ = fcntl(writeFD, F_SETFL, O_NONBLOCK)
    #if os(macOS)
    guard let path = Self.path(of: rootFD) else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    let callback: FSEventStreamCallback = { stream, info, count, paths, flags, ids in
      guard let info else { return }
      let watcher = Unmanaged<HostFolderWatcher>.fromOpaque(info).takeUnretainedValue()
      watcher.raise()
    }
    var context = FSEventStreamContext()
    context.info = Unmanaged.passUnretained(self).toOpaque()
    // Since now: a volume reports only what changes while it is mounted.
    // The events themselves are never inspected — the answer is always the
    // overflow record — so no per-file or CF types flags are needed.
    // One path, as a CoreFoundation array, without a Foundation dependency:
    // the stream copies the paths it is given, so the array's elements need
    // no retain callbacks for the scope of this one call.
    let cfPath: CFString = path as CFString
    var element: UnsafeRawPointer? = UnsafeRawPointer(Unmanaged.passUnretained(cfPath).toOpaque())
    let paths = withUnsafeMutablePointer(to: &element) { raw in
      CFArrayCreate(nil, raw, 1, nil)
    }
    guard let paths else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    let created = FSEventStreamCreate(
      nil, callback, &context, paths,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
      FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
    guard let stream = created else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    self.stream = stream
    FSEventStreamSetDispatchQueue(stream, queue)
    FSEventStreamStart(stream)
    #endif
  }

  deinit {
    #if os(macOS)
    if let stream {
      // Invalidate before release: no callback runs after invalidation, so
      // the unretained context pointer cannot outlive the watcher.
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
    #endif
    close(wakeupFD)
    close(writeFD)
  }

  /// One outside-change batch, coalesced: raise the pending state and hint
  /// the driver. Runs on the stream's dispatch queue.
  private func raise() {
    state.withLock {
      $0.pending = true
      $0.batch += 1
    }
    var byte: UInt8 = 1
    // A full pipe only means the driver already holds a wakeup it has not
    // drained; the pending state carries the truth.
    _ = withUnsafePointer(to: &byte) { write(writeFD, $0, 1) }
  }

  /// Take the coalesced pending state. True exactly once per batch of
  /// outside changes since the last take, never losing a batch: a change
  /// that arrives while a record is being written raises the state again.
  func takeEvents() -> Bool {
    state.withLock { state in
      let raised = state.pending
      state.pending = false
      return raised
    }
  }

  /// The number of outside-change batches the host has reported since the
  /// stream started, monotonic and never consumed: a reader that observes
  /// the same count twice knows the host reported nothing in between, and
  /// a reader that observes it advance knows something may have changed.
  /// Non-consuming, so it can validate cached answers without disturbing
  /// the watch pending state.
  var batchCount: UInt64 { state.withLock { $0.batch } }
}
