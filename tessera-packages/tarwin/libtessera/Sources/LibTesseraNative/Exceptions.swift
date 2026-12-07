import LibTesseraTarwin
import TarwinABI

// Tarwin.md section 11.4: exception routing and the train-private Debug
// resource calls. The offer itself is a channel wire-format event; binding,
// unbinding and answering are system calls because they change or consume
// kernel-owned routing state.

/// One decoded kernel exception offer. The report borrows the channel
/// message's bytes: its register and backtrace vectors are valid only while
/// the buffer passed to `init(wire:handles:)` is.
///
/// The offer carries no handles. Passing the handle array read beside the
/// message is therefore part of validation, not convenience: a message with
/// handles is not an exception offer, however plausible its bytes look.
public struct ExceptionReport {
  /// Architecture-neutral cause of the synchronous fault. Machine fault
  /// decoding happens before the kernel routes the offer; user code never
  /// receives a raw machine error register here.
  public enum Cause: Equatable, Sendable {
    case pageNotMapped
    case permission
    case alignment
    case undefinedInstruction
    case breakpoint
    case tirTrap(code: UInt16)
    case forwardEdgeIntegrity
    case returnAddressIntegrity
    case stackProtector
    case stackOverflowGuard
    case tagCheck
    case pointerAuthentication
    case controlFlow
    case shadowStack

    /// The numeric TIR runtime diagnostic when the cause is one. Generic
    /// machine-control faults remain nil rather than acquiring a runtime code
    /// merely because related hardware mechanisms exist.
    public var tirRuntimeCode: UInt16? {
      switch self {
      case .tirTrap(let code): code
      case .forwardEdgeIntegrity: 12
      case .returnAddressIntegrity: 13
      case .stackProtector: 14
      case .stackOverflowGuard: 21
      case .tagCheck: 32
      // A shadow-stack violation is the architectural backward-edge
      // return-address integrity failure. Pointer authentication and generic
      // control-flow faults are not by themselves proof of that TIR check.
      case .shadowStack: 13
      case .pageNotMapped, .permission, .alignment, .undefinedInstruction, .breakpoint,
        .pointerAuthentication, .controlFlow:
        nil
      }
    }

    /// The one canonical cause spelling of an exception wire code pair.
    /// Unknown causes and meaningful-looking but impossible TIR combinations
    /// are absent rather than repaired.
    static func wireDecoded(code: UInt32, tirCode: UInt32) -> Self? {
      guard tirCode <= UInt32(UInt16.max) else { return nil }
      switch code {
      case 1: return tirCode == 0 ? .pageNotMapped : nil
      case 2: return tirCode == 0 ? .permission : nil
      case 3: return tirCode == 0 ? .alignment : nil
      case 4: return tirCode == 0 ? .undefinedInstruction : nil
      case 5: return tirCode == 0 ? .breakpoint : nil
      case 6: return tirCode != 0 ? .tirTrap(code: UInt16(tirCode)) : nil
      case 7: return tirCode == 12 ? .forwardEdgeIntegrity : nil
      case 8: return tirCode == 13 ? .returnAddressIntegrity : nil
      case 9: return tirCode == 14 ? .stackProtector : nil
      case 10: return tirCode == 21 ? .stackOverflowGuard : nil
      case 11: return tirCode == 32 ? .tagCheck : nil
      case 12: return tirCode == 0 ? .pointerAuthentication : nil
      case 13: return tirCode == 0 ? .controlFlow : nil
      case 14: return tirCode == 13 ? .shadowStack : nil
      default: return nil
      }
    }
  }

  /// The routing lane whose handler received this offer.
  public enum Lane: Equatable, Sendable {
    case thread(threadKoid: UInt64)
    case process(processKoid: UInt64)
    case job(jobKoid: UInt64)
    case systemCrashHandler
  }

  /// The one decision a handler returns through `debugAnswerException`.
  /// `unhandled` deliberately continues routing at the next lane; it is not
  /// delivery failure and it is not thread termination.
  public enum Answer: UInt64, Sendable {
    case unhandled = 0
    case resumeThread = 1
    case terminateThread = 2
  }

  /// A borrowing vector of little-endian u64 words in the offer. The bytes
  /// are unaligned transport memory, so words are decoded individually.
  public struct WordVector {
    public let bytes: UnsafeRawBufferPointer
    public let count: Int

    /// The word at `index`, or nil outside the vector.
    public func word(at index: Int) -> UInt64? {
      guard index >= 0, index < count else { return nil }
      return Wire.u64(bytes, index * 8)
    }

    /// The vector interpreted as aarch64's crash-register layout
    /// (LibTessera.md section 20.2): x0 through x30, then sp, pc and pstate.
    /// Nil for every other width; the architecture is evidence the caller
    /// already has from the machine it debugs, never a byte of the report.
    public var aarch64: Aarch64RegisterSnapshot? { Aarch64RegisterSnapshot(self) }

    /// The vector interpreted as x64's crash-register layout: the general
    /// register struct in kernel order, r15 first. Nil for every other width.
    /// The architecture is evidence the caller already has from the machine
    /// it debugs, never a byte of the report.
    public var x64: X64RegisterSnapshot? { X64RegisterSnapshot(self) }

    /// The vector interpreted as rv64's crash-register layout: the program
    /// counter followed by x1 through x31 in architecture order. Nil for
    /// every other width; architecture is evidence the caller already has,
    /// never a byte of the report.
    public var riscv64: Riscv64RegisterSnapshot? { Riscv64RegisterSnapshot(self) }

    /// Interpret this vector using the architecture published by
    /// `System.info(.machine)`. Returns nil when the vector is not exactly
    /// that architecture's canonical width. Width mismatch is malformed or
    /// foreign evidence, never a partial snapshot.
    public func snapshot(for architecture: MachineInfo.Architecture) -> CrashRegisterSnapshot? {
      switch architecture {
      case .arm64:
        guard let snapshot = aarch64 else { return nil }
        return .aarch64(snapshot)
      case .x64:
        guard let snapshot = x64 else { return nil }
        return .x64(snapshot)
      case .riscv64:
        guard let snapshot = riscv64 else { return nil }
        return .riscv64(snapshot)
      }
    }
  }

  /// An architecture-typed borrowing crash-register snapshot. The payload
  /// remains in the report bytes whichever architecture the machine uses.
  public enum CrashRegisterSnapshot {
    case aarch64(Aarch64RegisterSnapshot)
    case x64(X64RegisterSnapshot)
    case riscv64(Riscv64RegisterSnapshot)

    /// The architecture's interrupted program counter, whichever snapshot
    /// layout carried it.
    public var programCounter: UInt64 {
      switch self {
      case .aarch64(let snapshot): return snapshot.programCounter
      case .x64(let snapshot): return snapshot.instructionPointer
      case .riscv64(let snapshot): return snapshot.programCounter
      }
    }

    /// The architecture's interrupted stack pointer, whichever snapshot
    /// layout carried it.
    public var stackPointer: UInt64 {
      switch self {
      case .aarch64(let snapshot): return snapshot.stackPointer
      case .x64(let snapshot): return snapshot.stackPointer
      case .riscv64(let snapshot): return snapshot.stackPointer
      }
    }
  }

  /// Aarch64's architectural register snapshot in an exception offer or a
  /// crash report. The snapshot is exactly thirty-four u64 words: x0 through
  /// x30 in numeric order, then the stack pointer, program counter and
  /// processor state. It borrows the report's vector and copies nothing.
  public struct Aarch64RegisterSnapshot {
    /// Words of the canonical aarch64 snapshot.
    public static let wordCount = 34

    private let words: WordVector

    /// Nil unless `words` is exactly the canonical aarch64 snapshot. A wider
    /// or narrower vector is another architecture's layout or malformed
    /// evidence, never a partially decoded aarch64 snapshot.
    public init?(_ words: WordVector) {
      guard words.count == Self.wordCount else { return nil }
      self.words = words
    }

    /// General-purpose register x`index`, or nil when `index` is not 0...30.
    /// x31 is deliberately absent: in this layout the stack pointer is its
    /// own architectural word rather than another alias of x31.
    public func x(_ index: Int) -> UInt64? {
      guard index >= 0, index <= 30 else { return nil }
      return words.word(at: index)
    }

    /// The architectural stack pointer word after x30.
    public var stackPointer: UInt64 { words.word(at: 31) ?? 0 }
    /// The architectural program-counter word.
    public var programCounter: UInt64 { words.word(at: 32) ?? 0 }
    /// The architectural processor-state word.
    public var processorState: UInt64 { words.word(at: 33) ?? 0 }
  }

  /// One word of x64's crash-register snapshot. The raw value is the word's
  /// position in the canonical vector, not a stable hardware encoding. This
  /// is the cross-backend `user_regs_struct` order used by LibTessera's x64
  /// implementations: callee- and caller-save general registers first, then
  /// the original call number, instruction pointer, segments, flags, stack
  /// pointer and segment bases.
  public enum X64Register: Int, Sendable {
    case r15 = 0
    case r14, r13, r12, rbp, rbx, r11, r10, r9, r8, rax, rcx, rdx, rsi, rdi
    case originalRax, rip, cs, eflags, rsp, ss, fsBase, gsBase, ds, es, fs, gs
  }

  /// X64's architectural register snapshot in an exception offer or crash
  /// report. It is exactly twenty-seven u64 words in `X64Register` order and
  /// borrows the report's vector; decoding copies nothing and interprets no
  /// other width as a partial or padded x64 snapshot.
  public struct X64RegisterSnapshot {
    /// Words of the canonical x64 snapshot.
    public static let wordCount = 27

    private let words: WordVector

    /// Nil unless `words` is exactly the canonical x64 snapshot.
    public init?(_ words: WordVector) {
      guard words.count == Self.wordCount else { return nil }
      self.words = words
    }

    /// The word of `register`. Because the width was proved at initialization
    /// every case is present; malformed evidence never reaches this type.
    public func value(_ register: X64Register) -> UInt64 {
      words.word(at: register.rawValue) ?? 0
    }

    /// The architectural instruction-pointer word.
    public var instructionPointer: UInt64 { value(.rip) }
    /// The architectural stack-pointer word.
    public var stackPointer: UInt64 { value(.rsp) }
    /// The architectural flags word.
    public var flags: UInt64 { value(.eflags) }
  }

  /// One word of rv64's crash-register snapshot. The raw value is the word's
  /// position in the canonical vector, not a RISC-V instruction encoding.
  /// x0 is architecturally zero and therefore absent; the program counter is
  /// first, then x1 through x31 in architecture order using their ABI names.
  /// This is the same user-register shape used for core dumps and ptrace on
  /// rv64, keeping the layout cross-backend rather than exposing Tarwin's
  /// private supervisor trap-frame metadata.
  public enum Riscv64Register: Int, Sendable {
    case pc = 0
    case ra, sp, gp, tp, t0, t1, t2, s0, s1, a0, a1, a2, a3, a4, a5, a6, a7
    case s2, s3, s4, s5, s6, s7, s8, s9, s10, s11, t3, t4, t5, t6
  }

  /// Rv64's architectural register snapshot in an exception offer or crash
  /// report. It is exactly thirty-two u64 words in `Riscv64Register` order
  /// and borrows the report's vector; decoding copies nothing and interprets
  /// no other width as a partial or padded rv64 snapshot.
  public struct Riscv64RegisterSnapshot {
    /// Words of the canonical rv64 snapshot.
    public static let wordCount = 32

    private let words: WordVector

    /// Nil unless `words` is exactly the canonical rv64 snapshot.
    public init?(_ words: WordVector) {
      guard words.count == Self.wordCount else { return nil }
      self.words = words
    }

    /// The word of `register`. Because the width was proved at initialization
    /// every case is present; malformed evidence never reaches this type.
    public func value(_ register: Riscv64Register) -> UInt64 {
      words.word(at: register.rawValue) ?? 0
    }

    /// The architectural program-counter word.
    public var programCounter: UInt64 { value(.pc) }
    /// The architectural return-address word.
    public var returnAddress: UInt64 { value(.ra) }
    /// The architectural stack-pointer word.
    public var stackPointer: UInt64 { value(.sp) }
  }

  public let cause: Cause
  /// The never-reused exchange serial. It is the channel transaction word
  /// and the same serial passed to `debugAnswerException`.
  public let exchange: UInt64
  public let lane: Lane
  public let threadKoid: UInt64
  public let processKoid: UInt64
  public let faultingAddress: UInt64
  public let registers: WordVector
  public let backtrace: WordVector

  /// Interface version stamped on this train's exception event, as YYYYMM.
  public static let interfaceVersion: UInt32 = 202612

  /// The ordinal of `TarwinException/offer` in channel wire format v1.
  public static var ordinal: UInt64 {
    MessageHeader.ordinal(service: "TarwinException", method: "offer")
  }

  /// Decode and validate one canonical exception offer.
  ///
  /// Validation is exact rather than forgiving. The exchange must be nonzero,
  /// the ordinal, event flag and interface version must match, the reserved
  /// scalar must be zero, the cause and TIR-code combination must be the one
  /// spelling of a known cause, the thread and process identifiers must be
  /// nonzero, a thread or process lane must name exactly that faulting
  /// object, at least one register word must be present, vector counts must end
  /// exactly at the message end, and `handles` must be empty. No bytes outside
  /// `bytes` are read and no partial report is produced.
  public init?(wire bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>) {
    guard handles.isEmpty, bytes.count >= 80, bytes.count <= MessageEncoder.maximumBytes,
      bytes.baseAddress != nil,
      Wire.u64(bytes, 0) != 0,
      Wire.u64(bytes, 8) == Self.ordinal,
      Wire.u32(bytes, 16) == MessageFlags.event.rawValue,
      Wire.u32(bytes, 20) == Self.interfaceVersion,
      Wire.u32(bytes, 36) == 0
    else { return nil }

    guard
      let cause = Cause.wireDecoded(code: Wire.u32(bytes, 24), tirCode: Wire.u32(bytes, 32))
    else { return nil }

    let wireThreadKoid = Wire.u64(bytes, 40)
    let wireProcessKoid = Wire.u64(bytes, 48)
    guard wireThreadKoid != 0, wireProcessKoid != 0 else { return nil }

    let laneSubject = Wire.u64(bytes, 64)
    let lane: Lane
    switch (Wire.u32(bytes, 28), laneSubject != 0) {
    case (1, true):
      guard laneSubject == wireThreadKoid else { return nil }
      lane = .thread(threadKoid: laneSubject)
    case (2, true):
      guard laneSubject == wireProcessKoid else { return nil }
      lane = .process(processKoid: laneSubject)
    case (3, true): lane = .job(jobKoid: laneSubject)
    case (4, false): lane = .systemCrashHandler
    default: return nil
    }

    let registerCount64 = Wire.u64(bytes, 72)
    guard registerCount64 <= UInt64((bytes.count - 80) / 8), registerCount64 != 0 else {
      return nil
    }
    let registerCount = Int(registerCount64)
    let registerEnd = 80 + registerCount * 8
    guard registerEnd + 8 <= bytes.count else { return nil }
    let backtraceCount64 = Wire.u64(bytes, registerEnd)
    guard backtraceCount64 <= UInt64((bytes.count - registerEnd - 8) / 8) else { return nil }
    let backtraceCount = Int(backtraceCount64)
    let backtraceStart = registerEnd + 8
    let end = backtraceStart + backtraceCount * 8
    guard end == bytes.count else { return nil }

    let base = bytes.baseAddress!
    exchange = Wire.u64(bytes, 0)
    self.cause = cause
    self.lane = lane
    threadKoid = wireThreadKoid
    processKoid = wireProcessKoid
    faultingAddress = Wire.u64(bytes, 56)
    registers = WordVector(
      bytes: UnsafeRawBufferPointer(start: base + 80, count: registerCount * 8),
      count: registerCount)
    backtrace = WordVector(
      bytes: UnsafeRawBufferPointer(start: base + backtraceStart, count: backtraceCount * 8),
      count: backtraceCount)
  }
}

extension LibTessera {
  /// Train-private: bind `channel` as the exception channel of the thread,
  /// process or job named by `subject`, under the registered Debug resource.
  /// The subject handle's object type selects the lane; there is no mode word.
  ///
  /// Binding requires Inspect on the subject and Write on the channel. The
  /// kernel writes exception offers to the opposite end of that channel, so a
  /// debugger reads them on the endpoint it was given. Rebinding a lane
  /// replaces its previous handler atomically.
  public mutating func debugBindException(
    resource: Handle, subject: Handle, channel: Handle
  ) throws(TesseraError) {
    _ = try call(TarwinCall.debugBindException, resource.raw, subject.raw, channel.raw)
  }

  /// Train-private: remove the exception channel of the thread, process or
  /// job named by `subject`. An absent lane is `NotFound`; removing a lane
  /// never answers an exchange already offered through it.
  public mutating func debugUnbindException(resource: Handle, subject: Handle) throws(TesseraError)
  {
    _ = try call(TarwinCall.debugUnbindException, resource.raw, subject.raw)
  }

  /// Train-private: answer one open exception exchange through its selected
  /// handler channel. `thread` is the immutable thread kernel-object
  /// identifier copied from the offer, not a thread handle; `exchange` is
  /// the offer's transaction serial. Both are needed with the channel's
  /// object identity so stale, duplicated or cross-channel answers cannot
  /// consume the exchange. Read on `channel` proves that the caller can
  /// consume offers from it; no second Debug-resource proof is needed.
  public mutating func debugAnswerException(
    channel: Handle, thread: UInt64, exchange: UInt64, response: ExceptionReport.Answer
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.debugAnswerException, channel.raw, thread, exchange, response.rawValue)
  }
}
