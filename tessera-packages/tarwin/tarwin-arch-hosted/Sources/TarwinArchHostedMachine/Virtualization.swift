import KCore

// Virtualization hardware (section 23): the stage-two translation of a
// guest's physical addresses, a guest CPU the hardware runs until
// something needs the hypervisor, and the list registers through which
// the kernel's interrupt controller hands the guest its interrupts
// (section 23.4). The guest is real guest code: instructions in guest
// memory, fetched and executed through stage two, so what the kernel
// maps, protects, unmaps and invalidates decides what the guest can do,
// as it does on hardware.

/// What a stage-two mapping allows the guest.
public struct HostedGuestAccess: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let read = HostedGuestAccess(rawValue: 1)
  public static let write = HostedGuestAccess(rawValue: 2)
  public static let execute = HostedGuestAccess(rawValue: 4)
  var isValid: Bool { !isEmpty && rawValue <= 7 }
}

/// The uncached stage-two table answer for one guest byte address.
///
/// This is the table walk a composed software executor needs, not the cached
/// translation a CPU in the guest uses: it reflects edits immediately and a
/// write lookup marks the table entry dirty exactly as a hardware write walk
/// does. The host address includes the byte offset inside its page.
public enum HostedGuestTranslation: Equatable, Sendable {
  /// The byte is translated to a host address with the page's complete
  /// access set.
  case translated(hostAddress: UInt64, access: HostedGuestAccess)
  /// No stage-two entry covers the byte.
  case missing
  /// An entry covers the byte but not the requested access.
  case permission
}

struct HostedStageTwoEntry {
  var host: UInt
  var access: HostedGuestAccess
  /// Set by the hardware on the first store through the entry.
  var dirty = false
}

/// The stage-two tables of one virtual machine, edited by the kernel. No
/// edit touches any CPU's translation cache.
public final class HostedGuestSpace: @unchecked Sendable {
  public let pageBytes: Int
  /// Guest physical addresses are below this.
  public let addressLimit: UInt64
  fileprivate let pageShift: UInt64
  private let lock = HostMonitor()
  private var pages: [UInt64: HostedStageTwoEntry] = [:]
  private var dirtyCount = 0

  fileprivate init(pageBytes: Int, addressLimit: UInt64) {
    self.pageBytes = pageBytes
    self.addressLimit = addressLimit
    pageShift = UInt64(pageBytes.trailingZeroBitCount)
  }

  private func range(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < addressLimit,
      UInt64(pageCount) <= (addressLimit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// Maps whole host pages at a guest physical address. Refused, with
  /// nothing mapped, over a page that is already mapped.
  @discardableResult
  public func map(
    _ address: UInt64, host: UnsafeMutableRawPointer, pageCount: Int, access: HostedGuestAccess
  ) -> Bool {
    let hostBase = UInt(bitPattern: host)
    guard
      let range = range(address, pageCount), access.isValid,
      hostBase & UInt(pageBytes - 1) == 0,
      UInt(pageCount) <= (UInt.max - hostBase) / UInt(pageBytes)
    else { return false }
    return lock.withLock {
      for offset in 0..<range.count where pages[range.first + offset] != nil { return false }
      for offset in 0..<range.count {
        pages[range.first + offset] = HostedStageTwoEntry(
          host: hostBase + UInt(offset) * UInt(pageBytes), access: access)
      }
      return true
    }
  }

  /// Unmaps a range, skipping pages that are not mapped; returns how many
  /// were, nil for a bad range. A page's dirty state goes with it.
  @discardableResult
  public func unmap(_ address: UInt64, pageCount: Int) -> Int? {
    guard let range = range(address, pageCount) else { return nil }
    return lock.withLock {
      var removed = 0
      for offset in 0..<range.count {
        guard let entry = pages.removeValue(forKey: range.first + offset) else { continue }
        removed += 1
        if entry.dirty { dirtyCount -= 1 }
      }
      return removed
    }
  }

  /// Changes the access of every mapped page in a range; false, changing
  /// nothing, when a page of it is not mapped.
  @discardableResult
  public func protect(_ address: UInt64, pageCount: Int, access: HostedGuestAccess) -> Bool {
    guard let range = range(address, pageCount), access.isValid else { return false }
    return lock.withLock {
      for offset in 0..<range.count where pages[range.first + offset] == nil { return false }
      for offset in 0..<range.count { pages[range.first + offset]?.access = access }
      return true
    }
  }

  /// Walks the stage-two tables once for one byte address.
  ///
  /// `access` must be exactly one of `.read`, `.write` or `.execute`; any
  /// other set is answered as a permission fault. A write uses the same table
  /// dirty update as a hardware write walk, so software that executes a guest
  /// access through this answer cannot make the store invisible to dirty
  /// logging. No CPU translation cache is read or changed: invalidation
  /// behavior remains visible to real guest execution.
  public func translation(at address: UInt64, for access: HostedGuestAccess)
    -> HostedGuestTranslation
  {
    guard access == .read || access == .write || access == .execute else { return .permission }
    guard address < addressLimit else { return .missing }
    let page = address >> pageShift
    guard let entry = access == .write ? walkForStore(page) : walk(page) else { return .missing }
    guard entry.access.contains(access) else { return .permission }
    let host = UInt64(entry.host) + (address & UInt64(pageBytes - 1))
    return .translated(hostAddress: host, access: entry.access)
  }

  public var mappedPageCount: Int { lock.withLock { pages.count } }

  /// How many mapped pages the hardware has marked dirty.
  public var dirtyPageCount: Int { lock.withLock { dirtyCount } }

  /// Reads the hardware's dirty marks of a range into a bitmap, bit `n` of
  /// the range in bit `n % 64` of word `n / 64`, and with `clear` takes
  /// them back. A CPU that cached a page's translation after storing
  /// through it does not mark the page again until that translation is
  /// invalidated: clearing without invalidating loses later stores, as on
  /// hardware. Returns the number of dirty pages, nil for a bad range or
  /// a bitmap too small for it.
  public func collectDirty(
    _ address: UInt64, pageCount: Int, clear: Bool, into bitmap: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    guard let range = range(address, pageCount), bitmap.count >= (pageCount + 63) / 64 else {
      return nil
    }
    for word in 0..<(pageCount + 63) / 64 { bitmap[word] = 0 }
    return lock.withLock {
      var found = 0
      // Nothing dirty anywhere: nothing to read in the range either.
      guard dirtyCount > 0 else { return 0 }
      for offset in 0..<range.count {
        guard pages[range.first + offset]?.dirty == true else { continue }
        bitmap[Int(offset / 64)] |= UInt64(1) << (offset % 64)
        found += 1
        if clear {
          pages[range.first + offset]?.dirty = false
          dirtyCount -= 1
        }
      }
      return found
    }
  }

  func walk(_ page: UInt64) -> HostedStageTwoEntry? { lock.withLock { pages[page] } }

  /// The hardware's dirty update during a store's walk: the entry as it
  /// is now, marked dirty when it still allows the store.
  func walkForStore(_ page: UInt64) -> HostedStageTwoEntry? {
    lock.withLock {
      guard var entry = pages[page] else { return nil }
      if entry.access.contains(.write), !entry.dirty {
        entry.dirty = true
        pages[page] = entry
        dirtyCount += 1
      }
      return entry
    }
  }
}

/// One instruction of the hosted guest instruction set. Registers are
/// `0 ..< HostedGuestCPU.registerCount`.
public enum HostedGuestInstruction: Equatable, Sendable {
  case move(register: Int, value: UInt64)
  case add(register: Int, value: UInt64)
  /// Loads `width` bytes (1, 2, 4 or 8) at `registers[base] + offset`.
  case load(register: Int, base: Int, offset: UInt64, width: Int)
  case store(register: Int, base: Int, offset: UInt64, width: Int)
  case branch(to: UInt64)
  case branchIfNotZero(register: Int, to: UInt64)
  case hypercall(UInt16)
  case readSystemRegister(id: UInt32, register: Int)
  case writeSystemRegister(id: UInt32, register: Int)
  case waitForInterrupt
  /// The guest's virtual counter: the machine's less the offset the
  /// kernel gave the guest CPU.
  case readCounter(register: Int)
  case maskInterrupts
  case unmaskInterrupts
  /// Where the guest takes its interrupts.
  case setInterruptVector(UInt64)
  /// Acknowledges the first pending list register, or else the lowest
  /// deliverable interrupt of the guest CPU's interrupt file, and reads
  /// its number into the register; `HostedGuestCPU.spuriousInterrupt`
  /// when nothing is pending.
  case acknowledgeInterrupt(register: Int)
  /// Ends the acknowledged interrupt whose number is in the register.
  case endInterrupt(register: Int)
  case returnFromInterrupt
  case breakpoint
  case shutdown
  case reset
  /// What a guest gets out of the CPU's buffers by sampling them
  /// (section 25.8): the data something else left there, or zero.
  case sampleBuffers(register: Int)
  /// Where the predictor would send a guest branch that something else
  /// trained, or zero.
  case samplePredictor(register: Int)
  /// Reads `width` bytes (1, 2 or 4) from an x64 I/O port into the low
  /// bytes of the register. Not an instruction on a unit without port I/O.
  case readPort(port: UInt16, register: Int, width: Int)
  /// Writes the low `width` bytes (1, 2 or 4) of the register to an x64
  /// I/O port. Not an instruction on a unit without port I/O.
  case writePort(port: UInt16, register: Int, width: Int)
  /// A confidential guest asks the hardware for an attestation report
  /// (section 23.6 item 2, `ConfidentialGuests.swift`): the challenge is
  /// the `HostedAttestationReport.challengeByteCount` bytes at the address
  /// in the first register, and the report is written at the address in
  /// the second. Both are private memory. No instruction of any other
  /// guest.
  case attest(challenge: Int, report: Int)
  /// A guest hypervisor enters its own guest (section 23.6 item 1). The
  /// hardware never runs that guest itself: on a guest CPU with nested
  /// virtualization on, the instruction leaves the guest with
  /// `HostedGuestExit.nestedEntry`; on any other it is no instruction.
  case enterGuest

  /// Bytes an encoded instruction takes in guest memory.
  public static let byteCount = 16

  var encoded: (UInt64, UInt64) {
    func word(_ opcode: UInt64, _ a: Int = 0, _ b: Int = 0, _ c: UInt64 = 0) -> UInt64 {
      opcode | UInt64(UInt8(truncatingIfNeeded: a)) << 8 | UInt64(UInt8(truncatingIfNeeded: b)) << 16
        | c << 24
    }
    switch self {
    case .move(let register, let value): return (word(1, register), value)
    case .add(let register, let value): return (word(2, register), value)
    case .load(let register, let base, let offset, let width):
      return (word(3, register, base, UInt64(UInt8(truncatingIfNeeded: width))), offset)
    case .store(let register, let base, let offset, let width):
      return (word(4, register, base, UInt64(UInt8(truncatingIfNeeded: width))), offset)
    case .branch(let to): return (word(5), to)
    case .branchIfNotZero(let register, let to): return (word(6, register), to)
    case .hypercall(let immediate): return (word(7), UInt64(immediate))
    case .readSystemRegister(let id, let register): return (word(8, register), UInt64(id))
    case .writeSystemRegister(let id, let register): return (word(9, register), UInt64(id))
    case .waitForInterrupt: return (word(10), 0)
    case .readCounter(let register): return (word(11, register), 0)
    case .maskInterrupts: return (word(12), 0)
    case .unmaskInterrupts: return (word(13), 0)
    case .setInterruptVector(let address): return (word(14), address)
    case .acknowledgeInterrupt(let register): return (word(15, register), 0)
    case .endInterrupt(let register): return (word(16, register), 0)
    case .returnFromInterrupt: return (word(17), 0)
    case .breakpoint: return (word(18), 0)
    case .shutdown: return (word(19), 0)
    case .reset: return (word(20), 0)
    case .sampleBuffers(let register): return (word(21, register), 0)
    case .samplePredictor(let register): return (word(22, register), 0)
    case .attest(let challenge, let report): return (word(23, challenge, report), 0)
    case .enterGuest: return (word(24), 0)
    case .readPort(let port, let register, let width):
      return (word(25, register), UInt64(port) | UInt64(width) << 16)
    case .writePort(let port, let register, let width):
      return (word(26, register), UInt64(port) | UInt64(width) << 16)
    }
  }

  /// Nil for an encoding that is no instruction.
  init?(_ first: UInt64, _ second: UInt64) {
    let a = Int((first >> 8) & 0xFF)
    let b = Int((first >> 16) & 0xFF)
    let c = Int((first >> 24) & 0xFF)
    guard first >> 32 == 0, a < HostedGuestCPU.registerCount, b < HostedGuestCPU.registerCount
    else { return nil }
    let opcode = first & 0xFF
    if opcode != 3, opcode != 4, c != 0 { return nil }
    switch opcode {
    case 1: self = .move(register: a, value: second)
    case 2: self = .add(register: a, value: second)
    case 3, 4:
      guard c == 1 || c == 2 || c == 4 || c == 8 else { return nil }
      self =
        opcode == 3
        ? .load(register: a, base: b, offset: second, width: c)
        : .store(register: a, base: b, offset: second, width: c)
    case 5: self = .branch(to: second)
    case 6: self = .branchIfNotZero(register: a, to: second)
    case 7:
      guard second <= UInt64(UInt16.max) else { return nil }
      self = .hypercall(UInt16(second))
    case 8, 9:
      guard second <= UInt64(UInt32.max) else { return nil }
      self =
        opcode == 8
        ? .readSystemRegister(id: UInt32(second), register: a)
        : .writeSystemRegister(id: UInt32(second), register: a)
    case 10: self = .waitForInterrupt
    case 11: self = .readCounter(register: a)
    case 12: self = .maskInterrupts
    case 13: self = .unmaskInterrupts
    case 14: self = .setInterruptVector(second)
    case 15: self = .acknowledgeInterrupt(register: a)
    case 16: self = .endInterrupt(register: a)
    case 17: self = .returnFromInterrupt
    case 18: self = .breakpoint
    case 19: self = .shutdown
    case 20: self = .reset
    case 21: self = .sampleBuffers(register: a)
    case 22: self = .samplePredictor(register: a)
    case 23: self = .attest(challenge: a, report: b)
    case 24: self = .enterGuest
    case 25, 26:
      let width = Int((second >> 16) & 0xFF)
      guard second >> 24 == 0, width == 1 || width == 2 || width == 4 else { return nil }
      self =
        opcode == 25
        ? .readPort(port: UInt16(truncatingIfNeeded: second), register: a, width: width)
        : .writePort(port: UInt16(truncatingIfNeeded: second), register: a, width: width)
    default: return nil
    }
  }

  /// Writes a program into host memory that a guest space will map, as a
  /// loader does with a guest image. The memory must hold
  /// `instructions.count * byteCount` bytes.
  public static func assemble(
    _ instructions: [HostedGuestInstruction], into memory: UnsafeMutableRawPointer
  ) {
    for (index, instruction) in instructions.enumerated() {
      let (first, second) = instruction.encoded
      memory.storeBytes(of: first.littleEndian, toByteOffset: index * byteCount, as: UInt64.self)
      memory.storeBytes(
        of: second.littleEndian, toByteOffset: index * byteCount + 8, as: UInt64.self)
    }
  }
}

/// A stage-two fault: the guest touched a guest physical address its
/// space does not map, or not for that access. The kernel either repairs
/// the mapping and enters again, or reports the access to the VMM as MMIO
/// and completes the instruction itself.
public struct HostedStageTwoFault: Equatable, Sendable {
  public let address: UInt64
  /// `.read`, `.write` or `.execute` (an instruction fetch).
  public let access: HostedGuestAccess
  /// True when the page is mapped without the access; false when nothing
  /// is mapped there or the address is beyond the guest's.
  public let isPermission: Bool
  /// For a load or store: its width in bytes, the register it transfers
  /// and, for a store, the value. Zero for a fetch.
  public let width: Int
  public let register: Int
  public let value: UInt64
}

/// An x64 port-I/O access the guest made. A read's value is zero: the
/// kernel's port emulation supplies it in `register` and skips the
/// instruction. A write's value is the low `width` bytes of the register.
public struct HostedPortIOAccess: Equatable, Sendable {
  public let port: UInt16
  public let isWrite: Bool
  public let width: Int
  public let register: Int
  public let value: UInt64
}

public enum HostedGuestException: Equatable, Sendable {
  /// The bytes at the program counter are no instruction.
  case undefinedInstruction
  case misalignedProgramCounter
  /// A confidential guest fetched an instruction from memory the host
  /// shares with it, or named such memory for an attestation: the host
  /// could have chosen what it runs or signs.
  case unprotectedAccess
}

/// Why the hardware left the guest (section 23.3). The program counter is
/// left at the instruction for everything but a hypercall, which is left
/// behind: the kernel completes or skips a trapped instruction with
/// `skipInstruction`, or enters again to retry it.
public enum HostedGuestExit: Equatable, Sendable {
  case stageTwoFault(HostedStageTwoFault)
  case hypercall(UInt16)
  case systemRegister(id: UInt32, isWrite: Bool, register: Int)
  /// Port I/O (x64, section 23.3). The program counter is left at the
  /// instruction; the kernel emulates the port, supplies a read's
  /// register, and skips the instruction.
  case portIO(HostedPortIOAccess)
  /// The guest waits and neither a list register nor its interrupt file
  /// holds a pending interrupt. Entered again, the instruction completes
  /// once one does.
  case waitForInterrupt
  /// A physical interrupt is pending for the CPU, whatever its interrupt
  /// mask: the kernel takes it at its next delivery point. A kick is
  /// this: the inter-processor interrupt another CPU sent.
  case hostInterrupt
  /// The guest ended its last list-register interrupt and the guest CPU
  /// asks for that to be reported, so the kernel can load more.
  case maintenance
  case exception(HostedGuestException)
  case breakpoint
  case shutdown
  case reset
  /// The instruction budget given to `enter` ran out.
  case budget
  /// `HostedGuestCPU.requestExit` ended the run. A request made while no
  /// CPU is in the guest is latched and ends the next run before its first
  /// instruction; one made during a run is reported instead of whatever
  /// exit the run was taking, and is consumed once.
  case canceled
  /// A guest hypervisor executed `enterGuest` on a guest CPU with nested
  /// virtualization on. The program counter is left at the instruction:
  /// the kernel runs the inner guest itself and, when that guest needs
  /// its hypervisor, skips the instruction and enters this one again.
  case nestedEntry
}

/// One list register: a virtual interrupt the kernel's controller has
/// handed to the guest.
public enum HostedListRegister: Equatable, Sendable {
  case empty
  case pending(UInt32)
  /// Acknowledged by the guest and not yet ended.
  case active(UInt32)
}

/// One guest CPU's state. While it is in the guest it belongs to the
/// hardware: every accessor then answers nil or false, and the kernel
/// kicks the CPU out of the guest first.
///
/// The state of a confidential guest's CPU (`isConfidential`, made by
/// `HostedConfidentialGuest.makeCPU`) is the hardware's at all times. The
/// kernel reads and writes only the registers the guest's last exit
/// disclosed, never sees or sets the program counter or the interrupt
/// mask, and skips only an instruction whose effect the guest asked it
/// to supply (`ConfidentialGuests.swift`).
public final class HostedGuestCPU: @unchecked Sendable {
  public static let registerCount = 31
  public static let listRegisterCount = 4
  /// What `acknowledgeInterrupt` reads when nothing is pending.
  public static let spuriousInterrupt: UInt64 = 1023
  /// System registers `nestedRegisterBase ..< nestedRegisterBase +
  /// pageBytes / 8` are the ones a guest hypervisor keeps its own
  /// guest's state in (section 23.6 item 1).
  public static let nestedRegisterBase: UInt32 = 0x8000_0000
  /// Registers `0 ..< hypercallRegisterCount` are what a confidential
  /// guest discloses, and takes back, over a hypercall.
  public static let hypercallRegisterCount = 7

  private let lock = HostMonitor()
  private var running = false
  /// A cancellation request, atomic because any thread may make one while
  /// the hardware owns the rest of the state.
  let exitRequest = KernelAtomicUInt32(0)
  var registers = [UInt64](repeating: 0, count: HostedGuestCPU.registerCount)
  var pc: UInt64 = 0
  var masked = true
  var vector: UInt64 = 0
  var link: UInt64 = 0
  var linkMasked = true
  var lists = [HostedListRegister](
    repeating: .empty, count: HostedGuestCPU.listRegisterCount)
  var offset: UInt64 = 0
  /// The guest counter's fixed-point multiplier against the machine's
  /// counter (`HostedVirtualizationUnit.guestCounterScaleOne` is one).
  var counterScale: UInt64 = HostedVirtualizationUnit.guestCounterScaleOne
  var maintenance = false
  var executed: UInt64 = 0
  var file: HostedGuestInterruptFile?
  /// The confidential guest this is a CPU of.
  let owner: HostedConfidentialGuest?
  /// Registers the last exit lets the kernel read, and write, as bits.
  var disclosed: UInt32 = 0
  var accepted: UInt32 = 0
  /// Whether the last exit left an instruction the kernel may complete.
  var completable = false
  /// Where the hardware keeps a guest hypervisor's registers, nil when
  /// nested virtualization is off for this guest CPU.
  var nestedRegisterPage: UInt64?

  public init() { owner = nil }

  init(owner: HostedConfidentialGuest, entry: UInt64) {
    self.owner = owner
    pc = entry
  }

  /// Whether this is a confidential guest's CPU.
  public var isConfidential: Bool { owner != nil }

  /// Whether nested virtualization is on for this guest CPU
  /// (`HostedVirtualizationUnit.setNestedVirtualization`).
  public var hasNestedVirtualization: Bool { lock.withLock { nestedRegisterPage != nil } }

  /// The interrupt file the hardware delivers from while the CPU is in
  /// the guest (`DirectInjection.swift`); nil for none.
  public var interruptFile: HostedGuestInterruptFile? { lock.withLock { file } }

  /// Gives the guest CPU an interrupt file, or takes it away. False
  /// while in the guest.
  @discardableResult
  public func setInterruptFile(_ value: HostedGuestInterruptFile?) -> Bool {
    idle { () -> Bool? in
      file = value
      return true
    } ?? false
  }

  func begin() -> Bool {
    lock.withLock {
      guard !running else { return false }
      running = true
      // What the last exit disclosed is withdrawn by the next entry.
      disclosed = 0
      accepted = 0
      completable = false
      return true
    }
  }

  func end() { lock.withLock { running = false } }

  func idle<R>(_ body: () -> R?) -> R? { lock.withLock { running ? nil : body() } }

  /// True while a CPU is in the guest with this state.
  public var isInGuest: Bool { lock.withLock { running } }

  /// Asks the run of this guest CPU to end (section 23.3's
  /// `VirtualCpu.requestExit`). The request is a latch: made outside a run
  /// it cancels the next one, and every run consumes it at most once. It is
  /// safe to call from any thread, including the thread inside `enter`.
  public func requestExit() {
    exitRequest.storeSeqCst(1)
  }

  /// Consumes a latched exit request without entering the guest.
  ///
  /// This is for a software executor that composes with the same vCPU, such
  /// as nested virtualization's inner-guest engine: the request is the one
  /// run-control latch of the outer vCPU and must be reported once across the
  /// whole composition, never again to the outer hardware entry. Ordinary
  /// callers use `requestExit` and receive the answer as `.canceled` from
  /// `HostedVirtualizationUnit.enter` instead of consuming the latch.
  public func consumeExitRequest() -> Bool {
    exitRequest.exchangeRelease(0) != 0
  }

  public func register(_ index: Int) -> UInt64? {
    idle {
      guard index >= 0, index < Self.registerCount else { return nil }
      if owner != nil, disclosed & (UInt32(1) << UInt32(index)) == 0 { return nil }
      return registers[index]
    }
  }

  @discardableResult
  public func setRegister(_ index: Int, _ value: UInt64) -> Bool {
    idle { () -> Bool? in
      guard index >= 0, index < Self.registerCount else { return false }
      if owner != nil, accepted & (UInt32(1) << UInt32(index)) == 0 { return false }
      registers[index] = value
      return true
    } ?? false
  }

  public var programCounter: UInt64? { idle { owner == nil ? pc : nil } }

  @discardableResult
  public func setProgramCounter(_ value: UInt64) -> Bool {
    idle { () -> Bool? in
      guard owner == nil else { return false }
      pc = value
      return true
    } ?? false
  }

  /// Moves past the instruction a trap left the program counter at. On
  /// a confidential guest's CPU only once, and only after an exit whose
  /// instruction the guest left to the host: a load or store of shared
  /// memory, or a system register access.
  @discardableResult
  public func skipInstruction() -> Bool {
    idle { () -> Bool? in
      if owner != nil {
        guard completable else { return false }
        completable = false
        accepted = 0
      }
      pc &+= UInt64(HostedGuestInstruction.byteCount)
      return true
    } ?? false
  }

  /// Whether the guest has its interrupts masked. A guest CPU starts masked.
  public var interruptsMasked: Bool? { idle { owner == nil ? masked : nil } }

  /// What the guest's counter reads below the scaled machine counter
  /// (section 23.4). The difference wraps with the counter.
  @discardableResult
  public func setCounterOffset(_ value: UInt64) -> Bool {
    idle { () -> Bool? in
      // A confidential guest's time does not move under it once it runs.
      if let owner, !owner.isNew { return false }
      offset = value
      return true
    } ?? false
  }

  /// The counter scaling the kernel last gave this guest CPU, in the
  /// fixed-point units of `HostedVirtualizationUnit.guestCounterScaleOne`.
  public var counterScaling: UInt64? { idle { counterScale } }

  /// Whether ending the last list-register interrupt leaves the guest.
  @discardableResult
  public func setMaintenanceExit(_ enabled: Bool) -> Bool {
    idle { () -> Bool? in
      maintenance = enabled
      return true
    } ?? false
  }

  public func listRegister(_ index: Int) -> HostedListRegister? {
    idle { index >= 0 && index < Self.listRegisterCount ? lists[index] : nil }
  }

  /// Loads a list register. False for a bad index or while in the guest.
  @discardableResult
  public func setListRegister(_ index: Int, _ value: HostedListRegister) -> Bool {
    idle { () -> Bool? in
      guard index >= 0, index < Self.listRegisterCount else { return false }
      lists[index] = value
      return true
    } ?? false
  }

  /// Instructions the guest has completed.
  public var instructionCount: UInt64? { idle { owner == nil ? executed : nil } }

  var hasPending: Bool {
    for list in lists { if case .pending = list { return true } }
    return file?.deliverableNow ?? false
  }

  var listsEmpty: Bool { !lists.contains { $0 != .empty } }
}

extension HostedMachine {
  /// Whether a physical interrupt is pending for the CPU, masked or not.
  func physicalInterruptPending(on cpu: HostedCPU) -> Bool {
    if cpu.attention.loadSeqCst() != 0 { return true }
    if cpu.deadline != .max, counter() >= cpu.deadline { return true }
    let alarm = cpu.wakeAlarm.loadAcquire()
    return alarm != .max && counter() >= alarm
  }

  /// Whether a physical interrupt is pending for the calling hosted CPU,
  /// masked or not.
  ///
  /// Guest execution itself consumes this edge inside
  /// `HostedVirtualizationUnit.enter`. The public read exists for software
  /// executors composed with that hardware, especially the nested
  /// virtualization engine, so they apply the same outer run-control rule
  /// rather than substituting a test interrupt flag. False when the caller
  /// executes for no hosted CPU.
  public func physicalInterruptPendingForCurrentCPU() -> Bool {
    guard let cpu = current() else { return false }
    return physicalInterruptPending(on: cpu)
  }
}

/// The virtualization hardware of a machine's CPUs.
///
/// A CPU in a guest translates through the space and identifier it was
/// entered with. What it has cached is found by identifier and page
/// alone, and stays until an invalidation names it, so a missing
/// invalidation after an unmap, a protect or a dirty-log clear, or an
/// identifier reused without one, shows as it would on hardware.
public final class HostedVirtualizationUnit: @unchecked Sendable {
  public let machine: HostedMachine
  public let pageBytes: Int
  /// Guest physical addresses have this many bits.
  public let guestAddressBits: Int
  /// Identifiers are `0 ..< identifierCount`.
  public let identifierCount: Int
  /// Whether the unit has broadcast stage-two invalidation.
  public let hasBroadcast: Bool
  /// Whether guest CPUs can have interrupt files (`makeInterruptFile`).
  public let hasDirectInjection: Bool
  /// Whether a guest can be given virtualization of its own
  /// (`setNestedVirtualization`, section 23.6 item 1).
  public let hasNestedVirtualization: Bool
  /// Whether the unit makes confidential guests
  /// (`makeConfidentialGuest`, section 23.6 item 2).
  public let hasConfidentialGuests: Bool
  /// Whether guest counters can be scaled (`setCounterScaling`, section 23.4).
  public let hasCounterScaling: Bool
  /// Whether port I/O exists for guests to trap (x64, section 23.3).
  public let hasPortIO: Bool
  /// The fixed-point multiplier at which a guest counter runs at the
  /// machine counter's rate. The fractional bits are the low 32, so one
  /// and a half is `0x1_8000_0000`.
  public static let guestCounterScaleOne: UInt64 = 1 << 32
  let pageShift: UInt64
  /// Frames the kernel has given to confidential guests.
  let granules = HostedGranuleTable()
  /// Machine-wide lifecycle reservations for frames being donated to any
  /// confidential guest of this unit. This is the kernel-composition owner,
  /// separate from the hardware granule table each donation must still enter.
  public let confidentialFrameRegistry = HostedConfidentialFrameRegistry()
  /// What the hardware authenticates attestation reports with.
  let platformKey: [UInt8]

  private struct Entry {
    var valid = false
    var identifier: UInt16 = 0
    var page: UInt64 = 0
    var translation = HostedStageTwoEntry(host: 0, access: [])
    var space: HostedGuestSpace?
  }

  private final class Processor {
    let lock = HostMonitor()
    var entries: [Entry]
    var hits: UInt64 = 0
    var misses: UInt64 = 0
    init(entryCount: Int) { entries = [Entry](repeating: Entry(), count: entryCount) }

    func slot(_ identifier: UInt16, _ page: UInt64) -> Int {
      // Guest images and devices sit at aligned addresses: the low page
      // bits alone would put them all in one slot.
      let mixed = (page ^ (UInt64(identifier) << 40)) &* 0x9E37_79B9_7F4A_7C15
      return Int(truncatingIfNeeded: (mixed >> 40) & UInt64(entries.count - 1))
    }

    func flushAll() {
      for index in entries.indices { entries[index] = Entry() }
    }

    func flush(identifier: UInt16) {
      for index in entries.indices where entries[index].valid && entries[index].identifier == identifier {
        entries[index] = Entry()
      }
    }

    /// Costs the smaller of the range and the cache.
    func flush(identifier: UInt16, firstPage: UInt64, pageCount: UInt64) {
      if pageCount >= UInt64(entries.count) {
        for index in entries.indices
        where entries[index].valid && entries[index].identifier == identifier
          && entries[index].page &- firstPage < pageCount
        {
          entries[index] = Entry()
        }
      } else {
        for offset in 0..<pageCount {
          let index = slot(identifier, firstPage + offset)
          if entries[index].valid, entries[index].identifier == identifier,
            entries[index].page == firstPage + offset
          {
            entries[index] = Entry()
          }
        }
      }
    }
  }
  private let processors: [Processor]

  /// `cacheEntries` is the size of each CPU's stage-two translation
  /// cache, a power of two. Nil for a geometry the unit cannot have.
  public init?(
    machine: HostedMachine, guestAddressBits: Int = 40, identifierBits: Int = 16,
    cacheEntries: Int = 256, broadcast: Bool = true, directInjection: Bool = true,
    nested: Bool = true, confidential: Bool = true, counterScaling: Bool = true,
    portIO: Bool = false
  ) {
    let page = hostPageBytes()
    guard
      identifierBits >= 1, identifierBits <= 16, cacheEntries > 0, cacheEntries <= 1 << 16,
      cacheEntries & (cacheEntries - 1) == 0,
      guestAddressBits > page.trailingZeroBitCount, guestAddressBits <= 52
    else { return nil }
    self.machine = machine
    pageBytes = page
    pageShift = UInt64(page.trailingZeroBitCount)
    self.guestAddressBits = guestAddressBits
    identifierCount = 1 << identifierBits
    hasBroadcast = broadcast
    hasDirectInjection = directInjection
    hasNestedVirtualization = nested
    hasCounterScaling = counterScaling
    hasPortIO = portIO
    var key = [UInt8](repeating: 0, count: 32)
    // Without host entropy there is no key to vouch with, so no
    // confidential guests either.
    let keyed = key.withUnsafeMutableBytes { hostedFillEntropy($0) }
    platformKey = key
    hasConfidentialGuests = confidential && keyed
    processors = (0..<machine.cpuCount).map { _ in Processor(entryCount: cacheEntries) }
  }

  /// A new, empty set of stage-two tables at the unit's full implemented
  /// guest-physical width.
  public func makeSpace() -> HostedGuestSpace {
    HostedGuestSpace(pageBytes: pageBytes, addressLimit: UInt64(1) << UInt64(guestAddressBits))
  }

  /// A new, empty set of stage-two tables for one implemented width, or nil
  /// where the width is outside what this unit can represent. Narrower
  /// tables are real translation input, not a clipped view: addresses at or
  /// above their limit fault exactly as addresses outside the unit's width
  /// do on a full-width space.
  public func makeSpace(addressBits: Int) -> HostedGuestSpace? {
    guard addressBits > pageBytes.trailingZeroBitCount, addressBits <= guestAddressBits
    else { return nil }
    return HostedGuestSpace(pageBytes: pageBytes, addressLimit: UInt64(1) << UInt64(addressBits))
  }

  /// The machine counter scaled by a fixed-point multiplier: the exact
  /// product shifted down by the 32 fractional bits, modulo 2^64. TSC
  /// scaling is periodic with the counter in the same way; nothing
  /// saturates or gains a wider counter here.
  static func scaledGuestCounter(_ counter: UInt64, multiplier: UInt64) -> UInt64 {
    let product = counter.multipliedFullWidth(by: multiplier)
    return (product.high &<< 32) | (product.low >> 32)
  }

  /// What a guest CPU's counter reads now: the machine counter scaled,
  /// then its virtual offset taken away, in wrapping counter arithmetic.
  func guestCounter(_ guest: HostedGuestCPU) -> UInt64 {
    Self.scaledGuestCounter(machine.counter(), multiplier: guest.counterScale) &- guest.offset
  }

  /// Gives a guest CPU the TSC scaling of section 23.4 as a fixed-point
  /// multiplier (`guestCounterScaleOne` is no scaling). False on a unit
  /// without the feature, for a zero multiplier, on a confidential guest
  /// whose construction is closed, or while the CPU is in the guest.
  @discardableResult
  public func setCounterScaling(_ guest: HostedGuestCPU, multiplier: UInt64) -> Bool {
    guard hasCounterScaling, multiplier != 0 else { return false }
    return guest.idle { () -> Bool? in
      if let owner = guest.owner, !owner.isNew { return false }
      guest.counterScale = multiplier
      return true
    } ?? false
  }

  /// Turns nested virtualization on for a guest CPU, with the guest
  /// physical page where the hardware keeps the guest hypervisor's
  /// registers, or off with nil. On, the guest's reads and writes of
  /// system registers `HostedGuestCPU.nestedRegisterBase` onward go to
  /// that page through stage two instead of leaving the guest, register
  /// `n` of them at byte `8 * n`, and `enterGuest` leaves it with
  /// `nestedEntry`. False on a unit without nested virtualization, for a
  /// confidential guest's CPU, a page that is not a guest page, or while
  /// the CPU is in the guest.
  @discardableResult
  public func setNestedVirtualization(_ guest: HostedGuestCPU, registerPage: UInt64?) -> Bool {
    if let registerPage {
      guard hasNestedVirtualization, guest.owner == nil, pages(registerPage, 1) != nil else {
        return false
      }
    }
    return guest.idle { () -> Bool? in
      guest.nestedRegisterPage = registerPage
      return true
    } ?? false
  }

  private func current() -> Processor? {
    guard let cpu = machine.currentCPU else { return nil }
    return processors[cpu]
  }

  // MARK: Invalidation

  private func pages(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    let limit = UInt64(1) << UInt64(guestAddressBits)
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// Drops the calling CPU's cached translations of a guest range under
  /// an identifier.
  @discardableResult
  public func invalidateLocal(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    guard let processor = current(), let range = pages(address, pageCount) else { return false }
    processor.lock.withLock {
      processor.flush(identifier: identifier, firstPage: range.first, pageCount: range.count)
    }
    return true
  }

  /// Drops everything the calling CPU has cached under an identifier.
  @discardableResult
  public func invalidateLocal(identifier: UInt16) -> Bool {
    guard let processor = current() else { return false }
    processor.lock.withLock { processor.flush(identifier: identifier) }
    return true
  }

  /// Drops every CPU's cached translations of a guest range under an
  /// identifier. Instructions in flight on other CPUs have ended when
  /// this returns. False, having done nothing, on a unit without
  /// broadcast invalidation: the kernel then reaches the other CPUs
  /// itself.
  @discardableResult
  public func invalidateBroadcast(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    guard hasBroadcast, let range = pages(address, pageCount) else { return false }
    for processor in processors {
      processor.lock.withLock {
        processor.flush(identifier: identifier, firstPage: range.first, pageCount: range.count)
      }
    }
    return true
  }

  /// Drops everything any CPU has cached under an identifier; false on a
  /// unit without broadcast invalidation.
  @discardableResult
  public func invalidateBroadcast(identifier: UInt16) -> Bool {
    guard hasBroadcast else { return false }
    for processor in processors {
      processor.lock.withLock { processor.flush(identifier: identifier) }
    }
    return true
  }

  // MARK: Translation

  private enum Translated {
    case host(UInt)
    case fault(isPermission: Bool)
  }

  /// Under the processor's lock. A cached translation without the access
  /// asked for, or not yet marked dirty for a store, is walked again.
  private func translate(
    _ processor: Processor, _ space: HostedGuestSpace, _ identifier: UInt16, page: UInt64,
    need: HostedGuestAccess
  ) -> Translated {
    let slot = processor.slot(identifier, page)
    let entry = processor.entries[slot]
    if entry.valid, entry.identifier == identifier, entry.page == page,
      entry.translation.access.contains(need), need != .write || entry.translation.dirty
    {
      processor.hits &+= 1
      return .host(entry.translation.host)
    }
    processor.misses &+= 1
    guard page < space.addressLimit >> pageShift,
      let walked = need == .write ? space.walkForStore(page) : space.walk(page)
    else { return .fault(isPermission: false) }
    guard walked.access.contains(need) else { return .fault(isPermission: true) }
    processor.entries[slot] = Entry(
      valid: true, identifier: identifier, page: page, translation: walked, space: space)
    return .host(walked.host)
  }

  /// Cancellation wins over the exit a run was taking, as the run state of
  /// section 23.3 composes it: the caller is told the run was canceled,
  /// never given an exit it may wrongly treat as one it asked for. A request
  /// that arrives after this consumption is the next run's.
  private func finish(_ guest: HostedGuestCPU, _ exit: HostedGuestExit) -> HostedGuestExit {
    guest.exitRequest.exchangeRelease(0) != 0 ? .canceled : exit
  }

  private struct AccessFault: Error {
    let address: UInt64
    let isPermission: Bool
    /// In a confidential guest's private memory.
    var isPrivate = false
  }

  /// Moves `count` bytes of one guest access, all or nothing. The part
  /// of a confidential guest's access below its private limit goes to
  /// its private memory, which only the hardware reaches; the rest, and
  /// every access of another guest, goes through stage two.
  private func move(
    _ guest: HostedGuestCPU, _ processor: Processor, _ space: HostedGuestSpace,
    _ identifier: UInt16, _ address: UInt64, _ count: Int, _ need: HostedGuestAccess,
    _ buffer: UnsafeMutableRawPointer, toGuest: Bool
  ) -> AccessFault? {
    guard let owner = guest.owner, address < owner.privateLimit else {
      switch resolve(processor, space, identifier, address, count, need) {
      case .failure(let fault): return fault
      case .success(let pages):
        transfer(pages, address, count, buffer, toGuest: toGuest)
        return nil
      }
    }
    let inside = Int(min(UInt64(count), owner.privateLimit - address))
    var fault: AccessFault?
    let missing = owner.withPrivate(address, inside) { privatePages in
      var shared: (UInt, UInt?)?
      if inside < count {
        switch resolve(processor, space, identifier, owner.privateLimit, count - inside, need) {
        case .failure(let found):
          fault = found
          return
        case .success(let pages): shared = pages
        }
      }
      privatePages.transfer(buffer, toGuest: toGuest)
      if let shared {
        transfer(shared, owner.privateLimit, count - inside, buffer + inside, toGuest: toGuest)
      }
    }
    if let missing { return AccessFault(address: missing, isPermission: false, isPrivate: true) }
    return fault
  }

  /// What the kernel is told of a data access that faulted. Of a fault
  /// in private memory only the page and the kind of access.
  private func dataFault(
    _ guest: HostedGuestCPU, _ fault: AccessFault, _ access: HostedGuestAccess, width: Int,
    register: Int, value: UInt64
  ) -> HostedGuestExit {
    if fault.isPrivate {
      return .stageTwoFault(
        HostedStageTwoFault(
          address: fault.address, access: access, isPermission: false, width: 0, register: 0,
          value: 0))
    }
    if guest.owner != nil {
      // Shared memory is the host's to emulate: it supplies what a load
      // reads, and was given what a store wrote.
      guest.completable = true
      if access == .read { guest.accepted = UInt32(1) << UInt32(register) }
    }
    return .stageTwoFault(
      HostedStageTwoFault(
        address: fault.address, access: access, isPermission: fault.isPermission, width: width,
        register: register, value: value))
  }

  /// Translates every page of an access before any byte moves, so a
  /// faulting store writes nothing. At most two pages: accesses are at
  /// most 16 bytes.
  private func resolve(
    _ processor: Processor, _ space: HostedGuestSpace, _ identifier: UInt16, _ address: UInt64,
    _ count: Int, _ need: HostedGuestAccess
  ) -> Result<(UInt, UInt?), AccessFault> {
    let limit = space.addressLimit
    guard address < limit else { return .failure(AccessFault(address: address, isPermission: false)) }
    let firstPage = address >> pageShift
    let first: UInt
    switch translate(processor, space, identifier, page: firstPage, need: need) {
    case .host(let host): first = host
    case .fault(let isPermission):
      return .failure(AccessFault(address: address, isPermission: isPermission))
    }
    let last = address &+ UInt64(count - 1)
    guard last >> pageShift != firstPage else { return .success((first, nil)) }
    let boundary = (firstPage + 1) << pageShift
    guard last >= address, boundary < limit else {
      return .failure(AccessFault(address: boundary, isPermission: false))
    }
    switch translate(processor, space, identifier, page: firstPage + 1, need: need) {
    case .host(let host): return .success((first, host))
    case .fault(let isPermission):
      return .failure(AccessFault(address: boundary, isPermission: isPermission))
    }
  }

  /// Moves `count` bytes between a guest address and `buffer`.
  private func transfer(
    _ pages: (UInt, UInt?), _ address: UInt64, _ count: Int, _ buffer: UnsafeMutableRawPointer,
    toGuest: Bool
  ) {
    let within = Int(address & UInt64(pageBytes - 1))
    let head = min(count, pageBytes - within)
    let first = UnsafeMutableRawPointer(bitPattern: pages.0 + UInt(within))!
    if toGuest {
      first.copyMemory(from: buffer, byteCount: head)
    } else {
      buffer.copyMemory(from: first, byteCount: head)
    }
    guard head < count, let next = pages.1 else { return }
    let second = UnsafeMutableRawPointer(bitPattern: next)!
    if toGuest {
      second.copyMemory(from: buffer + head, byteCount: count - head)
    } else {
      (buffer + head).copyMemory(from: second, byteCount: count - head)
    }
  }

  // MARK: The guest

  /// Enters the guest on the calling CPU and runs it until something
  /// needs the hypervisor (section 23.3's `run`).
  ///
  /// The world switch is the kernel's with interrupts masked: nil, having
  /// run nothing, when the caller executes for no CPU of the machine, has
  /// ordinary interrupts unmasked, the identifier is not one the unit
  /// has, the guest CPU is a confidential guest's that is not active,
  /// is another unit's or has a different implemented width from the
  /// stage-two space, the guest CPU is in the guest on another CPU, or
  /// its interrupt file is another machine's or in use by another CPU. A
  /// physical interrupt pending for the CPU ends the guest before its next
  /// instruction, so one pending at entry runs nothing.
  /// `instructionBudget` bounds the instructions run, as a preemption
  /// timer does.
  public func enter(
    _ guest: HostedGuestCPU, space: HostedGuestSpace, identifier: UInt16,
    instructionBudget: UInt64 = .max
  ) -> HostedGuestExit? {
    guard let cpu = machine.current(), cpu.mask != 0, Int(identifier) < identifierCount,
      guest.owner.map({
        $0.unit === self && $0.isActive && $0.addressLimit == space.addressLimit
      }) ?? true,
      guest.begin()
    else { return nil }
    defer { guest.end() }
    // The file is the hardware's while the CPU is in the guest.
    let file = guest.file
    if let file {
      guard file.machine === machine, file.load(cpu: cpu.index) else { return nil }
    }
    defer { file?.unload() }
    let identity = UInt(bitPattern: Unmanaged.passUnretained(guest).toOpaque())
    machine.applyGuestEntrySpeculationControl(cpu)
    defer { machine.applyGuestExitSpeculationControl(cpu) }
    let processor = processors[cpu.index]
    var remaining = instructionBudget
    while true {
      if machine.physicalInterruptPending(on: cpu) { return finish(guest, .hostInterrupt) }
      if guest.exitRequest.loadRelaxed() != 0 { return finish(guest, .canceled) }
      if remaining == 0 { return finish(guest, .budget) }
      // A confidential guest destroyed under a CPU stops there.
      if let owner = guest.owner, !owner.isActive { return finish(guest, .shutdown) }
      if !guest.masked, guest.hasPending {
        guest.link = guest.pc
        guest.linkMasked = false
        guest.masked = true
        guest.pc = guest.vector
      }
      processor.lock.lock()
      let exit = step(guest, processor, space, identifier, cpu, identity)
      processor.lock.unlock()
      if let exit {
        // Destroyed during the instruction: its memory was not missing.
        if case .stageTwoFault = exit, let owner = guest.owner, !owner.isActive {
          return finish(guest, .shutdown)
        }
        return finish(guest, exit)
      }
      guest.executed &+= 1
      remaining &-= 1
    }
  }

  /// One instruction; nil when it completed. Under the processor's lock.
  private func step(
    _ guest: HostedGuestCPU, _ processor: Processor, _ space: HostedGuestSpace,
    _ identifier: UInt16, _ cpu: HostedCPU, _ identity: UInt
  ) -> HostedGuestExit? {
    let pc = guest.pc
    let size = HostedGuestInstruction.byteCount
    guard pc & UInt64(size - 1) == 0 else { return .exception(.misalignedProgramCounter) }
    var words: (UInt64, UInt64) = (0, 0)
    if let owner = guest.owner, pc >= owner.privateLimit {
      return .exception(.unprotectedAccess)
    }
    let fetchFault = withUnsafeMutableBytes(of: &words) {
      move(guest, processor, space, identifier, pc, size, .execute, $0.baseAddress!, toGuest: false)
    }
    if let fault = fetchFault {
      return .stageTwoFault(
        HostedStageTwoFault(
          address: fault.address, access: .execute, isPermission: fault.isPermission, width: 0,
          register: 0, value: 0))
    }
    guard
      let instruction = HostedGuestInstruction(
        UInt64(littleEndian: words.0), UInt64(littleEndian: words.1))
    else { return .exception(.undefinedInstruction) }
    var next = pc &+ UInt64(size)
    switch instruction {
    case .move(let register, let value): guest.registers[register] = value
    case .add(let register, let value): guest.registers[register] &+= value
    case .load(let register, let base, let offset, let width):
      let address = guest.registers[base] &+ offset
      var value = UInt64(0)
      let fault = withUnsafeMutableBytes(of: &value) {
        move(
          guest, processor, space, identifier, address, width, .read, $0.baseAddress!,
          toGuest: false)
      }
      if let fault {
        return dataFault(guest, fault, .read, width: width, register: register, value: 0)
      }
      guest.registers[register] = UInt64(littleEndian: value)
      machine.leaveGuestData(guest.registers[register], on: cpu, guest: identity)
    case .store(let register, let base, let offset, let width):
      let address = guest.registers[base] &+ offset
      let stored = width == 8 ? guest.registers[register] : guest.registers[register] & (UInt64(1) << UInt64(width * 8) - 1)
      var value = stored.littleEndian
      let fault = withUnsafeMutableBytes(of: &value) {
        move(
          guest, processor, space, identifier, address, width, .write, $0.baseAddress!,
          toGuest: true)
      }
      if let fault {
        return dataFault(guest, fault, .write, width: width, register: register, value: stored)
      }
      machine.leaveGuestData(stored, on: cpu, guest: identity)
    case .branch(let to):
      next = to
      machine.trainPredictor(on: cpu, guest: identity, target: to)
    case .branchIfNotZero(let register, let to):
      if guest.registers[register] != 0 {
        next = to
        machine.trainPredictor(on: cpu, guest: identity, target: to)
      }
    case .hypercall(let immediate):
      guest.pc = next
      guest.executed &+= 1
      if guest.owner != nil {
        guest.disclosed = UInt32(1) << UInt32(HostedGuestCPU.hypercallRegisterCount) - 1
        guest.accepted = guest.disclosed
      }
      return .hypercall(immediate)
    case .readSystemRegister(let id, let register), .writeSystemRegister(let id, let register):
      let isWrite: Bool
      if case .writeSystemRegister = instruction { isWrite = true } else { isWrite = false }
      let base = HostedGuestCPU.nestedRegisterBase
      if let page = guest.nestedRegisterPage, id >= base, Int(id - base) < pageBytes / 8 {
        // A guest hypervisor's register: kept in the guest's own page.
        let address = page + UInt64(id - base) * 8
        var value = isWrite ? guest.registers[register].littleEndian : 0
        let fault = withUnsafeMutableBytes(of: &value) {
          move(
            guest, processor, space, identifier, address, 8, isWrite ? .write : .read,
            $0.baseAddress!, toGuest: isWrite)
        }
        if let fault {
          return dataFault(
            guest, fault, isWrite ? .write : .read, width: 8, register: register,
            value: isWrite ? guest.registers[register] : 0)
        }
        if !isWrite { guest.registers[register] = UInt64(littleEndian: value) }
      } else {
        if guest.owner != nil {
          guest.completable = true
          let bit = UInt32(1) << UInt32(register)
          if isWrite { guest.disclosed = bit } else { guest.accepted = bit }
        }
        return .systemRegister(id: id, isWrite: isWrite, register: register)
      }
    case .waitForInterrupt: if !guest.hasPending { return .waitForInterrupt }
    case .readPort(let port, let register, let width):
      guard hasPortIO else { return .exception(.undefinedInstruction) }
      if guest.owner != nil {
        guest.completable = true
        guest.accepted = UInt32(1) << UInt32(register)
      }
      return .portIO(
        HostedPortIOAccess(port: port, isWrite: false, width: width, register: register, value: 0))
    case .writePort(let port, let register, let width):
      guard hasPortIO else { return .exception(.undefinedInstruction) }
      let value = guest.registers[register] & ((UInt64(1) << UInt64(width * 8)) - 1)
      if guest.owner != nil {
        guest.completable = true
        guest.disclosed = UInt32(1) << UInt32(register)
      }
      return .portIO(
        HostedPortIOAccess(port: port, isWrite: true, width: width, register: register, value: value))
    case .readCounter(let register): guest.registers[register] = guestCounter(guest)
    case .maskInterrupts: guest.masked = true
    case .unmaskInterrupts: guest.masked = false
    case .setInterruptVector(let address): guest.vector = address
    case .acknowledgeInterrupt(let register):
      var read = HostedGuestCPU.spuriousInterrupt
      for index in guest.lists.indices {
        if case .pending(let interrupt) = guest.lists[index] {
          guest.lists[index] = .active(interrupt)
          read = UInt64(interrupt)
          break
        }
      }
      if read == HostedGuestCPU.spuriousInterrupt, let interrupt = guest.file?.claim() {
        read = UInt64(interrupt)
      }
      guest.registers[register] = read
    case .endInterrupt(let register):
      for index in guest.lists.indices {
        if case .active(let interrupt) = guest.lists[index],
          UInt64(interrupt) == guest.registers[register]
        {
          guest.lists[index] = .empty
          if guest.maintenance, guest.listsEmpty {
            guest.pc = next
            guest.executed &+= 1
            return .maintenance
          }
          break
        }
      }
    case .returnFromInterrupt:
      next = guest.link
      guest.masked = guest.linkMasked
    case .breakpoint: return .breakpoint
    case .shutdown: return .shutdown
    case .reset: return .reset
    case .sampleBuffers(let register):
      guest.registers[register] = machine.bufferDataSampled(on: cpu, byGuest: identity)
    case .samplePredictor(let register):
      guest.registers[register] = machine.predictorTargetSampled(on: cpu, byGuest: identity)
    case .attest(let challenge, let report):
      guard let owner = guest.owner else { return .exception(.undefinedInstruction) }
      switch owner.attest(
        challenge: guest.registers[challenge], report: guest.registers[report], key: platformKey)
      {
      case .written: break
      case .unprotected: return .exception(.unprotectedAccess)
      case .missing(let address, let access):
        return .stageTwoFault(
          HostedStageTwoFault(
            address: address, access: access, isPermission: false, width: 0, register: 0,
            value: 0))
      }
    case .enterGuest:
      guard guest.nestedRegisterPage != nil else { return .exception(.undefinedInstruction) }
      return .nestedEntry
    }
    guest.pc = next
    return nil
  }

  // MARK: Inspection

  /// Stage-two translation-cache hits and misses of the calling CPU.
  public var translationCacheCounts: (hits: UInt64, misses: UInt64) {
    guard let processor = current() else { return (0, 0) }
    return processor.lock.withLock { (processor.hits, processor.misses) }
  }

  /// How many stage-two translations a CPU has cached that the space
  /// they were read from no longer holds as cached: unmapped, moved,
  /// with other access, or with its dirty mark taken back. While any CPU
  /// has one, the guest can still reach the page, or store to it unseen
  /// by the dirty log. This reads the whole cache: it is for a test to
  /// assert on, not something a kernel calls.
  public func staleTranslationCount(cpu: Int) -> Int? {
    guard cpu >= 0, cpu < processors.count else { return nil }
    let processor = processors[cpu]
    return processor.lock.withLock {
      var count = 0
      for entry in processor.entries where entry.valid {
        let now = entry.space?.walk(entry.page)
        if now?.host != entry.translation.host || now?.access != entry.translation.access
          || (entry.translation.dirty && now?.dirty != true)
        {
          count += 1
        }
      }
      return count
    }
  }

  /// The sum of `staleTranslationCount(cpu:)` over every CPU.
  public var staleTranslationCount: Int {
    var count = 0
    for cpu in processors.indices { count += staleTranslationCount(cpu: cpu) ?? 0 }
    return count
  }
}
