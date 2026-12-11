// §28.5: what the stub tells a debugger about the machine's registers. One
// description per accepted architecture, in the order and widths of the
// register set the composition captures for each processor: the `g` packet
// is these registers end to end, least significant byte first.
public enum DebugTargetArchitecture: UInt8, Sendable {
  case aarch64 = 0
  case x64 = 1
  case rv64 = 2

  /// Registers described, numbered from zero.
  public var registerCount: UInt64 {
    switch self {
    case .aarch64: return 34  // x0 to x30, sp, pc, cpsr
    case .x64: return 24  // sixteen general registers, rip, eflags, six selectors
    case .rv64: return 33  // x0 to x31, pc
    }
  }

  /// Registers of 64 bits at the start of the set; the rest are 32 bits.
  private var wideCount: UInt64 {
    switch self {
    case .aarch64: return 33
    case .x64: return 17
    case .rv64: return 33
    }
  }

  /// Bytes of one processor's register set.
  public var registerBytes: UInt64 { wideCount * 8 + (registerCount - wideCount) * 4 }

  /// Where register `number` lies in the set, or nil when there is none.
  public func registerSpan(_ number: UInt64) -> (offset: UInt64, bytes: UInt64)? {
    guard number < registerCount else { return nil }
    if number < wideCount { return (number * 8, 8) }
    return (wideCount * 8 + (number - wideCount) * 4, 4)
  }

  /// The number of the program counter.
  public var programCounter: UInt64 {
    switch self {
    case .aarch64: return 32
    case .x64: return 16
    case .rv64: return 32
    }
  }

  /// Registers a stop reply carries before the first whole-register-set
  /// request: frame pointer, stack pointer and program counter in that order.
  /// These are the evidence a debugger needs to place the interrupted boot
  /// instruction and begin a backtrace before any other packet exchange.
  public var expeditedRegisterCount: UInt64 { 3 }

  /// The register number of expedited register `ordinal`, or nil outside the
  /// fixed set. Numbers are the target description's register numbers.
  public func expeditedRegister(_ ordinal: UInt64) -> UInt64? {
    switch self {
    case .aarch64:
      switch ordinal {
      case 0: return 29  // x29, the frame pointer
      case 1: return 31  // sp
      case 2: return 32  // pc
      default: return nil
      }
    case .x64:
      switch ordinal {
      case 0: return 6  // rbp
      case 1: return 7  // rsp
      case 2: return 16  // rip
      default: return nil
      }
    case .rv64:
      switch ordinal {
      case 0: return 8  // fp
      case 1: return 2  // sp
      case 2: return 32  // pc
      default: return nil
      }
    }
  }

  /// The bare-machine target triple `qHostInfo` reports. Tarwin's debugger
  /// stops the machine itself rather than a process running under a hosted
  /// operating system, so the architecture uses LLVM's bare `none` system
  /// rather than inventing a hosted vendor or OS triple.
  public var hostTriple: StaticString {
    switch self {
    case .aarch64: return "aarch64-unknown-none"
    case .x64: return "x86_64-unknown-none"
    case .rv64: return "riscv64-unknown-none"
    }
  }

  /// The target description served for `qXfer:features:read:target.xml`.
  public var targetXml: StaticString {
    switch self {
    case .aarch64: return Self.aarch64Xml
    case .x64: return Self.x64Xml
    case .rv64: return Self.rv64Xml
    }
  }

  public var targetXmlBytes: UInt64 { UInt64(targetXml.utf8CodeUnitCount) }

  public func targetXmlByte(_ offset: UInt64) -> UInt8? {
    guard offset < targetXmlBytes else { return nil }
    return targetXml.utf8Start[Int(offset)]
  }

  private static let aarch64Xml: StaticString =
    """
    <?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd"><target version="\
    1.0"><architecture>aarch64</architecture><feature name="org.gnu.gdb.aarch64.core"\
    ><reg name="x0" bitsize="64"/><reg name="x1" bitsize="64"/><reg name="x2" \
    bitsize="64"/><reg name="x3" bitsize="64"/><reg name="x4" bitsize="64"/><r\
    eg name="x5" bitsize="64"/><reg name="x6" bitsize="64"/><reg name="x7" bit\
    size="64"/><reg name="x8" bitsize="64"/><reg name="x9" bitsize="64"/><reg \
    name="x10" bitsize="64"/><reg name="x11" bitsize="64"/><reg name="x12" bit\
    size="64"/><reg name="x13" bitsize="64"/><reg name="x14" bitsize="64"/><re\
    g name="x15" bitsize="64"/><reg name="x16" bitsize="64"/><reg name="x17" b\
    itsize="64"/><reg name="x18" bitsize="64"/><reg name="x19" bitsize="64"/><\
    reg name="x20" bitsize="64"/><reg name="x21" bitsize="64"/><reg name="x22"\
     bitsize="64"/><reg name="x23" bitsize="64"/><reg name="x24" bitsize="64"/\
    ><reg name="x25" bitsize="64"/><reg name="x26" bitsize="64"/><reg name="x27\
    " bitsize="64"/><reg name="x28" bitsize="64"/><reg name="x29" bitsize="64"\
    /><reg name="x30" bitsize="64"/><reg name="sp" bitsize="64" type="data_ptr"\
    /><reg name="pc" bitsize="64" type="code_ptr"/><reg name="cpsr" bitsize="32\
    "/></feature></target>
    """
  private static let x64Xml: StaticString =
    """
    <?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd"><target version="\
    1.0"><architecture>i386:x86-64</architecture><feature name="org.gnu.gdb.i386.core"\
    ><reg name="rax" bitsize="64"/><reg name="rbx" bitsize="64"/><reg name="rcx\
    " bitsize="64"/><reg name="rdx" bitsize="64"/><reg name="rsi" bitsize="64"\
    /><reg name="rdi" bitsize="64"/><reg name="rbp" bitsize="64" type="data_ptr\
    "/><reg name="rsp" bitsize="64" type="data_ptr"/><reg name="r8" bitsize="6\
    4"/><reg name="r9" bitsize="64"/><reg name="r10" bitsize="64"/><reg name="\
    r11" bitsize="64"/><reg name="r12" bitsize="64"/><reg name="r13" bitsize="\
    64"/><reg name="r14" bitsize="64"/><reg name="r15" bitsize="64"/><reg name=\
    "rip" bitsize="64" type="code_ptr"/><reg name="eflags" bitsize="32"/><reg \
    name="cs" bitsize="32"/><reg name="ss" bitsize="32"/><reg name="ds" bitsiz\
    e="32"/><reg name="es" bitsize="32"/><reg name="fs" bitsize="32"/><reg nam\
    e="gs" bitsize="32"/></feature></target>
    """
  private static let rv64Xml: StaticString =
    """
    <?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd"><target version="\
    1.0"><architecture>riscv:rv64</architecture><feature name="org.gnu.gdb.riscv.cpu"\
    ><reg name="zero" bitsize="64"/><reg name="ra" bitsize="64" type="code_ptr"\
    /><reg name="sp" bitsize="64" type="data_ptr"/><reg name="gp" bitsize="64"\
    /><reg name="tp" bitsize="64"/><reg name="t0" bitsize="64"/><reg name="t1"\
     bitsize="64"/><reg name="t2" bitsize="64"/><reg name="fp" bitsize="64" ty\
    pe="data_ptr"/><reg name="s1" bitsize="64"/><reg name="a0" bitsize="64"/><\
    reg name="a1" bitsize="64"/><reg name="a2" bitsize="64"/><reg name="a3" bi\
    tsize="64"/><reg name="a4" bitsize="64"/><reg name="a5" bitsize="64"/><reg\
     name="a6" bitsize="64"/><reg name="a7" bitsize="64"/><reg name="s2" bitsi\
    ze="64"/><reg name="s3" bitsize="64"/><reg name="s4" bitsize="64"/><reg na\
    me="s5" bitsize="64"/><reg name="s6" bitsize="64"/><reg name="s7" bitsize=\
    "64"/><reg name="s8" bitsize="64"/><reg name="s9" bitsize="64"/><reg name=\
    "s10" bitsize="64"/><reg name="s11" bitsize="64"/><reg name="t3" bitsize="\
    64"/><reg name="t4" bitsize="64"/><reg name="t5" bitsize="64"/><reg name="\
    t6" bitsize="64"/><reg name="pc" bitsize="64" type="code_ptr"/></feature></\
    target>
    """
}
