#if os(Linux) && arch(x86_64)
import Glibc
import TVMM
import TarwinABI
import TarwinSyscall

// The §23.3 call gate answered by Tarwin's own hypervisor code on a VMX
// processor: the VMX machine monitor (`tarwin-hv/tests/VMXMachine`), which
// runs `VMXGuestCpu` as the kernel of a QEMU/KVM machine with nested
// virtualization. That machine's RAM is a memory file this process maps
// too. A call travels as the train's words (HV-015) through a mailbox in
// that memory; guest RAM is a range of the same file, so tvmm's devices
// reach it directly. Where the kernel would read or write the caller's
// memory (register sets, the exit record), the words ride in the call's
// mailbox slot instead.
//
// The monitor holds one machine for its whole life and never closes a
// vCPU: a gate serves one guest.

/// One host sample of the machine's physical-time clocks. `realtime` is the
/// host realtime clock when the host can pair it with the same instant;
/// `monotonic` is the machine's monotonic clock at that instant.
public struct TvmmHostTimeSample: Equatable, Sendable {
  public let realtime: UInt64?
  public let monotonic: UInt64

  public init(realtime: UInt64?, monotonic: UInt64) {
    self.realtime = realtime
    self.monotonic = monotonic
  }
}

/// One host sample of physical time paired with the guest's first-vCPU x86
/// time-stamp counter. The time/counter pair is as precise as the host
/// hypervisor can truthfully make it; the virtio contract permits an
/// approximate counter translation, but never a host counter substituted for
/// the guest's.
public struct TvmmHostClockSample: Equatable, Sendable {
  public let realtime: UInt64?
  public let monotonic: UInt64
  public let counterCycles: UInt64

  public init(realtime: UInt64?, monotonic: UInt64, counterCycles: UInt64) {
    self.realtime = realtime
    self.monotonic = monotonic
    self.counterCycles = counterCycles
  }
}

/// What a host embedder needs beside the calls: guest memory objects and
/// the release of handles.
public protocol TvmmHostGate: TvmmCallGate {
  /// A new zero-filled memory object of `length` bytes, or nil.
  func createMemory(length: UInt64) -> UInt64?
  /// The memory object's bytes in this process, valid until it is closed.
  func bytes(ofMemory handle: UInt64) -> UnsafeMutableRawBufferPointer?
  @discardableResult func close(handle: UInt64) -> Bool
  /// Give the host back the storage of `length` bytes at `offset` of the
  /// memory object, both whole pages inside it; they read as zeroes
  /// afterwards, in this process and in the guests the object is mapped
  /// in (§24.2 ballooning and free-page reporting). False when the host
  /// kept the storage, with the bytes as they were.
  func discard(memory handle: UInt64, offset: UInt64, length: UInt64) -> Bool
  /// How many vCPUs a machine of this host may have (§24.2 "Up to the
  /// host's count"), and the processor features every one of its
  /// processors has, as a create word (`TvmmX64Features`).
  var hostCpuCount: Int { get }
  var hostCpuFeatures: UInt64 { get }
  /// Whether a memory object of this host can show files (`show`). Where
  /// it cannot, a folder's device has no DAX window (VM-060).
  var showsFiles: Bool { get }
  /// Have `length` bytes at `offset` of the memory object be the open
  /// file's from `fileOffset` on, both whole pages inside the object, in
  /// this process and in the guests the object is mapped in. With
  /// `writable` what is written there is written to the file; without, it
  /// stays in the object and the file is as it was. The range may reach
  /// past the file's end: the bytes there are the file's once it has them.
  /// False when nothing changed.
  func show(
    file descriptor: Int32, fileOffset: UInt64, writable: Bool, inMemory handle: UInt64,
    offset: UInt64, length: UInt64
  ) -> Bool
  /// Have a range of the memory object be zero-filled memory of its own
  /// again, whatever it showed.
  func showNothing(inMemory handle: UInt64, offset: UInt64, length: UInt64) -> Bool
  /// Whether a machine of this host can sample physical time and the x86
  /// time-stamp counter at one instant. The composition advertises the
  /// cross-timestamp capability only when this is true.
  var offersCounterClockSamples: Bool { get }
  /// One physical-time sample of `machine`, or nil when this host cannot
  /// make one truthfully. This reads no guest counter: ordinary clock reads
  /// and alarms must not pay for counter translation.
  func machineClockSample(machine handle: UInt64) -> TvmmHostTimeSample?
  /// One physical-time/guest-counter sample of `machine`, or nil when this
  /// host cannot make one truthfully. The machine handle is the hypervisor
  /// object created by the same gate.
  func counterClockSample(machine handle: UInt64) -> TvmmHostClockSample?
}

extension TvmmHostGate {
  public var showsFiles: Bool { false }
  public var offersCounterClockSamples: Bool { false }
  public func machineClockSample(machine handle: UInt64) -> TvmmHostTimeSample? { nil }
  public func counterClockSample(machine handle: UInt64) -> TvmmHostClockSample? { nil }
  public func show(
    file descriptor: Int32, fileOffset: UInt64, writable: Bool, inMemory handle: UInt64,
    offset: UInt64, length: UInt64
  ) -> Bool { false }
  public func showNothing(inMemory handle: UInt64, offset: UInt64, length: UInt64) -> Bool {
    false
  }
}

extension KvmCallGate: TvmmHostGate {}

@inline(never) private func publish(_ word: UnsafeMutablePointer<UInt64>, _ value: UInt64) {
  word.pointee = value
}
@inline(never) private func observe(_ word: UnsafeMutablePointer<UInt64>) -> UInt64 {
  word.pointee
}

/// A pipe whose ends are made closing on exec in the same step, so that no
/// process another thread starts meanwhile inherits them. The C library has
/// it; its Swift module does not show it.
@_silgen_name("pipe2")
private func closingPipe(_ ends: UnsafeMutablePointer<Int32>, _ flags: Int32) -> Int32

public final class VmxMonitorGate: TvmmHostGate, @unchecked Sendable {
  /// The monitor runs up to its capacity of vCPUs, whatever the machine
  /// under it has; its processors are that machine's, which are this
  /// host's as its KVM presents them.
  public var hostCpuCount: Int { 16 }
  public let hostCpuFeatures: UInt64 = KvmCallGate()?.hostCpuFeatures ?? 0
  // The mailbox layout, shared with the monitor's `Mailbox`.
  private static let mailboxBase = 64 << 20
  private static let poolBase: UInt64 = 128 << 20
  private static let ready: UInt64 = 0x5441_5257_494e_0001
  private static let slotCount = 64
  private static let slotWords = 128
  private static let payloadWords = 64
  private enum Word {
    static let stop = 1, tscHz = 2, poolEnd = 3
    static let number = 1, arguments = 2, status = 8, first = 9, thread = 10, extra = 11
    static let payload = 16
  }
  private enum State {
    static let free: UInt64 = 0, posted: UInt64 = 1, done: UInt64 = 2
  }

  private let base: UnsafeMutableRawPointer
  private let length: Int
  private let child: pid_t
  /// The write end of the pipe whose closing ends the machine.
  private let leash: Int32
  private var lock = pthread_mutex_t()
  private var claimed: UInt64 = 0
  private var nextMemory: UInt64
  private var memories: [UInt64: UInt64] = [:]
  private var ended = false

  /// The monitor's measurement of the processor's time-stamp counter rate.
  public var timestampHz: UInt64 { header[Word.tscHz] }

  private var header: UnsafeMutablePointer<UInt64> {
    (base + Self.mailboxBase).assumingMemoryBound(to: UInt64.self)
  }
  private func slot(_ index: Int) -> UnsafeMutablePointer<UInt64> {
    header + 64 + index * Self.slotWords
  }

  /// Start the monitor image `monitor` (an ELF file) under `emulator` (a
  /// QEMU for x86-64, looked up on PATH) with room for `memoryBytes` of
  /// guest memory. Nil when the host cannot run it: no KVM with nested
  /// VMX, no emulator, or a processor the run path does not accept.
  public init?(monitor: String, memoryBytes: UInt64, emulator: String = "qemu-system-x86_64") {
    guard memoryBytes != 0, memoryBytes % 4096 == 0, memoryBytes <= 64 << 30 else { return nil }
    let megabytes = Int((Self.poolBase + memoryBytes + (1 << 20) - 1) >> 20)
    length = megabytes << 20
    // An unnamed memory file: the name lives only until it is open.
    var now = timespec()
    clock_gettime(CLOCK_MONOTONIC, &now)
    let name = "/tvmm-vmx-machine-\(getpid())-\(now.tv_sec)-\(now.tv_nsec)"
    let file = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0o600)
    guard file >= 0 else { return nil }
    shm_unlink(name)
    defer { Glibc.close(file) }
    guard ftruncate(file, off_t(length)) == 0,
      let mapped = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0),
      mapped != MAP_FAILED
    else { return nil }
    base = mapped
    nextMemory = Self.poolBase
    pthread_mutex_init(&lock, nil)
    (mapped + Self.mailboxBase).assumingMemoryBound(to: UInt64.self)[Word.poolEnd] =
      UInt64(length)

    // The emulator runs under a shell that also waits on a pipe from this
    // process: when the pipe closes, here or because this process died,
    // the shell kills the emulator, so no machine outlives its VMM. The
    // shell ends with the emulator.
    let watch = """
      "$@" 4<&- & machine=$!
      (read _ <&4; kill -9 $machine) 3<&- & watcher=$!
      exec 3<&- 4<&-
      wait $machine; status=$?
      kill $watcher 2>/dev/null
      exit $status
      """
    let arguments = [
      "sh", "-c", watch, "sh",
      emulator, "-accel", "kvm", "-cpu", "host", "-smp", "1", "-m", "\(megabytes)",
      "-object", "memory-backend-file,id=ram,size=\(megabytes)M,mem-path=/dev/fd/3,share=on",
      "-machine", "q35,memory-backend=ram", "-display", "none", "-nodefaults", "-monitor",
      "none", "-no-reboot", "-device", "isa-debug-exit,iobase=0xf4,iosize=0x04", "-serial",
      "stdio", "-kernel", monitor,
    ]
    var ends: [Int32] = [-1, -1]
    guard closingPipe(&ends, O_CLOEXEC) == 0 else {
      munmap(mapped, length)
      pthread_mutex_destroy(&lock)
      return nil
    }
    leash = ends[1]
    // The child's descriptors 3 and 4 are filled in turn: the pipe's end
    // is held above them so that filling 3 cannot replace it first.
    let held = fcntl(ends[0], F_DUPFD_CLOEXEC, 5)
    Glibc.close(ends[0])
    guard held >= 0 else {
      Glibc.close(leash)
      munmap(mapped, length)
      pthread_mutex_destroy(&lock)
      return nil
    }
    // The shell waits for its children by signal: it starts with none
    // blocked or ignored, whatever the calling thread has set.
    var attributes = posix_spawnattr_t()
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var none = sigset_t()
    var all = sigset_t()
    sigemptyset(&none)
    sigfillset(&all)
    posix_spawnattr_setsigmask(&attributes, &none)
    posix_spawnattr_setsigdefault(&attributes, &all)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
    var actions = posix_spawn_file_actions_t()
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    // The monitor's diagnostics join this process's.
    posix_spawn_file_actions_adddup2(&actions, 2, 1)
    posix_spawn_file_actions_adddup2(&actions, file, 3)
    posix_spawn_file_actions_adddup2(&actions, held, 4)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
    argv.append(nil)
    defer { for pointer in argv { free(pointer) } }
    var pid: pid_t = 0
    let spawned = posix_spawnp(&pid, "sh", &actions, &attributes, argv, environ) == 0
    Glibc.close(held)
    guard spawned else {
      Glibc.close(leash)
      munmap(mapped, length)
      pthread_mutex_destroy(&lock)
      return nil
    }
    child = pid
    // The monitor says when it serves, or its machine ends first.
    var waited = 0
    while observe(header) != Self.ready {
      var status: Int32 = 0
      let gone = waitpid(pid, &status, WNOHANG) == pid
      if gone || waited > 30_000 {
        Glibc.close(leash)
        if !gone { waitpid(pid, &status, 0) }
        munmap(mapped, length)
        pthread_mutex_destroy(&lock)
        return nil
      }
      usleep(1000)
      waited += 1
    }
  }

  deinit {
    if locked({ ended }) {
      Glibc.close(leash)
    } else {
      publish(header + Word.stop, 1)
      var status: Int32 = 0
      var waited = 0
      var held = true
      while waitpid(child, &status, WNOHANG) == 0 {
        if waited == 2000 {
          Glibc.close(leash)
          held = false
        }
        usleep(1000)
        waited += 1
      }
      if held { Glibc.close(leash) }
    }
    munmap(base, length)
    pthread_mutex_destroy(&lock)
  }

  private func locked<T>(_ body: () -> T) -> T {
    pthread_mutex_lock(&lock)
    defer { pthread_mutex_unlock(&lock) }
    return body()
  }

  // MARK: Memory objects and handles

  public func createMemory(length: UInt64) -> UInt64? {
    guard length != 0, length % 4096 == 0 else { return nil }
    return locked {
      guard length <= UInt64(self.length) - nextMemory else { return nil }
      let handle = nextMemory
      nextMemory += length
      memories[handle] = length
      return handle
    }
  }

  public func bytes(ofMemory handle: UInt64) -> UnsafeMutableRawBufferPointer? {
    locked {
      guard let length = memories[handle] else { return nil }
      return UnsafeMutableRawBufferPointer(start: base + Int(handle), count: Int(length))
    }
  }

  /// The object is a range of the file the monitor's machine has as its
  /// RAM: the range's storage is taken out of the file, for both.
  public func discard(memory handle: UInt64, offset: UInt64, length: UInt64) -> Bool {
    locked {
      guard let size = memories[handle], length != 0, offset % 4096 == 0, length % 4096 == 0,
        offset <= size, length <= size - offset
      else { return false }
      return madvise(base + Int(handle + offset), Int(length), MADV_REMOVE) == 0
    }
  }

  /// The monitor's machine and vCPUs live as long as the monitor; a memory
  /// object's range is not handed out again.
  @discardableResult
  public func close(handle: UInt64) -> Bool { true }

  // MARK: The system-call entry

  public func enter(number: UInt64, registers r: CallRegisters) -> CallResult {
    // Which of the caller's words travel with the call, and which return.
    var send: (UnsafePointer<UInt64>, Int)?
    var receive: (UnsafeMutablePointer<UInt64>, Int)?
    var extra: (UInt64, UInt64) = (0, 0)
    switch number {
    case TarwinCall.virtualMachineCreate:
      var now = timespec()
      clock_gettime(CLOCK_REALTIME, &now)
      extra.0 = UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
    case TarwinCall.virtualMachineMap:
      guard let length = locked({ memories[r.a1] }) else { return CallResult(status: 2) }
      extra = (r.a1, length)
    case TarwinCall.virtualCpuGetRegisters, TarwinCall.virtualCpuSetRegisters:
      guard r.a3 <= UInt64(Self.payloadWords) else { return CallResult(status: 1) }
      guard r.a3 == 0 || r.a2 != 0 else { return CallResult(status: 1) }
      if r.a3 != 0, number == TarwinCall.virtualCpuSetRegisters {
        send = (UnsafePointer(bitPattern: UInt(r.a2))!, Int(r.a3))
      } else if r.a3 != 0 {
        receive = (UnsafeMutablePointer(bitPattern: UInt(r.a2))!, Int(r.a3))
      }
    case TarwinCall.virtualCpuRun:
      guard let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(r.a1)) else {
        return CallResult(status: 1)
      }
      receive = (words, TvmmExitWire.wordCount)
    default: break
    }

    // A slot of this call's own. More callers than slots wait their turn.
    var index = -1
    while index < 0 {
      index = locked {
        guard !ended else { return -2 }
        let free = (~claimed).trailingZeroBitCount
        guard free < Self.slotCount else { return -1 }
        claimed |= 1 << UInt64(free)
        return free
      }
      if index == -2 { return CallResult(status: 23) }
      if index < 0 { sched_yield() }
    }
    defer { locked { claimed &= ~(1 << UInt64(index)) } }
    let words = slot(index)
    words[Word.number] = number
    for argument in 0..<6 { words[Word.arguments + argument] = r[argument] }
    words[Word.thread] = UInt64(UInt(bitPattern: Int(bitPattern: pthread_self())))
    words[Word.extra] = extra.0
    words[Word.extra + 1] = extra.1
    if let (source, count) = send {
      for word in 0..<count { words[Word.payload + word] = source[word] }
    }
    publish(words, State.posted)

    // The answer comes from another machine's processor: look often at
    // first, then leave this one to others between looks.
    var looks = 0
    while observe(words) != State.done {
      looks += 1
      if looks < 2000 { continue }
      if looks < 2200 {
        sched_yield()
        continue
      }
      usleep(looks < 4000 ? 50 : 200)
      if looks % 512 == 0, monitorEnded() {
        return CallResult(status: 23)
      }
    }
    let status = words[Word.status]
    if status == 0, let (destination, count) = receive {
      for word in 0..<count { destination[word] = words[Word.payload + word] }
    }
    let first = words[Word.first]
    publish(words, State.free)
    return CallResult(status: status, first: first)
  }

  /// The monitor's machine is gone (its processor failed, or it was
  /// killed): every call fails from here on.
  private func monitorEnded() -> Bool {
    locked {
      if ended { return true }
      var status: Int32 = 0
      if waitpid(child, &status, WNOHANG) == child { ended = true }
      return ended
    }
  }
}
#endif
