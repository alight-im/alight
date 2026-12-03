import LibTesseraTarwin
import TarwinABI

// Tarwin.md section 23.3 and section 33 rule 5: the hypervisor API is a
// LibTessera domain. Its calls are train-private (section 33 rule 2), so
// this file and the kernel's providers (`TarwinHVCalls`) change together;
// the word layouts are those of decision HV-015 and the register sets those
// of HV-021, HV-022 and HV-028.

public enum GuestArchitecture: UInt64, Sendable {
  case aarch64 = 1
  case x64 = 2
  case rv64 = 3
}

/// The interrupt controller the kernel emulates for the machine
/// (Tarwin.md section 23.4).
public enum GuestInterruptController: UInt64, Sendable {
  case gicV3WithIts = 1
  case localApic = 2
  case aiaWithImsic = 3
}

/// `VirtualMachine.create`'s configuration.
public struct VirtualMachineConfiguration: Sendable {
  public var architecture: GuestArchitecture
  public var interruptController: GuestInterruptController
  /// Width of a guest physical address, in bits.
  public var addressBits: UInt32
  /// The CPU feature set shown to the guest; the bits are the
  /// architecture's, selected from the host's.
  public var cpuFeatures: UInt64
  /// Expose virtualization to the guest (section 23.6 rule 1).
  public var nested = false
  /// A confidential machine (section 23.6 rule 2).
  public var confidential = false

  public init(
    architecture: GuestArchitecture, interruptController: GuestInterruptController,
    addressBits: UInt32, cpuFeatures: UInt64 = 0
  ) {
    self.architecture = architecture
    self.interruptController = interruptController
    self.addressBits = addressBits
    self.cpuFeatures = cpuFeatures
  }

  var flags: UInt64 { (nested ? 1 : 0) | (confidential ? 2 : 0) }
}

/// What the guest may do with a mapped range. The Memory handle must carry
/// the matching generic right for every bit asked.
public struct GuestPermissions: OptionSet, Sendable {
  public var rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  public static let read = GuestPermissions(rawValue: 1)
  public static let write = GuestPermissions(rawValue: 2)
  public static let execute = GuestPermissions(rawValue: 4)
  public static let all = GuestPermissions(rawValue: 7)
}

/// `VirtualMachine.injectInterrupt`'s operand: a line of the in-kernel
/// controller, or a message whose three words the architecture defines
/// (an MSI's address and data, an ITS device and event, an IMSIC file and
/// identity).
public enum GuestInterrupt: Sendable {
  case line(UInt64)
  case message(UInt64, UInt64, UInt64)
}

/// A register set of a virtual CPU. Open: a later kernel of the train
/// family may define more.
public struct GuestRegisterSet: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  /// The integer bank: 16 words on x64, 32 on aarch64 and rv64.
  public static let integer = GuestRegisterSet(rawValue: 0)
  /// Two words: program counter, flags.
  public static let program = GuestRegisterSet(rawValue: 1)
  /// One word: the value the stopped load, port input or register read
  /// returns. Written before the next `run`.
  public static let completion = GuestRegisterSet(rawValue: 2)
  /// x64 only: control registers, EFER, descriptor tables and segments.
  public static let system = GuestRegisterSet(rawValue: 3)
  /// x64 only: the remaining model-specific and debug state.
  public static let extended = GuestRegisterSet(rawValue: 4)
  /// x64 only: the in-kernel local APIC.
  public static let interruptController = GuestRegisterSet(rawValue: 5)
  /// x64 only: the XSAVE area.
  public static let vector = GuestRegisterSet(rawValue: 6)

  /// Words the set holds on `architecture`; nil where the architecture has
  /// no such set. A transfer names exactly this many.
  public func wordCount(for architecture: GuestArchitecture) -> Int? {
    switch rawValue {
    case 0: return architecture == .x64 ? 16 : 32
    case 1: return 2
    case 2: return 1
    case 3: return architecture == .x64 ? 24 : nil
    case 4: return architecture == .x64 ? 24 : nil
    case 5: return architecture == .x64 ? 36 : nil
    case 6: return architecture == .x64 ? 512 : nil
    default: return nil
    }
  }
}

/// Why `VirtualCpu.run` returned (Tarwin.md section 23.3).
public struct VirtualCpuExit: Equatable, Sendable {
  public enum Reason: UInt64, Sendable {
    case mmio = 1
    case portIo = 2
    case hypercall = 3
    /// A system-register or CSR access the kernel does not handle.
    case systemRegister = 4
    /// Wait-for-interrupt with no pending interrupt.
    case wait = 5
    case exception = 6
    case debug = 7
    case shutdown = 8
    case reset = 9
    case canceled = 10
  }

  /// The architectural facts of an x64 port access.
  public struct PortIO: Equatable, Sendable {
    public var port: UInt16
    /// 1, 2 or 4 bytes.
    public var width: UInt8
    public var input: Bool
    public var string: Bool
    public var repeated: Bool
    /// The port came from the instruction, not from DX.
    public var immediatePort: Bool
    public var count: UInt64
    /// Guest address of a string operation's memory operand.
    public var memoryAddress: UInt64
    /// The value a scalar output wrote.
    public var data: UInt64

    public init(
      port: UInt16, width: UInt8, input: Bool, string: Bool, repeated: Bool,
      immediatePort: Bool, count: UInt64, memoryAddress: UInt64, data: UInt64
    ) {
      self.port = port
      self.width = width
      self.input = input
      self.string = string
      self.repeated = repeated
      self.immediatePort = immediatePort
      self.count = count
      self.memoryAddress = memoryAddress
      self.data = data
    }
  }

  public struct Hypercall: Equatable, Sendable {
    public enum Kind: UInt64, Sendable {
      case hvc = 1
      case vmcall = 2
      case vmmcall = 3
      case sbiEcall = 4
    }
    public var kind: Kind
    /// HVC's immediate; zero for the others.
    public var immediate: UInt16
    public var aarch32: Bool

    public init(kind: Kind, immediate: UInt16, aarch32: Bool) {
      self.kind = kind
      self.immediate = immediate
      self.aarch32 = aarch32
    }
  }

  public var reason: Reason
  /// MMIO: the guest physical address. Port I/O: the port.
  public var address: UInt64
  /// Bytes accessed.
  public var width: UInt64
  /// The guest wrote; otherwise it reads and is owed a completion value.
  public var write: Bool
  /// What the guest wrote.
  public var data: UInt64
  /// The register a read fills, decoded by the kernel.
  public var registerIndex: UInt64
  public var portIO: PortIO?
  public var hypercall: Hypercall?

  public static let wordCount = 12

  /// Decodes the kernel's twelve-word record. A word the reason does not
  /// define must be zero: a record the kernel cannot have produced is
  /// refused whole rather than trusted in part.
  public init?(wire words: UnsafeBufferPointer<UInt64>) {
    guard words.count == Self.wordCount else { return nil }
    @inline(__always) func word(_ index: Int) -> UInt64 { UInt64(littleEndian: words[index]) }
    guard let reason = Reason(rawValue: word(0)), word(3) <= 1 else { return nil }
    self.reason = reason
    address = word(1)
    width = word(2)
    write = word(3) == 1
    data = word(4)
    registerIndex = word(5)

    let portWordsZero =
      word(6) == 0 && word(7) == 0 && word(8) == 0 && word(9) == 0 && word(10) == 0
    // The kernel attaches the port facts when it decoded the instruction;
    // a port exit without them carries the address, width and data only.
    if reason == .portIo && !portWordsZero {
      let flags = word(7)
      let bytes = flags & 0xFF
      guard word(6) <= 0xFFFF, flags >> 12 == 0, bytes == 1 || bytes == 2 || bytes == 4,
        word(8) != 0
      else { return nil }
      let port = PortIO(
        port: UInt16(word(6)), width: UInt8(bytes), input: flags & (1 << 8) != 0,
        string: flags & (1 << 9) != 0, repeated: flags & (1 << 10) != 0,
        immediatePort: flags & (1 << 11) != 0, count: word(8), memoryAddress: word(9),
        data: word(10))
      guard UInt64(port.port) == address, UInt64(port.width) == width, port.input != write,
        port.input || port.string || port.data == data, port.string || (port.memoryAddress == 0 && port.count == 1),
        !(port.string && port.immediatePort), !port.immediatePort || port.port <= 0xFF,
        !port.input || port.data == 0
      else { return nil }
      portIO = port
    } else {
      guard portWordsZero else { return nil }
      portIO = nil
    }

    if reason == .hypercall && word(11) != 0 {
      let packed = word(11)
      guard let kind = Hypercall.Kind(rawValue: packed & 0xFF),
        packed & 0x7FFF_FFFF_FF00_0000 == 0
      else { return nil }
      let call = Hypercall(
        kind: kind, immediate: UInt16((packed >> 8) & 0xFFFF), aarch32: packed >> 63 != 0)
      guard kind == .hvc || (call.immediate == 0 && !call.aarch32) else { return nil }
      hypercall = call
    } else {
      guard word(11) == 0 else { return nil }
      hypercall = nil
    }
  }
}

/// Geometry of `VirtualMachine.dirtyLog`: one bit a page, 64 pages a word,
/// and at most this many words a kernel entry.
public enum DirtyLog {
  public static let wordsPerCall = 64

  /// Bitmap words that cover `length` bytes of `pageSize` pages; nil when
  /// the range is empty or not whole pages.
  public static func wordCount(length: UInt64, pageSize: UInt64) -> Int? {
    guard pageSize != 0, pageSize & (pageSize - 1) == 0, length != 0,
      length & (pageSize - 1) == 0
    else { return nil }
    let pages = length / pageSize
    let words = pages / 64 + (pages % 64 == 0 ? 0 : 1)
    return words <= UInt64(Int.max) ? Int(words) : nil
  }
}

extension LibTessera {
  /// Creates a virtual machine. Needs the `Hypervisor` resource; a mode the
  /// hardware lacks (`nested`, `confidential`) is `Unsupported`.
  public mutating func virtualMachineCreate(_ configuration: VirtualMachineConfiguration)
    throws(TesseraError) -> Handle
  {
    Handle(
      raw: try call(
        TarwinCall.virtualMachineCreate, configuration.architecture.rawValue,
        configuration.interruptController.rawValue, UInt64(configuration.addressBits),
        configuration.cpuFeatures, configuration.flags
      ).first)
  }

  /// Maps `length` bytes of `memory` from `offset` at `guestAddress` of the
  /// machine's physical address space.
  public mutating func virtualMachineMap(
    _ machine: Handle, memory: Handle, offset: UInt64, length: UInt64, guestAddress: UInt64,
    permissions: GuestPermissions
  ) throws(TesseraError) {
    guard !permissions.isEmpty, GuestPermissions.all.isSuperset(of: permissions), length != 0
    else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.virtualMachineMap, machine.raw, memory.raw, offset, length, guestAddress,
      permissions.rawValue)
  }

  public mutating func virtualMachineUnmap(_ machine: Handle, guestAddress: UInt64, length: UInt64)
    throws(TesseraError)
  {
    guard length != 0 else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.virtualMachineUnmap, machine.raw, guestAddress, length)
  }

  /// Reads and clears the dirty state of the pages in
  /// `guestAddress ..< guestAddress + length`. Bit `p % 64` of word `p / 64`
  /// is set when the guest wrote page `p` of the range since it was last
  /// read. `bitmap` holds exactly `DirtyLog.wordCount(length:pageSize:)`
  /// words.
  ///
  /// The kernel answers at most `DirtyLog.wordsPerCall` words an entry, so a
  /// longer range is read in consecutive pieces, each straight into its
  /// place in `bitmap`: the cost is one entry per 4096 pages asked and
  /// nothing is copied here. The range and the bitmap are checked before the
  /// first entry. When a later piece fails (the machine was closed or the
  /// range unmapped meanwhile) the error carries on and `completedWords`
  /// tells how many leading words of `bitmap` hold state the kernel has
  /// already cleared, which the caller must not drop.
  public mutating func virtualMachineDirtyLog(
    _ machine: Handle, guestAddress: UInt64, length: UInt64, pageSize: UInt64,
    into bitmap: UnsafeMutableBufferPointer<UInt64>, completedWords: inout Int
  ) throws(TesseraError) {
    completedWords = 0
    guard let total = DirtyLog.wordCount(length: length, pageSize: pageSize),
      total == bitmap.count, guestAddress & (pageSize - 1) == 0,
      guestAddress.addingReportingOverflow(length).overflow == false
    else { throw TesseraError(.invalidArgument) }
    // A page size so large that one piece's bytes do not fit a word means
    // the whole range is one piece.
    let piece = (UInt64(DirtyLog.wordsPerCall) * 64).multipliedReportingOverflow(by: pageSize)
    let pieceBytes = piece.overflow ? UInt64.max : piece.partialValue
    var done = 0
    var from = guestAddress
    var left = length
    while done < total {
      let words = min(DirtyLog.wordsPerCall, total - done)
      let bytes = min(pieceBytes, left)
      _ = try call(
        TarwinCall.virtualMachineDirtyLog, machine.raw, from, bytes,
        address(bitmap.baseAddress! + done), UInt64(words))
      #if _endian(big)
        for index in done..<done + words { bitmap[index] = UInt64(littleEndian: bitmap[index]) }
      #endif
      done += words
      completedWords = done
      from &+= bytes
      left -= bytes
    }
  }

  /// The same for a caller that treats any failure as the end of the
  /// machine and so has no use for a partial bitmap.
  public mutating func virtualMachineDirtyLog(
    _ machine: Handle, guestAddress: UInt64, length: UInt64, pageSize: UInt64,
    into bitmap: UnsafeMutableBufferPointer<UInt64>
  ) throws(TesseraError) {
    var completed = 0
    try virtualMachineDirtyLog(
      machine, guestAddress: guestAddress, length: length, pageSize: pageSize, into: bitmap,
      completedWords: &completed)
  }

  /// Raises an interrupt on the machine's in-kernel controller.
  public mutating func virtualMachineInjectInterrupt(_ machine: Handle, _ interrupt: GuestInterrupt)
    throws(TesseraError)
  {
    switch interrupt {
    case .line(let line):
      _ = try call(TarwinCall.virtualMachineInjectInterrupt, machine.raw, 0, line, 0, 0)
    case .message(let first, let second, let third):
      _ = try call(TarwinCall.virtualMachineInjectInterrupt, machine.raw, 1, first, second, third)
    }
  }

  /// Assigns a device to the machine (section 23.5). `slot` is a DeviceSlot
  /// handle with Manage.
  public mutating func virtualMachineAssignDevice(_ machine: Handle, slot: Handle)
    throws(TesseraError)
  {
    guard slot.isValid else { throw TesseraError(.invalidHandle) }
    _ = try call(TarwinCall.virtualMachineAssignDevice, machine.raw, slot.raw)
  }

  /// Creates virtual CPU `index` of the machine. The calling thread becomes
  /// the only one that may `run` it.
  public mutating func virtualCpuCreate(_ machine: Handle, index: UInt32) throws(TesseraError)
    -> Handle
  {
    Handle(raw: try call(TarwinCall.virtualCpuCreate, machine.raw, UInt64(index)).first)
  }

  /// Reads a register set of a stopped virtual CPU. `words` holds exactly
  /// the set's word count.
  public mutating func virtualCpuGetRegisters(
    _ cpu: Handle, set: GuestRegisterSet, into words: UnsafeMutableBufferPointer<UInt64>
  ) throws(TesseraError) {
    guard !words.isEmpty else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.virtualCpuGetRegisters, cpu.raw, set.rawValue, address(words.baseAddress),
      UInt64(words.count))
    #if _endian(big)
      for index in words.indices { words[index] = UInt64(littleEndian: words[index]) }
    #endif
  }

  /// Writes a register set of a stopped virtual CPU. The kernel installs
  /// all of it or, for a value the processor would refuse, none.
  public mutating func virtualCpuSetRegisters(
    _ cpu: Handle, set: GuestRegisterSet, from words: UnsafeBufferPointer<UInt64>
  ) throws(TesseraError) {
    guard !words.isEmpty else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.virtualCpuSetRegisters, cpu.raw, set.rawValue, address(words.baseAddress),
      UInt64(words.count))
  }

  /// Supplies the value the exit the CPU is stopped on is owed: what an
  /// MMIO load, a scalar port input or a register read returns. The next
  /// `run` applies it to the instruction's target and steps past it.
  public mutating func virtualCpuComplete(_ cpu: Handle, value: UInt64) throws(TesseraError) {
    var word = value.littleEndian
    try withUnsafeMutablePointer(to: &word) { (pointer) throws(TesseraError) in
      _ = try call(
        TarwinCall.virtualCpuSetRegisters, cpu.raw, GuestRegisterSet.completion.rawValue,
        address(pointer), 1)
    }
  }

  /// Enters the guest on the calling thread and returns its next exit. An
  /// idle CPU with nothing deliverable sleeps in the kernel until an
  /// interrupt arrives or `virtualCpuRequestExit` cancels the run.
  public mutating func virtualCpuRun(_ cpu: Handle) throws(TesseraError) -> VirtualCpuExit {
    var record = InlineArray<12, UInt64>(repeating: 0)
    var exit: VirtualCpuExit?
    var failure: TesseraError?
    withUnsafeMutableBytes(of: &record) { raw in
      let words = raw.bindMemory(to: UInt64.self)
      do throws(TesseraError) {
        _ = try call(TarwinCall.virtualCpuRun, cpu.raw, address(words.baseAddress))
        exit = VirtualCpuExit(wire: UnsafeBufferPointer(words))
      } catch { failure = error }
    }
    if let failure { throw failure }
    guard let exit else { throw TesseraError(.internal, subsystem: .kernel) }
    return exit
  }

  /// Makes a running `virtualCpuRun` return `canceled`, from any thread.
  /// With the CPU stopped the request is kept for its next run.
  public mutating func virtualCpuRequestExit(_ cpu: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.virtualCpuRequestExit, cpu.raw)
  }
}
