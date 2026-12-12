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

  /// The primary name of register `number` in the exact target layout, or nil
  /// when the layout has no such register. These are the same spellings the
  /// target XML document uses, so LLDB's probe and XML discovery cannot name
  /// one machine register differently.
  public func registerInfoName(_ number: UInt64) -> StaticString? {
    switch self {
    case .aarch64:
      switch number {
      case 0: return "x0"
      case 1: return "x1"
      case 2: return "x2"
      case 3: return "x3"
      case 4: return "x4"
      case 5: return "x5"
      case 6: return "x6"
      case 7: return "x7"
      case 8: return "x8"
      case 9: return "x9"
      case 10: return "x10"
      case 11: return "x11"
      case 12: return "x12"
      case 13: return "x13"
      case 14: return "x14"
      case 15: return "x15"
      case 16: return "x16"
      case 17: return "x17"
      case 18: return "x18"
      case 19: return "x19"
      case 20: return "x20"
      case 21: return "x21"
      case 22: return "x22"
      case 23: return "x23"
      case 24: return "x24"
      case 25: return "x25"
      case 26: return "x26"
      case 27: return "x27"
      case 28: return "x28"
      case 29: return "x29"
      case 30: return "x30"
      case 31: return "sp"
      case 32: return "pc"
      case 33: return "cpsr"
      default: return nil
      }
    case .x64:
      switch number {
      case 0: return "rax"
      case 1: return "rbx"
      case 2: return "rcx"
      case 3: return "rdx"
      case 4: return "rsi"
      case 5: return "rdi"
      case 6: return "rbp"
      case 7: return "rsp"
      case 8: return "r8"
      case 9: return "r9"
      case 10: return "r10"
      case 11: return "r11"
      case 12: return "r12"
      case 13: return "r13"
      case 14: return "r14"
      case 15: return "r15"
      case 16: return "rip"
      case 17: return "eflags"
      case 18: return "cs"
      case 19: return "ss"
      case 20: return "ds"
      case 21: return "es"
      case 22: return "fs"
      case 23: return "gs"
      default: return nil
      }
    case .rv64:
      switch number {
      case 0: return "zero"
      case 1: return "ra"
      case 2: return "sp"
      case 3: return "gp"
      case 4: return "tp"
      case 5: return "t0"
      case 6: return "t1"
      case 7: return "t2"
      case 8: return "fp"
      case 9: return "s1"
      case 10: return "a0"
      case 11: return "a1"
      case 12: return "a2"
      case 13: return "a3"
      case 14: return "a4"
      case 15: return "a5"
      case 16: return "a6"
      case 17: return "a7"
      case 18: return "s2"
      case 19: return "s3"
      case 20: return "s4"
      case 21: return "s5"
      case 22: return "s6"
      case 23: return "s7"
      case 24: return "s8"
      case 25: return "s9"
      case 26: return "s10"
      case 27: return "s11"
      case 28: return "t3"
      case 29: return "t4"
      case 30: return "t5"
      case 31: return "t6"
      case 32: return "pc"
      default: return nil
      }
    }
  }

  /// An architecture spelling alias for register `number`, when one exists.
  /// Aliases are names for the same machine register, never pseudo-registers
  /// with a different width or byte extent.
  public func registerInfoAlternateName(_ number: UInt64) -> StaticString? {
    switch self {
    case .aarch64:
      switch number {
      case 29: return "fp"
      case 30: return "lr"
      default: return nil
      }
    case .x64:
      switch number {
      case 6: return "fp"
      case 7: return "sp"
      case 16: return "pc"
      default: return nil
      }
    case .rv64:
      switch number {
      case 8: return "s0"
      default: return nil
      }
    }
  }

  /// The debugger's generic role for register `number`, or nil when the ABI
  /// assigns no such role. Argument-register roles are the architecture's
  /// calling-convention facts; they do not assert that the interrupted kernel
  /// was itself at a function call boundary.
  public func registerInfoGeneric(_ number: UInt64) -> StaticString? {
    switch self {
    case .aarch64:
      switch number {
      case 0: return "arg1"
      case 1: return "arg2"
      case 2: return "arg3"
      case 3: return "arg4"
      case 4: return "arg5"
      case 5: return "arg6"
      case 6: return "arg7"
      case 7: return "arg8"
      case 29: return "fp"
      case 30: return "ra"
      case 31: return "sp"
      case 32: return "pc"
      case 33: return "flags"
      default: return nil
      }
    case .x64:
      switch number {
      case 5: return "arg1"
      case 4: return "arg2"
      case 3: return "arg3"
      case 2: return "arg4"
      case 8: return "arg5"
      case 9: return "arg6"
      case 6: return "fp"
      case 7: return "sp"
      case 16: return "pc"
      case 17: return "flags"
      default: return nil
      }
    case .rv64:
      switch number {
      case 1: return "ra"
      case 2: return "sp"
      case 8: return "fp"
      case 10: return "arg1"
      case 11: return "arg2"
      case 12: return "arg3"
      case 13: return "arg4"
      case 14: return "arg5"
      case 15: return "arg6"
      case 16: return "arg7"
      case 17: return "arg8"
      case 32: return "pc"
      default: return nil
      }
    }
  }

  /// The DWARF number for register `number`, or nil when the architecture
  /// assigns no machine-register number to it. AArch64 x0 through sp and pc
  /// use DWARF numbers 0 through 32; x64 uses the x86-64 numbering; rv64 x0
  /// through x31 use 0 through 31. Tarwin's x64 eflags and selector capture
  /// and rv64 program counter have no machine-register DWARF number in those
  /// mappings, so omission is exact rather than an invented number.
  public func registerInfoDwarfNumber(_ number: UInt64) -> UInt64? {
    switch self {
    case .aarch64:
      return number <= 32 ? number : nil
    case .x64:
      switch number {
      case 0: return 0  // rax
      case 1: return 3  // rbx
      case 2: return 2  // rcx
      case 3: return 1  // rdx
      case 4: return 4  // rsi
      case 5: return 5  // rdi
      case 6: return 6  // rbp
      case 7: return 7  // rsp
      case 8...15: return number
      case 16: return 16  // rip
      default: return nil
      }
    case .rv64:
      return number <= 31 ? number : nil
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
