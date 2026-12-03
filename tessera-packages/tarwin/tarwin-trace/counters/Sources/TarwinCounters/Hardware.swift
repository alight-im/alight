// The register access of each architecture's unit in a kernel image, over
// the accessors in `TarwinCountersAsm`. A hosted build has none of them:
// its tests drive the units through models of their registers.

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_counters_arm_read")
  func armCounterRegisterRead(_ register: UInt64) -> UInt64
  @_extern(c, "tarwin_counters_arm_write")
  func armCounterRegisterWrite(_ register: UInt64, _ value: UInt64)
  @_extern(c, "tarwin_counters_arm_profile_sync")
  func armCounterProfileSync()

  /// The PMUv3 system registers of the CPU this runs on.
  public struct ArmPmuSystemRegisters: ArmPmuRegisters {
    public init() {}
    public func read(_ register: ArmPmuRegister) -> UInt64 {
      armCounterRegisterRead(UInt64(register.rawValue))
    }
    public func write(_ register: ArmPmuRegister, _ value: UInt64) {
      armCounterRegisterWrite(UInt64(register.rawValue), value)
    }
    public func synchronizeProfiling() { armCounterProfileSync() }
  }
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_counters_x64_rdmsr")
  func x64CounterReadMSR(_ register: UInt32) -> UInt64
  @_extern(c, "tarwin_counters_x64_wrmsr")
  func x64CounterWriteMSR(_ register: UInt32, _ value: UInt64)
  @_extern(c, "tarwin_counters_x64_cpuid")
  func x64CounterCpuid(_ leaf: UInt32, _ subleaf: UInt32, _ out: UnsafeMutablePointer<UInt32>)

  /// The model-specific registers and CPUID of the CPU this runs on.
  public struct X64PmuProcessor: X64PmuAccess {
    public init() {}
    public func readMSR(_ register: UInt32) -> UInt64 { x64CounterReadMSR(register) }
    public func writeMSR(_ register: UInt32, _ value: UInt64) {
      x64CounterWriteMSR(register, value)
    }
    public func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> (UInt32, UInt32, UInt32, UInt32) {
      var out: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
      // The accessor writes exactly the four words of the tuple.
      withUnsafeMutablePointer(to: &out) {
        $0.withMemoryRebound(to: UInt32.self, capacity: 4) { x64CounterCpuid(leaf, subleaf, $0) }
      }
      return out
    }
  }
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_counters_rv_read")
  func rvCounterRead(_ csr: UInt64) -> UInt64
  @_extern(c, "tarwin_counters_rv_overflow")
  func rvCounterOverflow() -> UInt64
  @_extern(c, "tarwin_counters_rv_clear_pending")
  func rvCounterClearPending()
  @_extern(c, "tarwin_counters_rv_sbi")
  func rvCounterSbi(
    _ function: UInt64, _ arguments: UnsafePointer<UInt64>, _ result: UnsafeMutablePointer<UInt64>)

  /// The counter CSRs of the hart this runs on and its SBI firmware.
  public struct RvPmuSupervisor: RvPmuAccess {
    public init() {}
    public func sbi(
      _ function: UInt64, _ a0: UInt64, _ a1: UInt64, _ a2: UInt64, _ a3: UInt64, _ a4: UInt64
    ) -> (Int64, UInt64) {
      var arguments: (UInt64, UInt64, UInt64, UInt64, UInt64) = (a0, a1, a2, a3, a4)
      var result: (UInt64, UInt64) = (0, 0)
      // The accessor reads the five argument words and writes the two
      // result words.
      withUnsafeMutablePointer(to: &arguments) { arguments in
        arguments.withMemoryRebound(to: UInt64.self, capacity: 5) { arguments in
          withUnsafeMutablePointer(to: &result) {
            $0.withMemoryRebound(to: UInt64.self, capacity: 2) {
              rvCounterSbi(function, arguments, $0)
            }
          }
        }
      }
      return (Int64(bitPattern: result.0), result.1)
    }
    public func readCounter(_ csr: UInt16) -> UInt64 { rvCounterRead(UInt64(csr)) }
    public func readOverflow() -> UInt64 { rvCounterOverflow() }
    public func clearOverflowPending() { rvCounterClearPending() }
  }
#endif
