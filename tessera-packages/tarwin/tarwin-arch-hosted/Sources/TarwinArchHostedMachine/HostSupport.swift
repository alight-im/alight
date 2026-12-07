#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A host mutex and condition variable pair. Timed waits use the host's
/// monotonic clock, so wall-clock adjustments never shorten or extend them.
final class HostMonitor: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let condition: UnsafeMutablePointer<pthread_cond_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    condition = .allocate(capacity: 1)
    condition.initialize(to: pthread_cond_t())
    var result = pthread_mutex_init(mutex, nil)
    precondition(result == 0, "host mutex")
    #if os(Linux)
      var attributes = pthread_condattr_t()
      pthread_condattr_init(&attributes)
      pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC)
      result = pthread_cond_init(condition, &attributes)
      pthread_condattr_destroy(&attributes)
    #else
      result = pthread_cond_init(condition, nil)
    #endif
    precondition(result == 0, "host condition")
  }

  deinit {
    pthread_cond_destroy(condition)
    pthread_mutex_destroy(mutex)
    condition.deallocate()
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
  func wait() { pthread_cond_wait(condition, mutex) }
  func signal() { pthread_cond_signal(condition) }
  func broadcast() { pthread_cond_broadcast(condition) }

  /// Waits until signalled or until the host monotonic counter reaches
  /// `deadline` nanoseconds. Spurious returns are the caller's to re-check.
  func wait(untilHostNanos deadline: UInt64) {
    #if os(Linux)
      var absolute = timespec(
        tv_sec: Int(deadline / 1_000_000_000), tv_nsec: Int(deadline % 1_000_000_000))
      pthread_cond_timedwait(condition, mutex, &absolute)
    #else
      let now = hostMonotonicNanos()
      guard deadline > now else { return }
      let delta = deadline - now
      var relative = timespec(
        tv_sec: Int(delta / 1_000_000_000), tv_nsec: Int(delta % 1_000_000_000))
      pthread_cond_timedwait_relative_np(condition, mutex, &relative)
    #endif
  }

  func withLock<R>(_ body: () -> R) -> R {
    lock()
    defer { unlock() }
    return body()
  }
}

/// Nanoseconds of the host's monotonic clock, the hosted invariant counter.
func hostMonotonicNanos() -> UInt64 {
  var now = timespec()
  clock_gettime(CLOCK_MONOTONIC, &now)
  return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
}

/// The host's page granule in bytes.
func hostPageBytes() -> Int {
  let value = sysconf(Int32(_SC_PAGESIZE))
  return value > 0 ? value : 4096
}

/// Zeroed, page-aligned host memory of `bytes` (a whole number of pages).
func hostAllocatePages(bytes: Int) -> UnsafeMutableRawPointer? {
  #if canImport(Darwin)
    let flags = MAP_PRIVATE | MAP_ANON
  #else
    let flags = MAP_PRIVATE | MAP_ANONYMOUS
  #endif
  guard let mapped = mmap(nil, bytes, PROT_READ | PROT_WRITE, flags, -1, 0), mapped != MAP_FAILED
  else { return nil }
  return mapped
}

func hostReleasePages(_ memory: UnsafeMutableRawPointer, bytes: Int) { munmap(memory, bytes) }

/// Makes a whole-page host range inaccessible. False when the host refused.
func hostProtectNone(_ memory: UnsafeMutableRawPointer, bytes: Int) -> Bool {
  mprotect(memory, bytes, PROT_NONE) == 0
}

/// Address space of `bytes` with no access and no memory behind it.
func hostReservePages(bytes: Int) -> UnsafeMutableRawPointer? {
  #if canImport(Darwin)
    let flags = MAP_PRIVATE | MAP_ANON
  #else
    let flags = MAP_PRIVATE | MAP_ANONYMOUS
  #endif
  guard let mapped = mmap(nil, bytes, PROT_NONE, flags, -1, 0), mapped != MAP_FAILED
  else { return nil }
  return mapped
}

/// Replaces whatever is mapped at `address` with inaccessible address
/// space, keeping the range reserved. False when the host refused.
func hostSealPages(_ address: UnsafeMutableRawPointer, bytes: Int) -> Bool {
  #if canImport(Darwin)
    let flags = MAP_PRIVATE | MAP_ANON | MAP_FIXED
  #else
    let flags = MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED
  #endif
  guard let mapped = mmap(address, bytes, PROT_NONE, flags, -1, 0) else { return false }
  return mapped != MAP_FAILED
}

/// A descriptor for `bytes` of zeroed memory that can be mapped more than
/// once, with no name left behind in any file system.
func hostSharedMemory(bytes: Int) -> Int32? {
  #if os(Linux)
    // A shared-memory object unlinked at once. The name only has to be
    // free for the instant between creation and unlinking.
    var descriptor: Int32 = -1
    for _ in 0..<16 where descriptor < 0 {
      var nonce: UInt64 = 0
      guard withUnsafeMutableBytes(of: &nonce, { hostedFillEntropy($0) }) else { return nil }
      let name = "/tarwin-hosted-\(getpid())-\(nonce)"
      descriptor = shm_open(name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      if descriptor >= 0 { shm_unlink(name) } else if errno != EEXIST { return nil }
    }
    guard descriptor >= 0 else { return nil }
  #else
    // An unlinked temporary file: the host's page cache is the memory.
    let directory = getenv("TMPDIR").map { String(cString: $0) } ?? "/tmp"
    var template = Array((directory + "/tarwin-hosted-XXXXXX").utf8CString)
    let descriptor = mkstemp(&template)
    guard descriptor >= 0 else { return nil }
    unlink(template)
  #endif
  guard ftruncate(descriptor, off_t(bytes)) == 0 else {
    close(descriptor)
    return nil
  }
  return descriptor
}

/// Maps `bytes` of `descriptor` from `offset`, shared, read-only or
/// read-write. At `address` it replaces what is mapped there.
func hostMapShared(
  _ descriptor: Int32, at address: UnsafeMutableRawPointer?, offset: Int, bytes: Int,
  writable: Bool
) -> UnsafeMutableRawPointer? {
  let protection = writable ? PROT_READ | PROT_WRITE : PROT_READ
  let flags = address == nil ? MAP_SHARED : MAP_SHARED | MAP_FIXED
  guard let mapped = mmap(address, bytes, protection, flags, descriptor, off_t(offset)),
    mapped != MAP_FAILED
  else { return nil }
  return mapped
}

/// Per-host-thread record: the virtual CPU the thread currently executes
/// for, its sleeping-lock owner token and the interrupt-mask state used
/// while the thread executes for no virtual CPU.
final class HostedThreadRecord {
  var cpu: HostedCPU?
  var machine: HostedMachine?
  var unboundMask: UInt64 = 0
  var ownerToken: UInt32 = 0
  var context: HostedMachineContext?
  /// Exceptions being handled on this thread's stack.
  var exceptionDepth = 0
  /// The kernel shadow stack this thread's context records calls on.
  var shadow: HostedShadowStack?
  /// Write-combining device mappings holding stores this thread made.
  var combining: [HostedDeviceWindow] = []
  deinit {
    shadow?.release()
    if ownerToken != 0 { HostedOwnerTokens.shared.release(ownerToken) }
  }
}

private let hostedThreadKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { Unmanaged<HostedThreadRecord>.fromOpaque($0).release() }
  #else
    let result = pthread_key_create(&key) {
      if let pointer = $0 { Unmanaged<HostedThreadRecord>.fromOpaque(pointer).release() }
    }
  #endif
  precondition(result == 0, "host thread-local key")
  return key
}()

/// The calling host thread's record, created on first use and released when
/// the thread exits.
func hostedThreadRecord() -> HostedThreadRecord {
  if let existing = pthread_getspecific(hostedThreadKey) {
    return Unmanaged<HostedThreadRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedThreadRecord()
  pthread_setspecific(hostedThreadKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

/// A joinable host thread running one closure.
final class HostThreadHandle: @unchecked Sendable {
  private final class Start {
    let body: @Sendable () -> Void
    init(_ body: @escaping @Sendable () -> Void) { self.body = body }
  }
  private var thread: pthread_t
  private let monitor = HostMonitor()
  private var joining = false
  private var joined = false

  /// `stack` is caller-owned memory the thread runs on; nil uses the host's
  /// default thread stack.
  init?(stack: UnsafeMutableRawBufferPointer?, body: @escaping @Sendable () -> Void) {
    var attributes = pthread_attr_t()
    guard pthread_attr_init(&attributes) == 0 else { return nil }
    defer { pthread_attr_destroy(&attributes) }
    if let stack, let base = stack.baseAddress {
      guard pthread_attr_setstack(&attributes, base, stack.count) == 0 else { return nil }
    }
    let start = Unmanaged.passRetained(Start(body))
    #if canImport(Darwin)
      var created: pthread_t?
      let result = pthread_create(&created, &attributes, { raw in
        Unmanaged<Start>.fromOpaque(raw).takeRetainedValue().body()
        return nil
      }, start.toOpaque())
      guard result == 0, let created else {
        start.release()
        return nil
      }
      thread = created
    #else
      var created = pthread_t()
      let result = pthread_create(&created, &attributes, { raw in
        if let raw { Unmanaged<Start>.fromOpaque(raw).takeRetainedValue().body() }
        return nil
      }, start.toOpaque())
      guard result == 0 else {
        start.release()
        return nil
      }
      thread = created
    #endif
  }

  var isCallingThread: Bool { pthread_equal(pthread_self(), thread) != 0 }

  /// Waits for the thread to finish. One caller performs the host join;
  /// concurrent callers wait for it to complete rather than reporting early.
  func join() {
    monitor.lock()
    while joining && !joined { monitor.wait() }
    guard !joined else {
      monitor.unlock()
      return
    }
    joining = true
    monitor.unlock()
    pthread_join(thread, nil)
    monitor.lock()
    joined = true
    joining = false
    monitor.broadcast()
    monitor.unlock()
  }

  deinit { if !joined { pthread_detach(thread) } }
}
