// §24.1: tvmm on Tarwin's own hypervisor. This is the native backend the
// machine runtime's `TvmmCpuBackend` boundary was drawn for: one vCPU handle
// driven through the §23.3 calls, its fixed exit record decoded into
// `TvmmCpuExit`, and each completion expressed in the register sets the
// kernel defines (integer bank, program state, exit completion, and on x64
// the system state).
//
// `TvmmHypervisorPort` is the system-call binding. On Tarwin it is LibTessera's
// five `VirtualCpu` calls; hosted tests pass a model of the kernel's side of
// the same contract. Nothing here links kernel internals.

public enum TvmmRegisterSet {
  public static let integer: UInt64 = 0
  /// Two words: program counter, flags.
  public static let program: UInt64 = 1
  /// One word: the value the stopped load, port input or register read returns.
  public static let completion: UInt64 = 2
  /// x64 only, 24 words: control registers, EFER, descriptor tables and
  /// segments (`TvmmX64SystemState`).
  public static let system: UInt64 = 3
  /// Architecture extended processor state: x64's HV-028 extended state,
  /// aarch64's EL1 system/timer/activity state, or rv64's virtual-supervisor
  /// timer/activity state.
  public static let extended: UInt64 = 4
  /// The in-kernel interrupt controller's per-vCPU state: x64's local APIC,
  /// aarch64's vGIC CPU interface/redistributor, or rv64's AIA interrupt file.
  public static let interruptController: UInt64 = 5
  /// The fixed-size vector or floating-point file: x64's XSAVE image,
  /// aarch64's q0...q31/FPCR/FPSR image, or rv64's f0...f31/FCSR image.
  public static let vector: UInt64 = 6
  /// The architecture-specific machine-sized vector context: rv64's vector
  /// unit, or aarch64's SVE/SME surface. Its exact word count is fixed by
  /// the machine's vector-length evidence rather than by the architecture.
  public static let vectorUnit: UInt64 = 7
}

/// What the hypervisor reports for the machine-sized vector register set.
public enum TvmmVectorRegisterSetProbe: Equatable, Sendable {
  /// The machine has no such architectural surface. A stopped-state record
  /// then canonically carries no vector-unit section.
  case unsupported
  /// The surface exists and has exactly this many words on this machine.
  case count(Int)
  /// The surface's presence or size could not be established. A capture or
  /// restore must fail closed rather than guess whether state was dropped.
  case unavailable
}

/// The §23.3 `VirtualCpu` calls for one process. Register transfer, entry and
/// exit-request methods are one system call each; the vector probe is a
/// bounded sequence of read calls because machine vector lengths are exact
/// evidence rather than guest input. False, nil or `.unavailable` is a
/// refusal with nothing intentionally changed.
public protocol TvmmHypervisorPort: AnyObject {
  func registers(cpu: UInt64, set: UInt64, into words: UnsafeMutableBufferPointer<UInt64>) -> Bool
  func setRegisters(cpu: UInt64, set: UInt64, from words: UnsafeBufferPointer<UInt64>) -> Bool
  /// Enter the guest on the calling thread; fills the twelve-word exit record.
  func run(cpu: UInt64, exit words: UnsafeMutableBufferPointer<UInt64>) -> Bool
  func requestExit(cpu: UInt64) -> Bool
  /// Probe the machine-sized selector-7 vector surface of one vCPU of
  /// `architecture`. Fixed-size sets remain architecture constants of the
  /// caller; this probe exists only because vector lengths are machine evidence.
  func vectorRegisterSetWordCount(
    cpu: UInt64, architecture: MachineCpuArchitecture
  ) -> TvmmVectorRegisterSetProbe
}

extension TvmmHypervisorPort {
  public func vectorRegisterSetWordCount(
    cpu: UInt64, architecture: MachineCpuArchitecture
  ) -> TvmmVectorRegisterSetProbe {
    .unsupported
  }
}

/// The architecture constants and machine-sized candidates of the §23.3
/// complete-context register sets. The layouts are part of the hypervisor
/// call contract; duplicating their counts here links no kernel code.
enum TvmmNativeContextLayout {
  struct Architecture: Sendable {
    let form: UInt64
    /// The fixed-size sets in canonical wire/restore order. Selector seven
    /// follows them whenever the machine has that surface, so on aarch64 the
    /// complete scalable-vector image has the final architectural write to
    /// the low lanes it shares with the base vector registers.
    let fixedSets: [(set: UInt64, words: Int)]
    let vectorWordCounts: [Int]
    /// rv64.base includes RVV, so its vector unit is part of every complete
    /// rv64 context. aarch64's scalable-vector surface exists only when the
    /// machine's admitted features include SVE2.
    let vectorRequired: Bool
  }

  static let aarch64 = Architecture(
    form: 2,
    fixedSets: [
      (TvmmRegisterSet.integer, 32), (TvmmRegisterSet.program, 2),
      (TvmmRegisterSet.extended, 32), (TvmmRegisterSet.interruptController, 12),
      (TvmmRegisterSet.vector, 66),
    ],
    vectorWordCounts: armScalableVectorWordCounts(), vectorRequired: false)

  static let rv64 = Architecture(
    form: 3,
    fixedSets: [
      (TvmmRegisterSet.integer, 32), (TvmmRegisterSet.program, 2),
      (TvmmRegisterSet.extended, 16), (TvmmRegisterSet.interruptController, 67),
      (TvmmRegisterSet.vector, 34),
    ],
    vectorWordCounts: rvVectorUnitWordCounts(), vectorRequired: true)

  static func architecture(_ architecture: MachineCpuArchitecture) -> Architecture? {
    switch architecture {
    case .aarch64: return aarch64
    case .rv64: return rv64
    case .x64: return nil
    }
  }

  static func validVectorLengthBytes(_ bytes: Int) -> Bool {
    bytes >= 16 && bytes <= 256 && bytes % 16 == 0
  }

  /// rv64 set seven: thirty-two vector registers of `vlenb` bytes packed
  /// into words, then vtype, vl, vstart and vcsr. rv64.base's V extension
  /// bounds VLEN to a power of two from 128 through 65,536 bits.
  static func rvVectorUnitWordCounts() -> [Int] {
    var counts: [Int] = []
    var vlenb = 16
    while vlenb <= 8192 {
      counts.append(vlenb * 4 + 4)
      vlenb *= 2
    }
    return counts
  }

  private static func paddedToWord(_ bytes: Int) -> Int { (bytes + 7) & ~7 }

  /// aarch64 set seven's fixed-shape word count for one pair of machine
  /// maxima. The first 32 bytes are SVCR/ZCR/SMCR control state. The vector
  /// area is sized for the larger canonical non-streaming or streaming z/p
  /// image; SME2 then appends the fixed-size ZA/ZT0 area.
  static func armScalableVectorWordCount(
    vectorLengthBytes: Int, streamingVectorLengthBytes: Int
  ) -> Int? {
    guard validVectorLengthBytes(vectorLengthBytes),
      streamingVectorLengthBytes == 0 || validVectorLengthBytes(streamingVectorLengthBytes)
    else { return nil }
    let vl = vectorLengthBytes
    let nonStreaming = paddedToWord(64 + 32 * vl + 17 * (vl / 8))
    var vectorArea = nonStreaming
    var zaArea = 0
    if streamingVectorLengthBytes != 0 {
      let svl = streamingVectorLengthBytes
      vectorArea = max(nonStreaming, paddedToWord(64 + 34 * svl))
      zaArea = paddedToWord(128 + svl * svl)
    }
    return (32 + vectorArea + zaArea) / 8
  }

  static func armScalableVectorWordCounts() -> [Int] {
    var counts: [Int] = []
    for vl in stride(from: 16, through: 256, by: 16) {
      if let count = armScalableVectorWordCount(
        vectorLengthBytes: vl, streamingVectorLengthBytes: 0), !counts.contains(count)
      { counts.append(count) }
      for svl in stride(from: 16, through: 256, by: 16) {
        if let count = armScalableVectorWordCount(
          vectorLengthBytes: vl, streamingVectorLengthBytes: svl), !counts.contains(count)
        { counts.append(count) }
      }
    }
    return counts.sorted()
  }
}

public enum TvmmExitWire {
  public static let wordCount = 12

  /// Decode the kernel's fixed exit record: 0 reason, 1 address, 2 width,
  /// 3 flags (bit 0 write), 4 data, 5 target register, 6 port, 7 port width
  /// and flags, 8 port count, 9 port memory address, 10 scalar OUT data,
  /// 11 hypercall kind, immediate and AArch32 bit. Any word the reason does
  /// not define must be zero; a record that is not exactly one the kernel
  /// can produce is refused rather than partially trusted.
  public static func decode(_ words: UnsafeBufferPointer<UInt64>) -> TvmmCpuExit? {
    guard words.count == wordCount, words[3] <= 1 else { return nil }
    let reason: TvmmCpuExitReason
    switch words[0] {
    case 1: reason = .mmio
    case 2: reason = .portIo
    case 3: reason = .hypercall
    case 4: reason = .systemRegister
    case 5: reason = .wait
    case 6: reason = .exception
    case 7: reason = .debug
    case 8: reason = .shutdown
    case 9: reason = .reset
    case 10: reason = .canceled
    default: return nil
    }

    var port: TvmmPortIOExit?
    if reason == .portIo {
      let flags = words[7]
      guard words[6] <= 0xffff, flags >> 12 == 0, flags & 0xf8 == 0 else { return nil }
      guard
        let decoded = TvmmPortIOExit(
          port: UInt16(words[6]), width: UInt8(flags & 7), input: flags & (1 << 8) != 0,
          string: flags & (1 << 9) != 0, repeated: flags & (1 << 10) != 0,
          immediatePort: flags & (1 << 11) != 0, count: words[8], memoryAddress: words[9],
          data: words[10])
      else { return nil }
      port = decoded
    } else {
      guard words[6] == 0, words[7] == 0, words[8] == 0, words[9] == 0, words[10] == 0 else {
        return nil
      }
    }

    var hypercall: TvmmHypercallExit?
    if reason == .hypercall {
      let word = words[11]
      let kind: TvmmHypercallKind
      switch word & 0xff {
      case 1: kind = .hvc
      case 2: kind = .vmcall
      case 3: kind = .vmmcall
      case 4: kind = .sbiEcall
      default: return nil
      }
      guard word & 0x7fff_ffff_ff00_0000 == 0,
        let decoded = TvmmHypercallExit(
          kind: kind, immediate: (word >> 8) & 0xffff, aarch32: word >> 63 != 0)
      else { return nil }
      hypercall = decoded
    } else {
      guard words[11] == 0 else { return nil }
    }

    return TvmmCpuExit(
      reason: reason, address: words[1], width: words[2], write: words[3] == 1,
      data: words[4], registerIndex: words[5], portIO: port, hypercall: hypercall)
  }
}

/// One vCPU on the native hypervisor. Owned by the thread that created the
/// vCPU handle; every method runs on tvmm's serialized machine lane while the
/// vCPU is stopped, except `requestExit`, which any thread may call.
public final class TvmmNativeCpu: TvmmCpuBackend, TvmmInitialBootCpuBackend {
  public let architecture: MachineCpuArchitecture
  public let handle: UInt64
  public let index: Int
  private let port: any TvmmHypervisorPort
  /// The integer bank while the vCPU is stopped; dropped across every entry.
  private var bank: [UInt64]?
  private var bankDirty = false
  /// Powered on: boot CPUs after `prepareInitialBoot`, others after CPU_ON.
  public private(set) var started = false {
    didSet { if started, !oldValue { poweredOn?() } }
  }
  /// Called on the machine lane when this CPU goes from off to on, so the
  /// thread that owns it can stop sleeping.
  public var poweredOn: (() -> Void)?

  public init(
    architecture: MachineCpuArchitecture, handle: UInt64, index: Int, port: any TvmmHypervisorPort
  ) {
    self.architecture = architecture
    self.handle = handle
    self.index = index
    self.port = port
  }

  private var integerCount: Int { architecture == .x64 ? 16 : 32 }

  /// The entry flags of a freshly started CPU: the architecture's kernel
  /// mode with interrupts masked.
  private var entryFlags: UInt64 {
    switch architecture {
    case .aarch64: return 0x3c5  // EL1h, DAIF masked
    case .x64: return 0x2
    case .rv64: return 1 << 8  // VS-mode
    }
  }

  private func loadBank() -> Bool {
    if bank != nil { return true }
    var words = [UInt64](repeating: 0, count: integerCount)
    let ok = words.withUnsafeMutableBufferPointer {
      port.registers(cpu: handle, set: TvmmRegisterSet.integer, into: $0)
    }
    guard ok else { return false }
    bank = words
    bankDirty = false
    return true
  }

  /// Write the cached bank back before the kernel may observe it.
  private func flushBank() -> Bool {
    guard bankDirty, let words = bank else { return true }
    let ok = words.withUnsafeBufferPointer {
      port.setRegisters(cpu: handle, set: TvmmRegisterSet.integer, from: $0)
    }
    if ok { bankDirty = false }
    return ok
  }

  public func integerRegister(_ index: Int) -> UInt64? {
    guard index >= 0, index < integerCount, loadBank() else { return nil }
    return bank?[index]
  }

  public func writeIntegerRegister(_ index: Int, value: UInt64) -> Bool {
    guard index >= 0, index < integerCount, loadBank() else { return false }
    // rv64 x0 is hardwired zero; the kernel refuses anything else.
    if architecture == .rv64 && index == 0 { return value == 0 }
    bank?[index] = value
    bankDirty = true
    return true
  }

  private func supply(_ value: UInt64) -> Bool {
    var word = value
    return withUnsafeMutablePointer(to: &word) {
      port.setRegisters(
        cpu: handle, set: TvmmRegisterSet.completion,
        from: UnsafeBufferPointer(start: $0, count: 1))
    }
  }

  // The kernel decoded the access: it applies width, sign extension and the
  // target register and steps past the instruction at the next run.
  public func completeMmioRead(register: Int, width: Int, value: UInt64) -> Bool { supply(value) }
  public func completeMmioWrite(width: Int, data: UInt64) -> Bool { true }
  public func completePortInput(port: UInt16, width: Int, value: UInt64) -> Bool { supply(value) }
  public func completePortOutput(port: UInt16, width: Int, data: UInt64) -> Bool { true }

  public func completeHypercall(returnValue: UInt64) -> Bool {
    // x0, RAX (index 0 in ModRM order) and a0 (x10).
    writeIntegerRegister(architecture == .rv64 ? 10 : 0, value: returnValue)
  }

  private func setProgram(entry: UInt64) -> Bool {
    var words = [entry, entryFlags]
    return words.withUnsafeMutableBufferPointer {
      port.setRegisters(cpu: handle, set: TvmmRegisterSet.program, from: UnsafeBufferPointer($0))
    }
  }

  /// The x64 system state of the stopped vCPU, for a snapshot. Nil on other
  /// architectures or when the call fails.
  public func systemState() -> TvmmX64SystemState? {
    guard architecture == .x64 else { return nil }
    var words = [UInt64](repeating: 0, count: TvmmX64SystemState.wordCount)
    let ok = words.withUnsafeMutableBufferPointer {
      port.registers(cpu: handle, set: TvmmRegisterSet.system, into: $0)
    }
    return ok ? TvmmX64SystemState(words: words) : nil
  }

  /// Replace the x64 system state of the stopped vCPU. The kernel refuses
  /// any state the processor would refuse at entry, changing nothing.
  public func setSystemState(_ state: TvmmX64SystemState) -> Bool {
    guard architecture == .x64 else { return false }
    return state.words.withUnsafeBufferPointer {
      port.setRegisters(cpu: handle, set: TvmmRegisterSet.system, from: $0)
    }
  }

  private func enter(entry: UInt64, arguments: [(Int, UInt64)]) -> Bool {
    guard !started, loadBank() else { return false }
    let saved = bank
    for i in 0..<integerCount { bank?[i] = 0 }
    for (register, value) in arguments { bank?[register] = value }
    bankDirty = true
    // Arguments first: a failure after the program state changed would
    // leave a CPU that looks started at an entry it has no arguments for.
    guard flushBank() else {
      bank = saved
      bankDirty = false
      return false
    }
    guard setProgram(entry: entry) else { return false }
    started = true
    return true
  }

  public func start(entry: UInt64, context: UInt64) -> Bool {
    switch architecture {
    case .aarch64: return enter(entry: entry, arguments: [(0, context)])
    case .x64: return enter(entry: entry, arguments: [(7, context)])  // RDI
    case .rv64: return enter(entry: entry, arguments: [(10, UInt64(index)), (11, context)])
    }
  }

  /// x64: a vCPU other than the first is started by the guest itself, with
  /// INIT and a startup message through its local APIC, which the kernel
  /// emulates (§23.4). Until then the kernel holds it in wait-for-startup:
  /// `run` blocks and returns only for an exit request. The VMM therefore
  /// programs no entry; it only lets the vCPU's thread enter `run`.
  public func awaitStartup() -> Bool {
    guard architecture == .x64, index != 0, !started else { return false }
    started = true
    return true
  }

  public func stop() -> Bool {
    guard started else { return false }
    started = false
    return true
  }

  public func prepareInitialBoot(
    entry: UInt64, state: TarwinBootEntryState, system: TvmmX64SystemState?
  ) -> Bool {
    switch (architecture, state, system) {
    case (.aarch64, .aarch64(let x0), nil): return enter(entry: entry, arguments: [(0, x0)])
    case (.x64, .x64(let rdi), let system?):
      // Mode first: it is the one part of the entry the kernel can refuse
      // on its content, and a refusal then leaves the registers and the
      // entry address untouched. A failure past it leaves a CPU that is
      // not started.
      guard !started, setSystemState(system) else { return false }
      return enter(entry: entry, arguments: [(7, rdi)])
    case (.rv64, .rv64(let a0, let a1), nil):
      return enter(entry: entry, arguments: [(10, a0), (11, a1)])
    default: return false
    }
  }

  /// Enter the guest and return its next exit. Nil is a failed call or a
  /// record the kernel cannot have produced; the machine must stop.
  public func run() -> TvmmCpuExit? {
    guard started, flushBank() else { return nil }
    bank = nil
    var words = [UInt64](repeating: 0, count: TvmmExitWire.wordCount)
    let ok = words.withUnsafeMutableBufferPointer { port.run(cpu: handle, exit: $0) }
    guard ok else { return nil }
    return words.withUnsafeBufferPointer { TvmmExitWire.decode($0) }
  }

  /// Make a running or about-to-run vCPU return a canceled exit.
  public func requestExit() -> Bool { port.requestExit(cpu: handle) }

  // MARK: Stopped state (VM-046)

  /// The x64 register sets of a stopped vCPU's complete context, in the
  /// order a restore writes them: the mode before the registers it gives
  /// meaning to, and the pending event and activity last. This is the
  /// revision-1 x64 record's fixed order and is not reused by the other
  /// architectures.
  private static let contextSets: [(set: UInt64, words: Int)] = [
    (TvmmRegisterSet.system, 24), (TvmmRegisterSet.integer, 16), (TvmmRegisterSet.program, 2),
    (TvmmRegisterSet.interruptController, 36), (TvmmRegisterSet.vector, 512),
    (TvmmRegisterSet.extended, 24),
  ]

  private func readRegisterSet(_ set: UInt64, count: Int) -> [UInt64]? {
    var words = [UInt64](repeating: 0, count: count)
    let ok = words.withUnsafeMutableBufferPointer {
      port.registers(cpu: handle, set: set, into: $0)
    }
    return ok ? words : nil
  }

  private func writeRegisterSet(_ set: UInt64, words: [UInt64]) -> Bool {
    words.withUnsafeBufferPointer {
      port.setRegisters(cpu: handle, set: set, from: $0)
    }
  }

  private func append(_ words: [UInt64], to out: inout StateWriter) {
    for word in words { out.put(word, 8) }
  }

  private func readWords(_ count: Int, from input: inout StateReader) -> [UInt64] {
    (0..<count).map { _ in input.take(8) }
  }

  /// The aarch64/rv64 complete context. After the one-byte architecture
  /// form and the started bit, two reserved zero bytes and the little-endian
  /// selector-7 word count make the record's shape explicit before the
  /// fixed sets in their canonical order. Count zero means the machine has
  /// no such architectural surface; any other count must be one exact count
  /// the architecture can have. Selector seven, when present, is the final
  /// byte range and the final restore write.
  private func architectureStoppedState(
    _ layout: TvmmNativeContextLayout.Architecture
  ) -> [UInt8]? {
    guard flushBank() else { return nil }

    var vectorWords: [UInt64] = []
    switch port.vectorRegisterSetWordCount(cpu: handle, architecture: architecture) {
    case .unsupported:
      // rv64's vector unit is not optional state that may be dropped.
      guard !layout.vectorRequired else { return nil }
    case .unavailable:
      return nil
    case .count(let count):
      guard layout.vectorWordCounts.contains(count),
        let words = readRegisterSet(TvmmRegisterSet.vectorUnit, count: count)
      else { return nil }
      vectorWords = words
    }

    var fixed: [[UInt64]] = []
    for (set, count) in layout.fixedSets {
      guard let words = readRegisterSet(set, count: count) else { return nil }
      fixed.append(words)
    }

    var out = StateWriter()
    out.put(layout.form, 1)
    out.put(started)
    out.put(0, 2)
    out.put(UInt64(vectorWords.count), 4)
    for words in fixed { append(words, to: &out) }
    append(vectorWords, to: &out)
    return out.bytes
  }

  private func restoreArchitectureStoppedState(
    _ bytes: [UInt8], layout: TvmmNativeContextLayout.Architecture
  ) -> Bool {
    var input = StateReader(bytes)
    guard input.take(1) == layout.form else { return false }
    let wasStarted = input.flag()
    guard input.take(2) == 0 else { return false }
    let vectorCountWord = input.take(4)
    guard vectorCountWord <= UInt64(Int.max) else { return false }
    let vectorCount = Int(vectorCountWord)
    guard vectorCount == 0 || layout.vectorWordCounts.contains(vectorCount) else { return false }

    var fixed: [[UInt64]] = []
    for (_, count) in layout.fixedSets { fixed.append(readWords(count, from: &input)) }
    let vectorWords = vectorCount == 0 ? [] : readWords(vectorCount, from: &input)
    guard input.finished else { return false }

    // A record without a vector section is not a partial image to be
    // completed with whatever state this machine happens to have. Restore
    // only when the machine's fixed evidence is exactly the record's shape;
    // when that evidence cannot be established, fail closed.
    switch port.vectorRegisterSetWordCount(cpu: handle, architecture: architecture) {
    case .unsupported:
      guard vectorCount == 0, !layout.vectorRequired else { return false }
    case .unavailable:
      return false
    case .count(let count):
      guard count == vectorCount, layout.vectorWordCounts.contains(count) else { return false }
    }

    // Until a whole record is installed the vCPU is powered off here:
    // `run` enters nothing.
    bank = nil
    bankDirty = false
    started = false
    for (index, (set, _)) in layout.fixedSets.enumerated() {
      guard writeRegisterSet(set, words: fixed[index]) else { return false }
    }
    if vectorCount != 0 {
      guard writeRegisterSet(TvmmRegisterSet.vectorUnit, words: vectorWords) else { return false }
    }
    started = wasStarted
    return true
  }

  /// The vCPU's complete context, on the thread that owns it, once it is
  /// settled: its last `run` returned canceled, or it has never run. Nil
  /// when the kernel refuses a set (the vCPU still owes an exit its
  /// completion) or when a machine-sized vector surface cannot be
  /// established exactly.
  public func stoppedState() -> [UInt8]? {
    if architecture == .x64 {
      guard flushBank() else { return nil }
      var out = StateWriter()
      out.put(1, 1)
      out.put(started)
      for (set, count) in Self.contextSets {
        guard let words = readRegisterSet(set, count: count) else { return nil }
        append(words, to: &out)
      }
      return out.bytes
    }
    guard let layout = TvmmNativeContextLayout.architecture(architecture) else { return nil }
    return architectureStoppedState(layout)
  }

  /// Install a context `stoppedState` produced into this vCPU, which has
  /// not run, on the thread that owns it. False when the record is not
  /// whole, names another architecture or machine vector shape, or the
  /// kernel refuses part of it; the vCPU then does not run (`run` returns
  /// nil) until a record is installed.
  public func restoreStoppedState(_ bytes: [UInt8]) -> Bool {
    if architecture == .x64 {
      // Until a whole record is installed the vCPU is powered off here:
      // `run` enters nothing.
      bank = nil
      bankDirty = false
      started = false
      var input = StateReader(bytes)
      guard input.take(1) == 1 else { return false }
      let wasStarted = input.flag()
      var sets: [[UInt64]] = []
      for (_, count) in Self.contextSets { sets.append(readWords(count, from: &input)) }
      guard input.finished else { return false }
      for (index, (set, _)) in Self.contextSets.enumerated() {
        guard writeRegisterSet(set, words: sets[index]) else { return false }
      }
      started = wasStarted
      return true
    }
    guard let layout = TvmmNativeContextLayout.architecture(architecture) else { return false }
    return restoreArchitectureStoppedState(bytes, layout: layout)
  }
}

/// Why one vCPU's loop ended.
public enum TvmmCpuLoopEnd: Equatable, Sendable {
  /// The machine-level outcome of the last exit (shutdown, reset, CPU off,
  /// canceled or fault).
  case action(TvmmExitAction)
  /// `run` failed or produced an undecodable record.
  case hypervisorFailure
  /// `wait` declined to resume a parked CPU (the machine is stopping).
  case stopped
}

/// Run one vCPU until something other than "resume" happens. `service` is
/// the hop onto the machine lane (`TvmmMachineRuntime.service`); `wait`
/// is asked after each wait-for-interrupt exit and returns false when the
/// machine is stopping. It need not block: the next entry of an idle guest
/// sleeps in the kernel until an interrupt is deliverable or an exit is
/// requested, so stopping a machine is `requestExit` on each vCPU. Exits are serviced strictly in the
/// order the vCPU produced them, and a CPU is never re-entered after a
/// fault.
public func tvmmRunCpu(
  _ cpu: TvmmNativeCpu, service: (TvmmCpuExit, Int) -> TvmmExitAction, wait: () -> Bool
) -> TvmmCpuLoopEnd {
  while true {
    guard let exit = cpu.run() else { return .hypervisorFailure }
    switch service(exit, cpu.index) {
    case .resume: continue
    case .park:
      guard wait() else { return .stopped }
    case let action: return .action(action)
    }
  }
}
