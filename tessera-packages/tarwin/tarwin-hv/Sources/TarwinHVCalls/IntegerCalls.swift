import TarwinABI
import TarwinHV
import TarwinObject
import TarwinSyscall

public enum RegisterBufferAccess { case readFromCaller, writeToCaller }

public protocol RegisterCallContext {
  associatedtype Pin
  var userRange: Range<UInt64> { get }
  /// Invoke lookup inside the current caller's table read epoch. Only the retained result escapes.
  mutating func inCallerEpoch(_ lookup: (HandleReadView) -> PinResult) -> PinResult
  mutating func retire(_ object: UnsafePointer<ObjectHeader>)
  /// The retained header identifies one vCPU and keeps its backing alive across these operations.
  func integerCount(of cpu: UnsafePointer<ObjectHeader>) -> Int?
  /// Whether the backing offers register set `set` for this vCPU at all —
  /// its architecture and wired slots — independent of the caller's buffer,
  /// so the unsupported-feature refusal precedes all buffer validation and
  /// pinning. Must agree with the locked transfers below: a backing may not
  /// offer a set here and then perform it there, nor refuse there a set it
  /// offered here.
  func offersRegisterSet(_ cpu: UnsafePointer<ObjectHeader>, set: UInt64) -> Bool
  /// The exact word count of an offered architecture-specific context set
  /// (x64 sets four through six, rv64 and aarch64 sets four through seven),
  /// or nil when this backing does not offer it. The default is the x64
  /// layout. rv64 interrupt files use selector five with the IMSIC state
  /// width; rv64's vector unit and aarch64's scalable-vector surface use
  /// selector seven with their machine's maximum-length evidence. The
  /// backing's answer must agree with `offersRegisterSet` and its transfer
  /// implementation.
  func registerSetWordCount(_ cpu: UnsafePointer<ObjectHeader>, set: UInt64) -> Int?
  /// Hold the same lock as run's begin/finish transitions for the entire body.
  mutating func withStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>, _ body: (VirtualCpuState, GuestIntegerRegisters) -> HvError
  ) -> HvError
  /// The same lock, for register sets 1 (program state) and 2 (exit
  /// completion). The default refuses both, for a vCPU backing that has not
  /// wired its program-state slots.
  mutating func withProgramStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, GuestProgramRegisters, inout ExitCompletion) -> HvError
  ) -> HvError
  /// The same lock, for register set 3 (x64 system state). The default
  /// refuses it: other architectures, or a backing without the save area.
  mutating func withSystemStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, X64SystemRegisters) -> HvError
  ) -> HvError
  /// The same lock, for architecture context sets at and above selector 4
  /// (x64 sets 4, 5 and 6 are HV-028; rv64 additionally has the
  /// length-variable vector-unit set 7, and aarch64 uses the same
  /// architecture-specific selector for scalable-vector/SME state). `pin`
  /// holds the set's whole word
  /// count. The implementation,
  /// with the lock held: refuses a running vCPU and one whose exit is still
  /// owed its completion as `.busy`; for a read brings its state up to date
  /// and copies it to the caller; for a write copies the caller's words
  /// into storage of its own first, then validates that copy
  /// (`X64ExtendedRegisters.valid`, `X64LocalApicRegisters.restore`,
  /// `X64VectorState.valid`, `RVVectorUnitState.valid`,
  /// `ArmScalableVectorState.valid`) and installs it or
  /// returns `.invalid` with nothing changed. The default refuses the sets:
  /// other architectures,
  /// or a backing without them.
  mutating func transferContextState(
    _ cpu: UnsafePointer<ObjectHeader>, set: UInt64, write: Bool, pin: Pin
  ) -> HvError
  /// Fault in, check permissions and pin the entire range in the caller's address space, or return nil.
  /// Failure must release any partial reservation. A successful pin makes both copies nonfaulting.
  mutating func pinWords(at address: UInt64, count: Int, access: RegisterBufferAccess) -> Pin?
  /// Copy all pinned words, without byte conversion, faults or further validation.
  mutating func read(_ pin: Pin, into words: UnsafeMutableBufferPointer<UInt64>)
  mutating func write(_ pin: Pin, from words: UnsafeBufferPointer<UInt64>)
  mutating func unpin(_ pin: Pin)
}

extension RegisterCallContext {
  public func registerSetWordCount(_ cpu: UnsafePointer<ObjectHeader>, set: UInt64) -> Int? {
    switch set {
    case GuestRegisterSet.extended: return X64ExtendedRegisters.wordCount
    case GuestRegisterSet.interruptController: return X64ApicState.wordCount
    case GuestRegisterSet.vector: return X64VectorState.wordCount
    default: return nil
    }
  }
  public mutating func withProgramStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, GuestProgramRegisters, inout ExitCompletion) -> HvError
  ) -> HvError { .featureUnavailable }
  public mutating func withSystemStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, X64SystemRegisters) -> HvError
  ) -> HvError { .featureUnavailable }
  public mutating func transferContextState(
    _ cpu: UnsafePointer<ObjectHeader>, set: UInt64, write: Bool, pin: Pin
  ) -> HvError { .featureUnavailable }
}

/// Private train ABI: (vCPU handle, set selector, user address, word count).
/// Set 0 is the integer bank, set 1 the program state (pc, flags), set 2 the
/// stopped exit's completion value, set 3 the x64 system state
/// (`GuestRegisterSet`), sets 4 to 6 the rest of an x64 vCPU's context
/// (extended state, local APIC, vector state) and the architecture context
/// surfaces other ISAs expose through the same selectors. rv64 set 7 is the
/// machine-length vector-unit surface; on aarch64 it is the maximum-length
/// scalable-vector/SME surface.
public struct IntegerRegisterCalls<C: RegisterCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.virtualCpuGetRegisters || number == TarwinCall.virtualCpuSetRegisters
      ? 4 : nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false  // All four arguments fit in the register window on each ISA.
  }

  private func error(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else { return error(10) }
    guard words.count == 4 else { return error(1) }
    let get = number == TarwinCall.virtualCpuGetRegisters
    let right: UInt64 = get ? 1 << 2 : 1 << 9  // Read / Manage
    switch context.inCallerEpoch({
      $0.pinWithinEpoch(words[0], kind: TarwinKind.virtualCpu, need: right)
    }) {
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .found(let grant):
      let result = transfer(grant.header, number, get, words)
      grant.drop { context.retire($0) }
      return result
    }
  }

  private func result(_ status: HvError) -> CallResult {
    switch status {
    case .ok: return CallResult()
    case .busy: return error(22)
    case .outOfMemory: return error(30)
    case .invalid: return error(1)
    case .featureUnavailable: return error(10)
    default: return error(23)
    }
  }

  private mutating func transfer(
    _ cpu: UnsafePointer<ObjectHeader>, _ number: UInt64, _ get: Bool,
    _ args: UnsafeBufferPointer<UInt64>
  ) -> CallResult {
    let set = args[1]
    let n: Int
    switch set {
    case GuestRegisterSet.integer:
      guard let count = context.integerCount(of: cpu), count == 16 || count == 32 else {
        return error(23)
      }
      n = count
    case GuestRegisterSet.program: n = GuestRegisterSet.programWordCount
    case GuestRegisterSet.completion: n = GuestRegisterSet.completionWordCount
    case GuestRegisterSet.system: n = X64SystemRegisters.wordCount
    case GuestRegisterSet.extended, GuestRegisterSet.interruptController, GuestRegisterSet.vector,
      GuestRegisterSet.vectorUnit:
      guard let count = context.registerSetWordCount(cpu, set: set) else { return error(10) }
      n = count
    default: return error(10)
    }
    guard context.offersRegisterSet(cpu, set: set) else { return error(10) }
    let address = args[2]
    let range = context.userRange
    guard args[3] == UInt64(n), address != 0,
      syscallTailInRange(address, UInt64(n) * 8, range.lowerBound, range.upperBound),
      let pin = context.pinWords(
        at: address, count: n, access: get ? .writeToCaller : .readFromCaller)
    else { return error(1) }
    defer { context.unpin(pin) }
    if set >= GuestRegisterSet.extended {
      // Too large for this frame: the vCPU's backing holds the words.
      return result(context.transferContextState(cpu, set: set, write: !get, pin: pin))
    }
    return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 32) { scratch in
      let bank = UnsafeMutableBufferPointer(rebasing: scratch[..<n])
      if !get {
        context.read(pin, into: bank)
        for i in bank.indices { bank[i] = UInt64(littleEndian: bank[i]) }
      }
      let status: HvError
      if set == GuestRegisterSet.integer {
        status = context.withStateLocked(cpu) { state, registers in
          registers.transfer(number, cpu: state, words: bank)
        }
      } else if set == GuestRegisterSet.system {
        status = context.withSystemStateLocked(cpu) { state, system in
          system.transfer(number, cpu: state, words: bank)
        }
      } else {
        status = context.withProgramStateLocked(cpu) { state, program, completion in
          set == GuestRegisterSet.program
            ? program.transfer(number, cpu: state, completion: &completion, words: bank)
            : transferCompletion(number, cpu: state, completion: &completion, words: bank)
        }
      }
      if status == .ok, get {
        for i in bank.indices { bank[i] = bank[i].littleEndian }
        context.write(pin, from: UnsafeBufferPointer(bank))
      }
      return result(status)
    }
  }
}
