import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinSyscall
import Tarboot
import TarbootSet
import TarwinArchHostedMachine
import TarwinBoot
import TarwinDevice
import TarwinKernelImageFixture
import TarwinPower
import TarwinPowerDevices
import struct TarwinSecurity.RevocationWireList
import TarwinTrainPublish
import TarwinTrainSigning
import TarwinUpdate
import TarwinUpdateAuthority
import TarwinDeviceKit
import TarwinUpdateDevices
import TarwinUpdateDrivers
import TarwinUpdateHosted
import TarwinTaskCore
import TarwinUpdateProcesses
import TarwinUpdateLive
import TarwinUpdateNet
import TarwinUpdateFiles
import TRFS

// Benchmarks for the update path. Each measurement prints the cost per unit
// at two sizes, so growth with data shows directly: per-byte and
// per-operation costs must not rise with the input, and table operations
// must not depend on how many processes or trains exist.
//
// Run: swift run -c release tarwin-update-bench

func measure(_ label: String, units: Int, unit: String, _ body: () -> UInt64) {
  // The fastest of three runs: the machine is shared and noise only adds time.
  let clock = ContinuousClock()
  var sink: UInt64 = 0
  var nanoseconds = UInt64.max
  for _ in 0..<3 {
    let elapsed = clock.measure { sink = body() }
    nanoseconds = min(
      nanoseconds,
      UInt64(elapsed.components.seconds) * 1_000_000_000
        + UInt64(elapsed.components.attoseconds / 1_000_000_000))
  }
  let hundredths = nanoseconds * 100 / UInt64(units)
  let fraction = hundredths % 100
  print(
    "\(label): \(hundredths / 100).\(fraction < 10 ? "0" : "")\(fraction) ns/\(unit)"
      + " over \(units) [\(sink & 0xff)]")
}

func trains(_ count: Int) -> [TarwinTrainVersion] {
  var result: [TarwinTrainVersion] = []
  var year: UInt8 = 26
  var month: UInt8 = 11
  var week: UInt8 = 1
  while result.count < count {
    result.append(TarwinTrainVersion(year: year, month: month, week: week)!)
    week += 1
    if week > 4 {
      week = 1
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
  }
  return result
}

// Boot set and delta hashing: per-byte cost at 1 MiB and 64 MiB.
for megabytes in [1, 64] {
  let input = [UInt8](repeating: 0x5a, count: megabytes << 20)
  measure("sha256 \(megabytes) MiB", units: input.count, unit: "byte") {
    input.withUnsafeBytes { SHA256.hash($0).w0 }
  }
}

// The system-call table's digest: per-call cost at 200 and 20,000 calls.
for calls in [200, 20_000] {
  let name = Array("endpointReceiveMany".utf8)
  measure("system-call table digest, \(calls) calls", units: calls, unit: "call") {
    var hasher = SystemCallTableHasher()
    name.withUnsafeBytes { name in
      for number in 1...calls { hasher.add(number: UInt64(number), name: name) }
    }
    return hasher.finish()!.w0
  }
}

// Entered-side trampoline residue validation is fixed-width by construction:
// each sample is exactly 32 integer words on every reference ISA. The two
// batch sizes show that the per-word cost does not grow with how many entry
// samples a kernel or probe validates.
for samples in [1_024, 16_384] {
  let words = InlineArray<32, UInt64>(repeating: 0)
  measure(
    "trampoline integer-register residue, \(samples) samples",
    units: samples * 32, unit: "register word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(words) { total &+= 1 }
    }
    return total
  }
}

// aarch64 hardware-debug neutrality is a fixed-width 68-word sample at the
// architectural maximum: MDSCR, MDCR, the two lock samples and sixteen
// breakpoint and sixteen watchpoint control/value pairs. The
// implementation-count guard keeps unimplemented registers out of the scan
// while the proof itself remains allocation-free.
for samples in [1_024, 16_384] {
  let zeroes = InlineArray<16, UInt64>(repeating: 0)
  measure(
    "aarch64 trampoline debug residue, \(samples) samples",
    units: samples * 68, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64DebugControlNeutral(
        mdscrEL1: 0, mdcrEL2: 0, osdlrEL1: 0, oslsrEL1: 0,
        breakpointCount: 16, watchpointCount: 16,
        breakpointControls: zeroes, breakpointValues: zeroes,
        watchpointControls: zeroes, watchpointValues: zeroes)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 hardware-debug neutrality is a fixed five-register sample. It is
// validated independently of the larger control-register proof because the
// entered kernel must establish it before trusting even its first execution
// under a debugger-capable machine.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline debug residue, \(samples) samples",
    units: samples * 13, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64DebugControlNeutral(
        dr0: 0, dr1: 0, dr2: 0, dr3: 0, dr7: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 CET/FRED control-file neutrality is a fixed sixteen-word sample. It is
// independent of the CR4 master-enable proof so a service can scale entry
// samples without allocating one object per observed MSR.
for samples in [1_024, 16_384] {
  let words = InlineArray<16, UInt64>(repeating: 0)
  measure(
    "x64 trampoline CET/FRED residue, \(samples) samples",
    units: samples * 16, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64ControlFlowMSRNeutral(words) { total &+= 1 }
    }
    return total
  }
}

// aarch64 guarded-control-stack dormant-control and pointer neutrality is a
// fixed four-word first-instruction sample. The proof is independent of the
// depth or memory contents of any control stack the replaced kernel used.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline GCS-control/pointer residue, \(samples) samples",
    units: samples * 4, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64DormantGCSControlNeutral(gcscrEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64GCSPointerNeutral(gcsprEL2: 0, gcsprEL1: 0, gcsprEL0: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 thread/context-identity neutrality is a fixed ten-word
// first-instruction sample. The proof is independent of which per-CPU,
// thread-local, process or speculation context the replaced kernel's identity
// words named.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline thread/context-identity residue, \(samples) samples",
    units: samples * 10, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64ThreadIdentityNeutral(
        tpidrEL2: 0, tpidrEL1: 0, tpidrEL0: 0, tpidrroEL0: 0, tpidr2EL0: 0),
        SoftRebootTrampolineEntryControl.aarch64ContextIdentityNeutral(contextidrEL2: 0, contextidrEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64SoftwareContextNumberNeutral(
          scxtnumEL2: 0, scxtnumEL12: 0, scxtnumEL0: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 memory-tag fault and generation neutrality is a fixed
// five-register first-instruction sample across the live host, dormant
// non-host and stopped-user sticky-fault halves plus the per-processor
// generator seed and policy file.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline memory-tag residue, \(samples) samples",
    units: samples * 5, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64TagFaultStatusNeutral(
        tfsrEL2: 0, tfsrEL12: 0, tfsre0EL1: 0),
        SoftRebootTrampolineEntryControl.aarch64TagGenerationControlNeutral(
          rgsrEL1: 0, gcrEL1: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 countdown-timer neutrality is a fixed four-register sample: the
// hypervisor and architectural physical/virtual timer controls the entered
// kernel checks before trusting its first unmasked interrupt window.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline timer residue, \(samples) samples",
    units: samples * 4, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64TimerControlNeutral(
        cnthp: 0, cnthv: 0, cntp: 0, cntv: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 TSC-deadline, TSC-adjust and TSC-aux neutrality are the three
// machine-visible time-control words of the replaced kernel's countdown,
// time base and processor identity.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline timer residue, \(samples) samples",
    units: samples * 3, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64TscDeadlineNeutral(deadline: 0),
        SoftRebootTrampolineEntryControl.x64TscAdjustNeutral(adjust: 0),
        SoftRebootTrampolineEntryControl.x64TscAuxNeutral(aux: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 memory-type neutrality is a fixed two-control-word first-instruction
// sample: CR0's cache-disable/not-write-through bits inside the wider control
// proof plus exact IA32_PAT ownership. Its cost cannot grow with the size of
// memory whose cache behaviour those controls reinterpret.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline memory-type residue, \(samples) samples",
    units: samples * 2, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: 0x8000_0001, cr3: 0x1000, cr4: (1 << 5) | (1 << 2) | (1 << 9) | (1 << 10),
        efer: 0xd00, rflags: 2),
        SoftRebootTrampolineEntryControl.x64MemoryTypeControlNeutral(
          pat: 0x0007_0406_0007_0406, patEvidence: 1)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 SVM host-state neutrality is one ownership word: its cost is constant
// in the size or lifetime of the host-state page the replaced kernel owned.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline virtualization host-state residue, \(samples) samples",
    units: samples, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64VirtualizationHostStateNeutral(vmHsavePA: 0) {
        total &+= 1
      }
    }
    return total
  }
}

// x64 performance-monitor neutrality is a fixed nine-control-word sample
// independent of how many counters the machine implements: the entered kernel
// OR-reduces event selectors while sampling them, so the proof cost is linear
// in implemented counters on the machine and constant in later history.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline performance-monitor residue, \(samples) samples",
    units: samples * 9, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64PerformanceMonitorNeutral(
        fixedControl: 0, globalControl: 0, overflowStatus: 0,
        overflowCounterMask: 0x1_0000_0007, eventSelectOr: 0, pebsEnable: 0,
        pebsDataConfiguration: 0, debugStoreArea: 0, ibsOpControl: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 branch-record neutrality is a fixed six-control-word sample after the
// entered kernel's OR-reduction of the CPUID-enumerated LBR bank. The
// machine-side read cost is linear in the active depth, while validation of
// the ownership boundary itself does not grow with the execution history
// those records could otherwise disclose.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline branch-record residue, \(samples) samples",
    units: samples * 6, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64BranchRecordNeutral(
        debugControl: 0, lbrControl: 0, lbrDepth: 32, maximumDepth: 32,
        lbrRecordOr: 0, lerRecordOr: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 processor-trace neutrality is a fixed seven-control-word sample after
// the entered kernel's OR-reduction of implemented filtering address pairs
// and trigger configuration registers. The machine-side sampling cost is
// linear in the small CPUID-enumerated banks; validation of the handoff
// boundary itself does not grow with trace buffer size or trace history.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline processor-trace residue, \(samples) samples",
    units: samples * 7, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64ProcessorTraceControlNeutral(
        control: 0, status: 0, outputBase: 0, outputMaskPointers: 0x7f,
        cr3Match: 0, addressFilterOr: 0, triggerConfigOr: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 memory-partitioning neutrality is a fixed twenty-three-control-word
// sample: feature, EL3, MPAM 2 and implementation evidence, the stopped-thread,
// live-host, dormant-host and streaming-SME selection words, the hypervisor
// exposure/control words, virtual-identifier ownership and the eight-entry
// fixed-width legacy virtual-map bank. The machine-side sampling cost is linear in the small
// MPAMIDR-enumerated bank, while validation of the handoff boundary itself
// does not grow with cache or memory-bandwidth history.
var neutralVirtualPartitionMaps = InlineArray<8, UInt64>(repeating: 0)
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline memory-partitioning residue, \(samples) samples",
    units: samples * 23, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64MemoryPartitioningNeutral(
        mpamEvidence: 1, el3Evidence: 0, mpamv2Evidence: 0,
        mpamidrEL1: (UInt64(1) << 17) | (UInt64(7) << 18),
        mpam0EL1: 0, mpam2EL2: 0, mpam1EL12: 0, mpamsmEL1: 0,
        mpamhcrEL2: 0, mpamvpmvEL2: 0, vpmCount: 8,
        mpamctl2EL2: 0, mpamctl1EL12: 0, mpamvidcrEL2: 0, mpamvidsrEL2: 0,
        virtualPartitionMaps: neutralVirtualPartitionMaps)
      {
        total &+= 1
      }
    }
    return total
  }
}

// MPAM bandwidth-control neutrality is a fixed eight-control-word sample:
// feature/implementation evidence, the four exception-level or streaming
// controls and the hypervisor cap.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline memory-bandwidth residue, \(samples) samples",
    units: samples * 8, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64MemoryBandwidthNeutral(
        bandwidthEvidence: 1, mpamidrEL1: UInt64(1) << 56, mpambwidrEL1: 1,
        mpambw0EL1: 0, mpambw2EL2: 0, mpambw1EL12: 0,
        mpambwsmEL1: 0, mpambwcapEL2: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// Banked exception, auxiliary/deferred fault, trap-vector, trap-frame and
// interrupt-enable neutrality is a fixed twenty-four-control-word sample across
// the three reference ISAs: aarch64's four live and four dormant exception-
// evidence words, four live/dormant auxiliary fault-status words, one
// physical deferred-error syndrome word and its live and dormant vector
// bases, x64's IDTR base and limit, and rv64's trap vector,
// supervisor scratch, three live trap-frame words, live countdown cursor and
// supervisor interrupt-enable file. The predicates
// run in the same failure-edge class because a sample is useful only before
// the entered kernel installs its own trap composition.
for samples in [1_024, 16_384] {
  measure(
    "trampoline trap-control residue, \(samples) samples",
    units: samples * 24, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64ExceptionStateNeutral(
        spsrEL2: 0, elrEL2: 0, esrEL2: 0, farEL2: 0,
        spsrEL12: 0, elrEL12: 0, esrEL12: 0, farEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64AuxiliaryFaultStatusNeutral(
          afsr0EL2: 0, afsr1EL2: 0, afsr0EL12: 0, afsr1EL12: 0),
        SoftRebootTrampolineEntryControl.aarch64DeferredErrorStatusNeutral(disrEL1: 0),
        SoftRebootTrampolineEntryControl.aarch64TrapVectorNeutral(vbarEL2: 0, vbarEL12: 0),
        SoftRebootTrampolineEntryControl.x64InterruptVectorNeutral(idtBase: 0, idtLimit: 0),
        SoftRebootTrampolineEntryControl.rv64TrapControlNeutral(stvec: 0, sie: 0),
        SoftRebootTrampolineEntryControl.rv64SupervisorScratchNeutral(sscratch: 0),
        SoftRebootTrampolineEntryControl.rv64SupervisorTrapFrameNeutral(
          sepc: 0, scause: 0, stval: 0),
        SoftRebootTrampolineEntryControl.rv64SupervisorTimerNeutral(stimecmp: UInt64.max)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 entry ownership beyond IDTR is another fixed-width sample: GDTR's
// two words, three segment bases, three syscall-entry control words and the
// four compatibility-SYSCALL/SYSENTER control words. The cost is in the same
// first-instruction evidence class as trap control.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline entry-control residue, \(samples) samples",
    units: samples * 12, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64DescriptorTableNeutral(gdtBase: 0, gdtLimit: 0),
        SoftRebootTrampolineEntryControl.x64SegmentBaseNeutral(fsBase: 0, gsBase: 0, kernelGSBase: 0),
        SoftRebootTrampolineEntryControl.x64SystemCallControlNeutral(star: 0, lstar: 0, sfmask: 0),
        SoftRebootTrampolineEntryControl.x64SystemEntryControlNeutral(
          cstar: 0, sysenterCS: 0, sysenterESP: 0, sysenterEIP: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 speculative-store-bypass neutrality is a fixed two-word proof of
// the opposite polarity: both current SSBS and the exception-entry default
// must be present no matter how much user execution preceded the jump.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline speculation residue, \(samples) samples",
    units: samples * 2, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64SpeculationControlNeutral(
        sctlrEL2: 1 << 44, ssbs: 1)
      {
        total &+= 1
      }
    }
    return total
  }
}

// x64 branch-prediction neutrality is another fixed first-instruction proof:
// the persistent control sample, CPUID capability word and EFER. Its cost is
// independent of how much user execution trained predictors before the jump.
for samples in [1_024, 16_384] {
  measure(
    "x64 trampoline speculation residue, \(samples) samples",
    units: samples, unit: "entry sample"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.x64SpeculationControlNeutral(
        specCtrl: 1 | 0x40 | 0x400, capabilities: 1 | 2 | 4 | 8 | 32, efer: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// rv64 predictor-overwrite evidence is a fixed relational proof over the
// retired-instruction delta and copied instruction count. Its cost does not
// grow with the overwrite depth: the depth is part of the architectural
// relation being checked, not a loop this predicate executes again.
for samples in [1_024, 16_384] {
  measure(
    "rv64 trampoline prediction overwrite evidence, \(samples) samples",
    units: samples * 2, unit: "counter word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.rv64PredictionOverwriteObserved(
        retiredInstructions: 4096 + 281, copiedInstructions: 4096,
        branchHistoryIterations: 64, returnStackDepth: 32, interruptBanks: 1)
      {
        total &+= 1
      }
    }
    return total
  }
}

// rv64 hypervisor-entry neutrality is likewise a fixed twenty-nine-register
// sample: hstatus plus hgatp and the eight machine control registers, the
// live hypervisor scratch word, two virtual-interrupt-enable evidence words,
// three AIA injection-control/priority words,
// two live hypervisor trap-evidence words and the eleven-word dormant virtual-supervisor reset
// image the entered kernel can observe before installing its hypervisor
// composition.
for samples in [1_024, 16_384] {
  measure(
    "rv64 trampoline hypervisor residue, \(samples) samples",
    units: samples * 29, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.rv64HypervisorControlNeutral(
        hstatus: 2 << 32, hgatp: 0, hedeleg: 0, hideleg: 0, hvip: 0, hie: 0,
        hcounteren: 0, henvcfg: 0, hgeie: 0, htimedelta: 0),
        SoftRebootTrampolineEntryControl.rv64HypervisorScratchNeutral(hscratch: 0),
        SoftRebootTrampolineEntryControl.rv64VirtualInterruptEnableNeutral(hvien: 0, fixedOnes: 0),
        SoftRebootTrampolineEntryControl.rv64HypervisorTrapEvidenceNeutral(htval: 0, htinst: 0),
        SoftRebootTrampolineEntryControl.rv64VirtualInterruptControlNeutral(
          hvictl: 0, hviprio1: 0, hviprio2: 0),
        SoftRebootTrampolineEntryControl.rv64GuestSystemStateNeutral(
          vsstatus: 2 << 32, vsie: 0, vstvec: 0, vsscratch: 0, vsepc: 0,
          vscause: 0, vstval: 0, vsip: 0, vsatp: 0, vstimecmp: 0, vsiselect: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// rv64 state-enable neutrality is a fixed eight-register first-instruction
// proof: four supervisor user-boundary words and four hypervisor guest
// boundary words. Its cost is independent of how much extension state the
// replaced kernel chose to make reachable.
for samples in [1_024, 16_384] {
  measure(
    "rv64 trampoline state-enable residue, \(samples) samples",
    units: samples * 8, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.rv64StateEnableControlNeutral(
        sstateen0: 0, sstateen1: 0, sstateen2: 0, sstateen3: 0,
        hstateen0: 0, hstateen1: 0, hstateen2: 0, hstateen3: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// rv64 interrupt-file neutrality is fixed-width after the entered kernel's
// OR-reduction of the two 32-bank indirect arrays. Validation itself remains
// independent of the implementation's interrupt identity count.
for samples in [1_024, 16_384] {
  measure(
    "rv64 trampoline interrupt-file residue, \(samples) samples",
    units: samples * 5, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.rv64InterruptFileNeutral(
        delivery: 0, threshold: 1, pendingOr: 0, enableOr: 0, selector: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 hypervisor-control neutrality is a fixed twenty-two-word
// first-instruction sample across virtual processor identity, HPFAR, HDBSS,
// RAS virtual error state, VNCR, HCRX and the first-generation and FGT2 trap
// register files. Zero padding represents optional surfaces the machine
// lacks.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline hypervisor-control residue, \(samples) samples",
    units: samples * 22, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64ProcessorIdentityControlNeutral(
        vpidrEL2: 0x410f_d080, vmpidrEL2: 0x8000_0001,
        midrEL1: 0x410f_d080, mpidrEL1: 0x8000_0001),
        SoftRebootTrampolineEntryControl.aarch64HypervisorFaultAddressNeutral(hpfarEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64HardwareDirtyTrackingNeutral(hdbssbrEL2: 0, hdbssprodEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64VirtualErrorControlNeutral(vdisrEL2: 0, vsesrEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64NestedVirtualizationControlNeutral(vncrEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64ExtendedHypervisorControlNeutral(hcrxEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64FineGrainedTrapControlNeutral(
          hfgrtrEL2: 0, hfgwtrEL2: 0, hfgitrEL2: 0,
          hdfgrtrEL2: 0, hdfgwtrEL2: 0, hafgrtrEL2: 0,
          hfgrtr2EL2: 0, hfgwtr2EL2: 0, hfgitr2EL2: 0,
          hdfgrtr2EL2: 0, hdfgwtr2EL2: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 virtual-interrupt neutrality is fixed-width after the entered
// kernel's implementation-width OR-reductions of list and active-priority
// registers. The measured predicate itself does not walk variable banks.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline virtual-interrupt residue, \(samples) samples",
    units: samples * 6, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64InterruptVirtualizationNeutral(
        ichHCREL2: 0, ichVMCREL2: 0, listRegisterOr: 0, activePriorityOr: 0,
        listRegisterCount: 4, preemptionBitCount: 5)
      {
        total &+= 1
      }
    }
    return total
  }
}

// aarch64 physical CPU-interface neutrality is fixed-width after the
// entered kernel's implementation-width OR-reduction of the active-priority
// banks. The measured predicate itself does not walk variable banks.
for samples in [1_024, 16_384] {
  measure(
    "aarch64 trampoline physical-interrupt residue, \(samples) samples",
    units: samples * 7, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64InterruptControlNeutral(
        iccIGRPEN0EL1: 0, iccIGRPEN1EL1: 0, iccPMREL1: 0,
        iccBPR0EL1: 0, iccBPR1EL1: 0,
        iccCTLREL1: (4 << 8) | (1 << 11) | (1 << 15), activePriorityOr: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// Counter, translation and vector-control neutrality is another fixed
// first-instruction sample: the live aarch64 host counter control and dormant
// non-host control, the five host and five dormant non-host stage-one
// translation-composition words, four dormant non-host extended
// translation-policy words, the two live/dormant extended system-control
// words,
// two aarch64 trace-filter controls, one aarch64 user-access-override word, one aarch64 data-independent-timing word, three aarch64 stack-selection/lower-bank
// ownership words, the five live/dormant scalable-vector mode/length controls,
// four ordinary floating-point/vector lane words, seven scalable-vector and
// matrix lane reductions and four hypervisor
// translation/trap controls, five active PMU control words, one activity-monitor
// user-access word and a virtual-count offset, x64's inverted TSD bit inside the wider CR4 proof,
// one x64 page-fault linear-address evidence word, one x64 task-priority
// interrupt-acceptance control word, exact x64 user/supervisor
// XSAVE component control, x64 vector-lane,
// user-key, AMX tile, APX extended-integer, user-wait/monitor, ENQCMD-identity and MPX supervisor-bounds residue, dormant x64 supervisor-key policy, one rv64
// supervisor counter-enable word, rv64's eager FS/VS boot fields, rv64's
// eleven-word dormant virtual-supervisor reset image and rv64's seven-word
// scalar floating-point/vector lane image. The batch sizes show
// the proof cost stays proportional to entries
// validated, never to machine counter count.
for samples in [1_024, 16_384] {
  measure(
    "trampoline translation/counter/vector-control residue, \(samples) samples",
    units: samples * 139, unit: "control word"
  ) {
    var total: UInt64 = 0
    for _ in 0..<samples {
      if SoftRebootTrampolineEntryControl.aarch64CounterAccessNeutral(cnthctlEL2: 0, cntkctlEL1: 0),
        SoftRebootTrampolineEntryControl.aarch64HostTranslationControlNeutral(
          ttbr0EL2: 0, ttbr1EL2: 0, tcrEL2: 0, mairEL2: 0, amairEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64DormantSystemControlNeutral(sctlrEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64DormantTranslationControlNeutral(
          ttbr0EL12: 0, ttbr1EL12: 0, tcrEL12: 0, mairEL12: 0, amairEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64ExtendedTranslationControlNeutral(
          tcr2EL2: 0, pirEL2: 0, pire0EL2: 0, s2pirEL2: 0, porEL2: 0, porEL0: 0),
        SoftRebootTrampolineEntryControl.aarch64DormantExtendedTranslationControlNeutral(
          tcr2EL12: 0, pirEL12: 0, pire0EL12: 0, porEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64ExtendedMemoryAttributeNeutral(
          mair2EL2: 0, amair2EL2: 0, mair2EL12: 0, amair2EL12: 0),
        SoftRebootTrampolineEntryControl.aarch64ExtendedSystemControlNeutral(
          sctlr2EL2: 0, sctlr2EL12: 0),
        SoftRebootTrampolineEntryControl.aarch64Stage2OverlayNeutral(s2porEL1: 0),
        SoftRebootTrampolineEntryControl.aarch64StatisticalProfilingNeutral(
          pmscrEL2: 0, pmscrEL12: 0, pmsicrEL1: 0, pmsirrEL1: 0,
          pmsfcrEL1: 0, pmsevfrEL1: 0, pmslatfrEL1: 0, pmsnevfrEL1: 0,
          pmsdsfrEL1: 0, pmblimitrEL1: 0, pmbptrEL1: 0, pmbsrEL1: 1 << 63),
        SoftRebootTrampolineEntryControl.aarch64BranchRecordControlNeutral(
          brbcrEL2: 0, brbcrEL12: 0, brbfcrEL1: 1 << 7, brbtsEL1: 0,
          brbeEvidence: 1),
        SoftRebootTrampolineEntryControl.aarch64TraceFilterNeutral(trfcrEL2: 0, trfcrEL12: 0),
        SoftRebootTrampolineEntryControl.aarch64UserAccessOverrideNeutral(uao: 0),
        SoftRebootTrampolineEntryControl.aarch64DataIndependentTimingNeutral(dit: 0),
        SoftRebootTrampolineEntryControl.aarch64StackOwnershipNeutral(spSel: 1, spEL1: 0, spEL0: 0),
        SoftRebootTrampolineEntryControl.aarch64TraceBufferNeutral(
          trblimitrEL1: 0, trbptrEL1: 0, trbbaserEL1: 0, trbsrEL1: 0,
          trbmarEL1: 0, trbtrgEL1: 0, trbmpamEL1: 0, trbeEvidence: 1),
        SoftRebootTrampolineEntryControl.aarch64ScalableVectorControlNeutral(
          svcr: 0, zcrEL2: 0, zcrEL12: 0,
          smcrEL2: 1 << 30, smcrEL12: 1 << 30, sme2Evidence: 1),
        SoftRebootTrampolineEntryControl.aarch64OrdinaryVectorStateNeutral(
          vectorOrLow: 0, vectorOrHigh: 0, fpcr: 0, fpsr: 0),
        SoftRebootTrampolineEntryControl.aarch64ScalableVectorStateNeutral(
          zOr: 0, predicateOr: 0, ffrOr: 0, streamingZOr: 0,
          streamingPredicateOr: 0, zaOr: 0, zt0Or: 0),
        SoftRebootTrampolineEntryControl.aarch64HypervisorControlNeutral(
          vtcrEL2: 1 << 31, vttbrEL2: 0, hstrEL2: 0, hacrEL2: 0,
          cntvoffEL2: 0),
        SoftRebootTrampolineEntryControl.aarch64PerformanceMonitorNeutral(
          pmcrEL0: 0, counterEnable: 0, interruptEnable: 0, overflowStatus: 0,
          userEnable: 0, pmuEvidence: 1),
        SoftRebootTrampolineEntryControl.aarch64ActivityMonitorAccessNeutral(amuserenrEL0: 0),
        SoftRebootTrampolineEntryControl.x64Neutral(
          cr0: 0, cr3: 0x1000, cr4: (1 << 2) | (1 << 9) | (1 << 10), efer: 0, rflags: 0),
        SoftRebootTrampolineEntryControl.x64ExtendedStateControlNeutral(xcr0: 1),
        SoftRebootTrampolineEntryControl.x64SupervisorExtendedStateControlNeutral(xss: 0),
        SoftRebootTrampolineEntryControl.x64ExtendedStateFaultControlNeutral(xfd: 0),
        SoftRebootTrampolineEntryControl.x64ExtendedStateFaultEvidenceNeutral(xfdError: 0),
        SoftRebootTrampolineEntryControl.x64PageFaultAddressNeutral(cr2: 0),
        SoftRebootTrampolineEntryControl.x64TaskPriorityControlNeutral(cr8: 0),
        SoftRebootTrampolineEntryControl.x64VectorStateNeutral(
          x87Control: 0x37f, x87Status: 0, x87Tag: 0xffff, mxcsr: 0x1f80,
          x87ExceptionOr: 0, x87DataOr: 0, xmmOr: 0, ymmOr: 0, zmmOr: 0, opmaskOr: 0),
        SoftRebootTrampolineEntryControl.x64UserProtectionKeyStateNeutral(pkru: 0),
        SoftRebootTrampolineEntryControl.x64AMXTileControlNeutral(tileConfigurationOr: 0),
        SoftRebootTrampolineEntryControl.x64ProtectionKeyControlNeutral(pkrs: 0),
        SoftRebootTrampolineEntryControl.x64HardwareFeedbackControlNeutral(
          pointer: 0, configuration: 0),
        SoftRebootTrampolineEntryControl.x64ThreadDirectorControlNeutral(control: 0),
        SoftRebootTrampolineEntryControl.x64UserInterruptControlNeutral(
          request: 0, handler: 0, stackAdjust: 0, misc: 0,
          postedInterrupt: 0, targetTable: 0, flag: 0),
        SoftRebootTrampolineEntryControl.x64APXRegisterStateNeutral(extendedRegisterOr: 0),
        SoftRebootTrampolineEntryControl.x64UserWaitControlNeutral(
          umwaitControl: 0,
          ignoreUserMonitor: 1, ignoreUserMonitorSupport: 1,
          monitorMitigation: 0, monitorMitigationSupport: 1),
        SoftRebootTrampolineEntryControl.x64MicrocodeMitigationControlNeutral(
          control: 0, support: 15),
        SoftRebootTrampolineEntryControl.x64ResourceControlAssociationNeutral(association: 0),
        SoftRebootTrampolineEntryControl.x64ResourceMonitorSelectionNeutral(selection: 0),
        SoftRebootTrampolineEntryControl.x64PASIDStateNeutral(pasid: 0),
        SoftRebootTrampolineEntryControl.x64MPXSupervisorControlNeutral(boundsConfiguration: 0),
        SoftRebootTrampolineEntryControl.x64MPXUserStateNeutral(
          boundRegistersOr: 0, boundsControlStatusOr: 0),
        SoftRebootTrampolineEntryControl.x64HardwareDutyCycleControlNeutral(
          packageControl: 0, threadControl: 1, hardwareDutyCycleSupport: 1),
        SoftRebootTrampolineEntryControl.x64HardwarePStateRequestNeutral(
          request: 0x8000ff01, hardwarePStateSupport: 1),
        SoftRebootTrampolineEntryControl.x64HardwarePStateMachineControlNeutral(
          packageRequest: 0x8000ff01, packageRequestSupport: 1, interruptEnable: 0),
        SoftRebootTrampolineEntryControl.x64HardwarePStateControlNeutral(control: 0),
        SoftRebootTrampolineEntryControl.x64HardwarePStateFeedbackNeutral(status: 0),
        SoftRebootTrampolineEntryControl.x64EnergyPerformanceBiasNeutral(bias: 0),
        SoftRebootTrampolineEntryControl.x64ClockModulationControlNeutral(modulation: 0),
        SoftRebootTrampolineEntryControl.x64CPUIDEnumerationControlNeutral(miscEnable: 0),
        SoftRebootTrampolineEntryControl.x64BusLockControlNeutral(
          memoryControl: 0, splitLockSupport: 0, ucLockSupport: 0),
        SoftRebootTrampolineEntryControl.x64ThermalInterruptControlNeutral(
          control: 0, packageControl: 0),
        SoftRebootTrampolineEntryControl.x64MachineCheckControlNeutral(
          machineCheckSupport: 1, bankCount: 4,
          globalControl: 0, controlOr: 0,
          correctedInterruptSupport: 1, correctedInterruptControlOr: 0,
          localMachineCheckSupport: 1, localMachineCheckControl: 0,
          cr4Enable: 0),
        SoftRebootTrampolineEntryControl.rv64CounterAccessNeutral(scounteren: 0),
        SoftRebootTrampolineEntryControl.rv64Neutral(senvcfg: 0, sstatus: 0x6600),
        SoftRebootTrampolineEntryControl.rv64GuestSystemStateNeutral(
          vsstatus: 2 << 32, vsie: 0, vstvec: 0, vsscratch: 0, vsepc: 0,
          vscause: 0, vstval: 0, vsip: 0, vsatp: 0, vstimecmp: 0, vsiselect: 0),
        SoftRebootTrampolineEntryControl.rv64FloatingPointVectorStateNeutral(
          floatingPointOr: 0, fcsr: 0, vectorOr: 0, vectorType: 0,
          vectorLength: 0, vectorStart: 0, vectorCSR: 0)
      {
        total &+= 1
      }
    }
    return total
  }
}

// Delta validation and installation onto a slot volume: per-sector cost at
// 256 and 16,384 sectors (1 MiB and 64 MiB of new system image), and the
// cost of finding a volume's published snapshot, which must not depend on
// how much the volume holds.
final class BenchDisk: SectorMedia {
  let blocks: UInt64
  var bytes: [UInt8]
  init(blocks: Int) {
    self.blocks = UInt64(blocks)
    bytes = [UInt8](repeating: 0, count: blocks * 4096)
    // A formatted, empty TRFS volume: generation 1 in sector 1.
    bytes.withUnsafeMutableBytes { raw in
      let anchor = UnsafeMutableRawBufferPointer(rebasing: raw[4096..<8192])
      let words: [UInt64] = [0x0001_0000_5346_5254, 1, 2, self.blocks]
      for (i, word) in words.enumerated() {
        anchor.storeBytes(of: word.littleEndian, toByteOffset: i * 8, as: UInt64.self)
      }
      SHA256.hash(UnsafeRawBufferPointer(rebasing: anchor[0..<4064])).write(into: anchor, at: 4064)
    }
  }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    bytes.withUnsafeBytes { into.copyMemory(from: .init(rebasing: $0[(Int(block) * 4096)..<(Int(block) * 4096 + 4096)])) }
    return true
  }
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    bytes.withUnsafeMutableBytes {
      UnsafeMutableRawBufferPointer(rebasing: $0[(Int(block) * 4096)...]).copyMemory(from: from)
    }
    return true
  }
  func flush() -> Bool { true }
}

let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
for sectors in [256, 16_384] {
  var stream = [UInt8](repeating: 0, count: systemDeltaHeaderBytes + sectors * 4096)
  for i in stride(from: systemDeltaHeaderBytes, to: stream.count, by: 61) {
    stream[i] = UInt8(truncatingIfNeeded: i)
  }
  let head = stream[(stream.count - 4096)...].withUnsafeBytes { SHA256.hash($0) }
  let extent = SystemDeltaExtent(
    baseRoot: .zero, baseTail: 2, targetRoot: head, targetHead: UInt64(sectors + 1),
    targetTail: UInt64(sectors + 2))
  let body = Array(stream[systemDeltaHeaderBytes...])
  stream.withUnsafeMutableBytes { output in
    var writer = SystemDeltaWriter(output: output, extent: extent)!
    body.withUnsafeBytes { body in
      for i in 0..<sectors {
        precondition(writer.append(.init(rebasing: body[(i * 4096)..<(i * 4096 + 4096)])))
      }
    }
    precondition(writer.finish())
  }
  measure("delta validate \(sectors) sectors", units: sectors, unit: "sector") {
    stream.withUnsafeBytes { SystemDelta($0)!.sectorCount }
  }
  let disk = BenchDisk(blocks: 2 * sectors + 64)
  let blank = disk.bytes
  measure("delta install \(sectors) sectors", units: sectors, unit: "sector") {
    disk.bytes = blank
    var volumes = TrfsSlotVolumes(a: disk, b: disk, scratch: page)!
    return stream.withUnsafeBytes { raw -> UInt64 in
      let delta = SystemDelta(raw)!
      precondition(volumes.begin(slot: .b, extent: delta.extent) == .append)
      precondition(delta.forEachSector { volumes.write(sector: $0, $1) })
      precondition(volumes.seal() == head && volumes.publish())
      return delta.sectorCount
    }
  }
  // A train that supersedes one installed and not booted appends to the
  // volume that train published: the same cost per sector, whatever the
  // volume already holds.
  let pending = disk.bytes
  var following = stream
  let followingHead: Digest256 = following.withUnsafeMutableBytes { output in
    for i in stride(from: systemDeltaHeaderBytes, to: output.count, by: 67) { output[i] ^= 0xa5 }
    let root = SHA256.hash(UnsafeRawBufferPointer(rebasing: output[(output.count - 4096)...]))
    let sectorBytes = Array(output[systemDeltaHeaderBytes...])
    var writer = SystemDeltaWriter(
      output: output,
      extent: SystemDeltaExtent(
        baseRoot: head, baseTail: UInt64(sectors + 2), targetRoot: root,
        targetHead: UInt64(2 * sectors + 1), targetTail: UInt64(2 * sectors + 2)))!
    sectorBytes.withUnsafeBytes { body in
      for i in 0..<sectors {
        precondition(writer.append(.init(rebasing: body[(i * 4096)..<(i * 4096 + 4096)])))
      }
    }
    precondition(writer.finish())
    return root
  }
  measure("superseding delta install \(sectors) sectors", units: sectors, unit: "sector") {
    disk.bytes = pending
    var volumes = TrfsSlotVolumes(a: disk, b: disk, scratch: page)!
    return following.withUnsafeBytes { raw -> UInt64 in
      let delta = SystemDelta(raw)!
      precondition(volumes.begin(slot: .b, extent: delta.extent) == .append)
      precondition(delta.forEachSector { volumes.write(sector: $0, $1) })
      precondition(volumes.seal() == followingHead && volumes.publish())
      return delta.sectorCount
    }
  }
  // A whole image that replaces what a slot holds (29.1, UP-043): the volume
  // is formatted, two anchor writes, and the image appended, so the cost for
  // each sector is that of an install onto an empty volume whatever the
  // volume held.
  let held = disk.bytes
  measure("whole image replacing a volume of \(2 * sectors) sectors", units: sectors, unit: "sector") {
    disk.bytes = held
    var volumes = TrfsSlotVolumes(a: disk, b: disk, scratch: page)!
    return stream.withUnsafeBytes { raw -> UInt64 in
      let delta = SystemDelta(raw)!
      precondition(volumes.publishedRoot(of: .b) == followingHead)
      precondition(volumes.begin(slot: .b, extent: delta.extent) == .unavailable)
      precondition(volumes.format(slot: .b))
      precondition(volumes.begin(slot: .b, extent: delta.extent) == .append)
      precondition(delta.forEachSector { volumes.write(sector: $0, $1) })
      precondition(volumes.seal() == head && volumes.publish())
      return delta.sectorCount
    }
  }
  measure("volume state with \(sectors) sectors", units: 20_000, unit: "lookup") {
    var found: UInt64 = 0
    for _ in 0..<20_000 { found &+= systemVolumeState(disk, scratch: page)!.tail }
    return found
  }
  // Recovery's reinstallation empties a slot's volume first: two anchor
  // writes, whatever the volume holds.
  measure("volume format with \(sectors) sectors", units: 2_000, unit: "format") {
    var volumes = TrfsSlotVolumes(a: disk, b: disk, scratch: page)!
    var done: UInt64 = 0
    for _ in 0..<2_000 where volumes.format(slot: .b) { done &+= 1 }
    precondition(done == 2_000)
    return done
  }
}

// PCR 12 measurement of a boot set through TarwinBoot's measured-root
// operation: per byte at 1 MiB and 64 MiB, against a TPM model that answers
// at once, so the figure is the kernel's own hashing, replay and log work.
struct BenchTpm: TpmPort {
  var buffer = [UInt8](repeating: 0, count: 128)
  var pcr = [UInt8](repeating: 0, count: 32)
  func byteCount() -> UInt64 { UInt64(buffer.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { buffer[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { buffer[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    var reply: [UInt8]
    if buffer[9] == 0x7e {
      reply =
        [128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 11, 3, 0, buffer[18], 0]
        + [0, 0, 0, 1, 0, 32] + pcr
    } else {
      let joined = pcr + Array(buffer[33..<65])
      var next = [UInt8](repeating: 0, count: 32)
      next.withUnsafeMutableBytes { out in
        joined.withUnsafeBytes { SHA256.hash($0) }.write(into: out, at: 0)
      }
      pcr = next
      reply = [128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
    }
    buffer.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

let eventLog = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
let specEvent =
  Array("Spec ID Event03".utf8) + [0] + [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
var logHeader = [UInt8](repeating: 0, count: 32)
logHeader[4] = 3
logHeader[28] = UInt8(specEvent.count)
logHeader += specEvent
for megabytes in [1, 64] {
  let bootSet = [UInt8](repeating: 0x3c, count: megabytes << 20)
  let hash = bootSet.withUnsafeBytes { SHA256.hash($0) }
  measure("pcr 12 measure \(megabytes) MiB boot set", units: bootSet.count, unit: "byte") {
    eventLog.initializeMemory(as: UInt8.self, repeating: 0)
    eventLog.copyBytes(from: logHeader)
    var measurements = UpdateMeasurements(
      port: BenchTpm(), log: eventLog, used: UInt64(logHeader.count),
      initialSystemPCR: .init(repeating: 0), initialSoftRebootPCR: .init(repeating: 0))
    precondition(bootSet.withUnsafeBytes { measurements.extendPCR12(bootSet: $0, digest: hash) })
    return measurements.logUsed
  }
}

// Boot block admission against a full 52-train window.
let history = trains(52)
let window = history.withUnsafeBufferPointer { TrainWindow(history: $0)! }
let headers = history.map { [0x54, 0x42, 0x49, 0x42, $0.year, $0.month, $0.week, 1] as [UInt8] }
measure("boot block admission", units: 2_000_000, unit: "block") {
  var accepted: UInt64 = 0
  for round in 0..<2_000_000 {
    let admission = headers[round % 52].withUnsafeBytes {
      admitBootBlock(header: $0, window: window)
    }
    if case .accepted = admission { accepted &+= 1 }
  }
  return accepted
}

// Hypervisor declaration resolution: calendar arithmetic and three bounds,
// independent of how many declarations the domain carries.
let abi = { (year: UInt16, month: UInt8) in LibTesseraABIVersion(year: year, month: month)! }
let hypervisorDeclaration = HypervisorDeclaration(
  introduced: abi(2026, 10), deprecated: abi(2029, 1), compatibilityShim: abi(2033, 1))!
let hypervisorKernels = [abi(2026, 9), abi(2027, 1), abi(2030, 1), abi(2033, 1)]
measure("hypervisor declaration resolution", units: 2_000_000, unit: "resolution") {
  var resolved: UInt64 = 0
  for round in 0..<2_000_000 {
    if hypervisorDeclaration.resolution(in: hypervisorKernels[round & 3]).resolves {
      resolved &+= 1
    }
  }
  return resolved
}

let base = [UInt8]("base".utf8).withUnsafeBytes { SHA256.hash($0) }
let target = [UInt8]("target".utf8).withUnsafeBytes { SHA256.hash($0) }

// Update-path choice: live activation is a fixed number of digest
// comparisons and the fallback window lookup is bounded, short window or full.
for windowLength in [2, 52] {
  let pathHistory = trains(windowLength)
  let pathWindow = pathHistory.withUnsafeBufferPointer { TrainWindow(history: $0)! }
  let kernel = [UInt8]("kernel".utf8).withUnsafeBytes { SHA256.hash($0) }
  let tableDigest = [UInt8]("table".utf8).withUnsafeBytes { SHA256.hash($0) }
  let pathManifest = TrainManifest(
    window: pathWindow, slot: .b, kernelChanged: false, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 1, bootSetSize: 4096, bootSetDigest: kernel,
    bootSetSignatureSize: 64, bootSetSignatureDigest: tableDigest, kernelDigest: kernel,
    systemCallTable: tableDigest, baseRoot: base, targetRoot: target,
    deltaSize: UInt64(systemDeltaHeaderBytes), deltaDigest: target)!
  let pathRunning = RunningSystem(
    train: pathHistory[0], slot: .a, kernelDigest: kernel, systemCallTable: tableDigest,
    softRebootAvailable: true)
  let otherKernelRunning = RunningSystem(
    train: pathHistory[0], slot: .a, kernelDigest: target, systemCallTable: tableDigest,
    softRebootAvailable: true)
  measure("update path choice, \(windowLength)-train window", units: 2_000_000, unit: "choice") {
    var live: UInt64 = 0
    var soft: UInt64 = 0
    for round in 0..<2_000_000 {
      let running = round & 1 == 0 ? pathRunning : otherKernelRunning
      switch updatePath(manifest: pathManifest, running: running) {
      case .liveActivation: live &+= 1
      case .softReboot: soft &+= 1
      case .fullReboot: break
      }
    }
    precondition(live == 1_000_000 && soft == 1_000_000)
    return live + soft
  }
}

// Snapshot table: bind and release cost with 1,000 and 1,000,000 live processes.
for processes in [1_000, 1_000_000] {
  var table = LiveSnapshots(bootRoot: base)
  var bindings: [SnapshotBinding] = []
  bindings.reserveCapacity(processes)
  measure("bind+release with \(processes) processes", units: processes * 2, unit: "call") {
    table = LiveSnapshots(bootRoot: base)
    bindings.removeAll(keepingCapacity: true)
    for _ in 0..<processes { bindings.append(table.bindNewProcess()) }
    _ = table.activate(target)
    var retained: UInt64 = 0
    for binding in bindings where table.releaseProcess(binding) == .retained { retained &+= 1 }
    return retained
  }
}

// Snapshot activation: reactivating roots already live scans only the fixed
// table, whether two entries or all sixteen are in use.
for mounted in [2, 16] {
  var table = LiveSnapshots(bootRoot: base)
  var pins: [SnapshotBinding] = [table.bindNewProcess()]
  var roots = [base]
  for index in 1..<mounted {
    let root = [UInt8]("snapshot \(index)".utf8).withUnsafeBytes { SHA256.hash($0) }
    guard case .activated = table.activate(root) else { preconditionFailure() }
    roots.append(root)
    pins.append(table.bindNewProcess())
  }
  measure("snapshot reactivation, \(mounted) live snapshots", units: 2_000_000, unit: "activation") {
    var activated: UInt64 = 0
    for round in 0..<2_000_000 {
      if case .activated = table.activate(roots[round & 1]) { activated &+= 1 }
    }
    precondition(activated == 2_000_000)
    return activated
  }
  withExtendedLifetime(pins) {}
}

// System-service restart: every service releases its binding and binds the
// current snapshot again, in reverse/forward service order. Cost per service
// must be the same for a small service set and a large one.
struct BenchRestartControl: UpdateSystemServiceControl {
  let count: Int
  var systemServiceCount: Int { count }
  mutating func stopForUpdate(_ service: Int) -> Bool { true }
  mutating func startFromSystemSnapshot(_ service: Int) -> Bool { true }
}
for services in [8, 256] {
  let bytes = SystemServiceRestartStorage.bytes(services: services)!
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  let storage = SystemServiceRestartStorage(services: services, memory: memory)!
  var manager = SystemServiceRestart(
    control: BenchRestartControl(count: services), storage: storage)
  var table = LiveSnapshots(bootRoot: base)
  for service in 0..<services {
    precondition(manager.adoptRunningService(service, binding: table.bindNewProcess()))
  }
  let iterations = 2_000
  measure(
    "system service restart, \(services) services", units: services * iterations,
    unit: "service restart"
  ) {
    var done: UInt64 = 0
    for _ in 0..<iterations {
      var retired = RetiredSnapshots()
      if manager.restartServices(&table, retired: &retired) { done &+= UInt64(services) }
    }
    precondition(done == UInt64(services * iterations))
    return done
  }
  memory.deallocate()
}

// Change log check: per-entry cost at 52 and 3,400 entries (seventy years of trains).
for count in [52, 3_400] {
  var text = "# Tarwin changes\n\n"
  var year = 26
  var month = 11
  var week = 1
  for _ in 0..<count {
    text += "## \(year).\(month).\(week)\n\n"
    for heading in [
      "Additions", "Removals", "Semantic changes", "Encoding changes", "Producer notes",
      "System calls", "Driver API", "Boot protocol", "Security",
    ] {
      text += "**\(heading):** None in this train, described at some realistic length here.\n\n"
    }
    week += 1
    if week > 4 {
      week = 1
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
  }
  let bytes = Array(text.utf8)
  measure("change log check \(count) entries", units: count, unit: "entry") {
    bytes.withUnsafeBytes { raw in
      if case .conforming(let entries) = checkChangeLog(raw, required: .current) {
        return UInt64(entries)
      }
      return 0
    }
  }
  // The train window of the newest train (UP-039). A log kept newest first,
  // as a release keeps it, is read only down to the window's oldest train:
  // the cost of the whole derivation does not grow with the entries below.
  let entries = text.split(separator: "## ", omittingEmptySubsequences: false).dropFirst().map { "## " + $0 }
  let newestFirst = Array(("# Tarwin changes\n\n" + entries.reversed().joined()).utf8)
  let newest = bytes.withUnsafeBytes { newestChangeLogTrain($0)! }
  measure("newest train of a newest-first log of \(count) entries", units: 1, unit: "lookup") {
    newestFirst.withUnsafeBytes { newestChangeLogTrain($0)!.year == 0 ? 0 : 1 }
  }
  measure("newest train of an oldest-first log of \(count) entries", units: count, unit: "entry") {
    bytes.withUnsafeBytes { newestChangeLogTrain($0)!.year == 0 ? 0 : 1 }
  }
  measure("train window from a newest-first log of \(count) entries", units: 1, unit: "window") {
    newestFirst.withUnsafeBytes { UInt64(changeLogTrainWindow($0, endingAt: newest)!.count) }
  }
  measure("train window from an oldest-first log of \(count) entries", units: count, unit: "entry") {
    bytes.withUnsafeBytes { UInt64(changeLogTrainWindow($0, endingAt: newest)!.count) }
  }
}

// Soft-reboot memory map: per-entry cost of describing the machine for the
// new kernel, at 64 and 16,384 entries of the running kernel's map.
for count in [64, 16_384] {
  var old = [UInt8](repeating: 0, count: count * 32)
  old.withUnsafeMutableBytes { raw in
    for i in 0..<count {
      // Alternating usable and firmware entries; the reserved range is the
      // large usable entry in the middle.
      let middle = i == count / 2
      let base = UInt64(i) << 24 + (i > count / 2 ? 1 << 30 : 0)
      raw.storeBytes(of: base.littleEndian, toByteOffset: i * 32, as: UInt64.self)
      raw.storeBytes(
        of: (middle ? UInt64(1 << 30) + (1 << 24) : UInt64(1 << 24)).littleEndian,
        toByteOffset: i * 32 + 8, as: UInt64.self)
      raw.storeBytes(
        of: UInt32(middle || i % 2 == 0 ? 0 : 3).littleEndian, toByteOffset: i * 32 + 16,
        as: UInt32.self)
    }
  }
  let reserved = PhysicalExtent(base: UInt64(count / 2) << 24, length: 1 << 30)
  let layout = SoftRebootLayout(
    reserved: reserved, bootSetSize: 64 << 20, mapEntries: UInt64(count) + 8, pageSize: 16384)!
  let kernel = layout.placingKernel(size: 32 << 20, alignment: 2 << 20, slide: 5)!
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: (count + 8) * 32, alignment: 8)
  var edits = [MemoryMapEdit](
    repeating: MemoryMapEdit(extent: reserved, kind: 0, from: 0), count: 3)
  let filled = edits.withUnsafeMutableBufferPointer {
    softRebootMapEdits(layout: layout, kernel: kernel, pageSize: 16384, into: $0)!
  }
  measure("soft reboot memory map \(count) entries", units: count, unit: "entry") {
    old.withUnsafeBytes { raw in
      edits.withUnsafeBufferPointer {
        rewriteMemoryMap(
          old: raw, count: UInt64(count),
          edits: UnsafeBufferPointer(rebasing: $0[0..<filled]), into: output) ?? 0
      }
    }
  }
  output.deallocate()
}

// x64 identity tables for the new kernel: per-gigabyte cost within and beyond
// the first 512 GiB PDPT page.
for gigabytes in [4, 512, 1024] {
  for large in [true, false] {
    let limit = UInt64(gigabytes) << 30
    let pages = Int(x64IdentityRootPages(limit: limit, gigabytePages: large)!)
    let tables = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 4096, alignment: 4096)
    measure(
      "x64 identity root \(gigabytes) GiB \(large ? "1 GiB" : "2 MiB") leaves",
      units: gigabytes, unit: "GiB"
    ) {
      writeX64IdentityRoot(tables: tables, physical: 0x10_0000, limit: limit, gigabytePages: large)
        ?? 0
    }
    tables.deallocate()
  }
}

// A train download: cost per byte must not depend on the train's size.
struct BenchTransport: TrainTransport {
  let manifest: [UInt8]
  let signature: [UInt8]
  let payload: UnsafeRawBufferPointer
  let bootSetSize: Int
  let bootSetSignature: [UInt8]

  /// Whether the publisher has no delta: only the whole image is there.
  var wholeOnly = false
  var whole = true

  mutating func ask(for edition: TrainEdition) { whole = edition == .wholeImage }

  mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    let source: UnsafeRawBufferPointer
    switch artifact {
    case .manifest:
      if wholeOnly && !whole { return 0 }
      return copy(manifest, offset, buffer)
    case .signature: return copy(signature, offset, buffer)
    case .bootSetSignature: return copy(bootSetSignature, offset, buffer)
    case .bootSet: source = UnsafeRawBufferPointer(rebasing: payload[0..<bootSetSize])
    case .delta: source = UnsafeRawBufferPointer(rebasing: payload[bootSetSize...])
    }
    let count = min(buffer.count, source.count - Int(offset))
    buffer.copyMemory(
      from: UnsafeRawBufferPointer(rebasing: source[Int(offset)..<(Int(offset) + count)]))
    return count
  }

  func copy(_ bytes: [UInt8], _ offset: UInt64, _ buffer: UnsafeMutableRawBufferPointer) -> Int {
    let count = min(buffer.count, bytes.count - Int(offset))
    for i in 0..<count { buffer[i] = bytes[Int(offset) + i] }
    return count
  }
}

/// Byte storage for the journaled download store: memory standing for the
/// data-volume file, with writes counted by whether they are staged bytes or
/// record journal entries.
final class BenchDownloadBacking: TrainDownloadBacking {
  let bytes: UnsafeMutableRawBufferPointer
  var stored = 0
  var records = 0
  var flushes = 0

  init(bytes: UnsafeMutableRawBufferPointer) { self.bytes = bytes }

  func read(at offset: Int, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard offset >= 0, offset + output.count <= bytes.count else { return false }
    output.copyMemory(
      from: UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + output.count)]))
    return true
  }

  func write(at offset: Int, from input: UnsafeRawBufferPointer) -> Bool {
    guard offset >= 0, offset + input.count <= bytes.count else { return false }
    UnsafeMutableRawBufferPointer(rebasing: bytes[offset..<(offset + input.count)])
      .copyMemory(from: input)
    if offset < trainDownloadStagingOffset { records += 1 } else { stored += input.count }
    return true
  }

  func flush() -> Bool {
    flushes += 1
    return true
  }
}

/// Slot volumes that hold nothing: the round's train is asked for whole.
struct BenchNoVolumes: SystemVolumeFormatter {
  mutating func begin(slot: BootSlot, extent: SystemDeltaExtent) -> SystemSnapshotStart {
    .unavailable
  }
  mutating func publishedRoot(of slot: BootSlot) -> Digest256? { nil }
  mutating func write(sector: UInt64, _ bytes: UnsafeRawBufferPointer) -> Bool { false }
  mutating func seal() -> Digest256? { nil }
  mutating func publish() -> Bool { false }
  mutating func discard() {}
  mutating func format(slot: BootSlot) -> Bool { false }
}

struct BenchNoDrivers: RequiredDriverInventory {
  var requiredDriverCount: Int { 0 }
  func requiredDriver(at index: Int) -> RequiredDriver {
    RequiredDriver(identifier: 0, api: .first)
  }
}

struct BenchNoActivation: LiveActivationPlatform {
  mutating func mountMeasured(_ root: Digest256) -> SnapshotMount { .absent }
  mutating func unmountSnapshot(_ root: Digest256) {}
  mutating func restartServices(_ snapshots: inout LiveSnapshots) -> Bool { false }
  mutating func retireSnapshot(_ root: Digest256) {}
}

/// A server that answers each range request from a `BenchTransport`.
final class BenchHttpServer: TrainConnection {
  var transport: BenchTransport
  var opens = 0
  var request: [UInt8] = []
  var head: [UInt8] = []
  var headSent = 0
  var artifact = TrainArtifact.manifest
  var next: UInt64 = 0
  var left = 0

  init(transport: BenchTransport) {
    self.transport = transport
    request.reserveCapacity(512)
    head.reserveCapacity(512)
  }

  func open() -> Bool {
    opens += 1
    return true
  }
  func close() {}

  func send(_ bytes: UnsafeRawBufferPointer) -> Int? {
    request.append(contentsOf: bytes)
    guard request.count >= 4, request.suffix(4).elementsEqual([13, 10, 13, 10]) else {
      return bytes.count
    }
    // "GET <prefix><name> HTTP/1.1": the name's fourth byte from its end
    // and its first tell the object apart.
    let pathEnd = request[4...].firstIndex(of: 0x20)!
    let name = request[4..<pathEnd].lastIndex(of: 0x2f)! + 1
    switch (request[name], request[pathEnd - 3]) {
    case (0x54, 0x4d): artifact = .manifest
    case (0x54, _): artifact = .signature
    case (0x42, 0x54): artifact = .bootSet
    case (0x42, _): artifact = .bootSetSignature
    default: artifact = .delta
    }
    var at = request.firstRange(of: Array("bytes=".utf8))!.upperBound
    var first: UInt64 = 0
    while request[at] != 0x2d {
      first = first * 10 + UInt64(request[at] - 0x30)
      at += 1
    }
    at += 1
    var last: UInt64 = 0
    while request[at] != 0x0d {
      last = last * 10 + UInt64(request[at] - 0x30)
      at += 1
    }
    request.removeAll(keepingCapacity: true)
    let size: UInt64
    switch artifact {
    case .manifest: size = UInt64(transport.manifest.count)
    case .signature: size = UInt64(transport.signature.count)
    case .bootSetSignature: size = UInt64(transport.bootSetSignature.count)
    case .bootSet: size = UInt64(transport.bootSetSize)
    case .delta: size = UInt64(transport.payload.count - transport.bootSetSize)
    }
    head.removeAll(keepingCapacity: true)
    headSent = 0
    if first >= size {
      left = 0
      head.append(
        contentsOf: "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\n\r\n".utf8)
    } else {
      let end = min(last, size - 1)
      next = first
      left = Int(end - first + 1)
      head.append(
        contentsOf:
          "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(first)-\(end)/\(size)\r\nContent-Length: \(left)\r\n\r\n"
          .utf8)
    }
    return bytes.count
  }

  func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    if headSent < head.count {
      let count = min(buffer.count, head.count - headSent)
      for i in 0..<count { buffer[i] = head[headSent + i] }
      headSent += count
      return count
    }
    guard left > 0 else { return 0 }
    let room = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<min(buffer.count, left)])
    let count = transport.read(artifact, at: next, into: room)!
    next += UInt64(count)
    left -= count
    return count
  }
}

struct BenchDownloadAuthority: TrainAuthority {
  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool { signature.count == 64 }
  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? { nil }
  func securityFloor() -> UInt64 { 0 }
}

// A record replacement is one 280-byte journaled write, its digest and
// two slot reads only when a run of the service begins; the cost is constant
// as generations accumulate because only the newest generation is compared.
do {
  let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let file = UnsafeMutableRawBufferPointer.allocate(
    byteCount: trainDownloadBackingBytes(stagedBytes: staging.count), alignment: 4096)
  let record = UnsafeMutableRawBufferPointer.allocate(
    byteCount: trainDownloadCheckpointBytes, alignment: 8)
  let backing = BenchDownloadBacking(bytes: file)
  measure("download record journal replacement", units: 1000, unit: "write") {
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)
    var written: UInt64 = 0
    for i in 0..<1000 {
      record[0] = UInt8(truncatingIfNeeded: i)
      precondition(store.storeRecord(UnsafeRawBufferPointer(record)))
      written += 1
    }
    return written
  }
  // A run of the service reads both slots once and continues from the newer
  // whole generation; that cost does not grow with the generation count.
  measure("download record journal continuation", units: 1000, unit: "restart") {
    var continued: UInt64 = 0
    for _ in 0..<1000 {
      var next = JournaledTrainDownloadStore(staging: staging, backing: backing)
      precondition(next.loadRecord(into: record))
      continued += 1
    }
    return continued
  }
  record.deallocate()
  file.deallocate()
  staging.deallocate()
}

for megabytes in [8, 256] {
  let half = megabytes << 19
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * half, alignment: 4096)
  for i in stride(from: 0, to: 2 * half, by: 8) {
    payload.storeBytes(of: UInt64(i) &* 0x9e37_79b9_7f4a_7c15, toByteOffset: i, as: UInt64.self)
  }
  let whole = UnsafeRawBufferPointer(payload)
  let history = trains(2)
  let window = history.withUnsafeBufferPointer { TrainWindow(history: $0)! }
  let any = SHA256.hash(UnsafeRawBufferPointer(rebasing: whole[0..<64]))
  let detached = [UInt8](repeating: 0x5a, count: 3373)
  let manifest = TrainManifest(
    window: window, slot: .b, kernelChanged: true, firmwareChanged: false, tarbootChanged: false,
    securityVersion: 1, bootSetSize: UInt64(half),
    bootSetDigest: SHA256.hash(UnsafeRawBufferPointer(rebasing: whole[0..<half])),
    bootSetSignatureSize: UInt64(detached.count),
    bootSetSignatureDigest: detached.withUnsafeBytes { SHA256.hash($0) },
    kernelDigest: any, systemCallTable: any, baseRoot: .zero, targetRoot: any,
    deltaSize: UInt64(half),
    deltaDigest: SHA256.hash(UnsafeRawBufferPointer(rebasing: whole[half...])))!
  var encoded = [UInt8](repeating: 0, count: trainManifestBytes)
  precondition(encoded.withUnsafeMutableBytes { manifest.encode(into: $0) })
  let staging = UnsafeMutableRawBufferPointer.allocate(
    byteCount: trainManifestBytes + trainSignatureCapacity + detached.count + 2 * half,
    alignment: 4096)
  let running = RunningSystem(
    train: history[0], slot: .a, kernelDigest: any, systemCallTable: any,
    softRebootAvailable: true)
  measure("train download \(megabytes) MiB in 64 KiB reads", units: megabytes, unit: "MiB") {
    var transport = BenchTransport(
      manifest: encoded, signature: [UInt8](repeating: 1, count: 64), payload: whole,
      bootSetSize: half, bootSetSignature: detached)
    var download = TrainDownload(staging: staging)!
    let step = download.advance(
      transport: &transport, authority: BenchDownloadAuthority(), running: running,
      holding: nil, chunk: 65536)
    precondition(step == .complete)
    return UInt64(download.staged(.delta).count)
  }
  // A slot that holds a snapshot the publisher has no delta from (UP-043):
  // the download asks for that delta, finds no manifest and takes the whole
  // image, one empty read more than the download above at either size.
  measure(
    "train download \(megabytes) MiB, whole image after no delta from the held root",
    units: megabytes, unit: "MiB"
  ) {
    var transport = BenchTransport(
      manifest: encoded, signature: [UInt8](repeating: 1, count: 64), payload: whole,
      bootSetSize: half, bootSetSignature: detached)
    transport.wholeOnly = true
    var download = TrainDownload(staging: staging)!
    let step = download.advance(
      transport: &transport, authority: BenchDownloadAuthority(), running: running,
      holding: any, chunk: 65536)
    precondition(step == .complete && download.edition == .wholeImage)
    return UInt64(download.staged(.delta).count)
  }
  // The service restarted with all but the last byte staged (UP-051): the
  // checkpoint and the download continued from it authenticate the manifest
  // and take the artifact's hash as the record states it, so one costs the
  // same whatever has been downloaded.
  do {
    var transport = BenchTransport(
      manifest: encoded, signature: [UInt8](repeating: 1, count: 64), payload: whole,
      bootSetSize: half, bootSetSignature: detached)
    var download = TrainDownload(staging: staging)!
    let all = UInt64(trainManifestBytes + 64 + detached.count + 2 * half)
    let step = download.advance(
      transport: &transport, authority: BenchDownloadAuthority(), running: running,
      holding: nil, chunk: 65536, budget: all - 1)
    precondition(step == .interrupted(.delta, offset: UInt64(half - 1)))
    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: trainDownloadCheckpointBytes, alignment: 8)
    measure(
      "download checkpoint and continuation with \(megabytes) MiB staged", units: 1000,
      unit: "restart"
    ) {
      var last: UInt64 = 0
      for _ in 0..<1000 {
        precondition(download.checkpoint(into: record))
        var next = TrainDownload(
          staging: staging, resuming: UnsafeRawBufferPointer(record),
          authority: BenchDownloadAuthority())!
        var rest = BenchTransport(
          manifest: encoded, signature: [UInt8](repeating: 1, count: 64), payload: whole,
          bootSetSize: half, bootSetSignature: detached)
        let step = next.advance(
          transport: &rest, authority: BenchDownloadAuthority(), running: running,
          holding: nil, chunk: 65536)
        precondition(step == .complete)
        last = UInt64(next.staged(.delta).count)
      }
      return last
    }
    record.deallocate()
  }
  // The update service's round (UP-053): the same download taken 1 MiB at a
  // time, with what each interval staged and a record of the progress stored
  // after it, up to the installation's verdict (this train's boot set is
  // not signed, so the verdict is a refusal after the manifest, the boot
  // set's digest and its signature were checked). The cost per MiB is the
  // download's plus one copy to the store, at either size, and the cost of
  // an interval does not depend on how many came before it.
  do {
    let file = UnsafeMutableRawBufferPointer.allocate(
      byteCount: trainDownloadBackingBytes(stagedBytes: staging.count), alignment: 4096)
    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: trainDownloadCheckpointBytes, alignment: 8)
    measure(
      "update round \(megabytes) MiB, stored and recorded each 1 MiB", units: megabytes,
      unit: "MiB"
    ) {
      var transport = BenchTransport(
        manifest: encoded, signature: [UInt8](repeating: 1, count: 64), payload: whole,
        bootSetSize: half, bootSetSignature: detached)
      var download = TrainDownload(staging: staging)!
      var store = JournaledTrainDownloadStore(
        staging: staging, backing: BenchDownloadBacking(bytes: file))
      var system = running
      var volumes = BenchNoVolumes()
      var bootSets = BenchBootSets(archive: [], signature: [])
      var slots = BenchSwitchSlots()
      var live = LiveSnapshots(bootRoot: any)
      var platform = BenchNoActivation()
      let end = continueTrainUpdate(
        &download, transport: &transport, store: &store, record: record, running: &system,
        authority: BenchDownloadAuthority(), drivers: BenchNoDrivers(), snapshots: &volumes,
        bootSets: &bootSets, slots: &slots, live: &live, platform: &platform, chunk: 65536,
        interval: 1 << 20, refetches: 0)
      precondition(end == .finished(.refused(.bootSetSignature)))
      precondition(store.backing.records >= megabytes && store.backing.stored >= 2 * half)
      return UInt64(store.backing.records)
    }
    record.deallocate()
    file.deallocate()
  }
  // Restoring the staging prefix a checkpoint covers is one exact read of
  // those bytes, at either size; it never scans or faults in the rest of the
  // staging file.
  do {
    let file = UnsafeMutableRawBufferPointer.allocate(
      byteCount: trainDownloadBackingBytes(stagedBytes: staging.count), alignment: 4096)
    measure("download staging restore \(megabytes) MiB", units: megabytes, unit: "MiB") {
      var store = JournaledTrainDownloadStore(
        staging: staging, backing: BenchDownloadBacking(bytes: file))
      precondition(store.loadStaged(0..<(2 * half)))
      return UInt64(2 * half)
    }
    file.deallocate()
  }
  // The same train published by an HTTP server (UP-040): one range request
  // for each read on one connection, so the cost per byte is the copy and
  // the hash plus a response head for each 64 KiB, at either size.
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048, alignment: 8)
  let hostName = Array("updates.example".utf8)
  let prefix = Array("/trains/next/".utf8)
  measure("train download over HTTP \(megabytes) MiB in 64 KiB reads", units: megabytes, unit: "MiB") {
    let server = BenchHttpServer(
      transport: BenchTransport(
        manifest: encoded, signature: [UInt8](repeating: 1, count: 64), payload: whole,
        bootSetSize: half, bootSetSignature: detached))
    return hostName.withUnsafeBytes { hostName in
      prefix.withUnsafeBytes { prefix in
        var source = HttpTrainSource(
          connection: server, host: hostName, prefix: prefix, slot: .b, scratch: scratch)!
        var download = TrainDownload(staging: staging)!
        let step = download.advance(
          transport: &source, authority: BenchDownloadAuthority(), running: running,
          holding: nil, chunk: 65536)
        precondition(step == .complete && server.opens == 1)
        return UInt64(download.staged(.delta).count)
      }
    }
  }
  scratch.deallocate()
  staging.deallocate()
  payload.deallocate()
}

// A slot's boot set on the EFI system partition: replacing and reading it
// back cost per byte of boot set, not per size of the volume or per file
// beside it.
final class BenchEsp: EspMedia {
  let blockBytes = 512
  let blocks: UInt64
  let bytes: UnsafeMutableRawBufferPointer

  /// A FAT32 volume of `megabytes` with `\EFI\TARWIN` and `others` files in
  /// the root, each one cluster long.
  init(megabytes: Int, others: Int, carriedImageMegabytes: Int = 0) {
    let total = megabytes << 11
    blocks = UInt64(total)
    bytes = .allocate(byteCount: total * 512, alignment: 4096)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    // One-sector clusters: every volume here has the 65,525 clusters that
    // make it FAT32.
    let perCluster = 1
    let reserved = 32
    let fatSectors = (total / perCluster + 2) * 4 / 512 + 1
    func put(_ value: Int, _ at: Int, _ count: Int) {
      for i in 0..<count { bytes[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(512, 11, 2)
    put(perCluster, 13, 1)
    put(reserved, 14, 2)
    put(2, 16, 1)
    put(0xf8, 21, 1)
    put(total, 32, 4)
    put(fatSectors, 36, 4)
    put(2, 44, 4)
    put(0xaa55, 510, 2)
    let data = reserved + 2 * fatSectors
    func link(_ cluster: Int, _ value: Int) {
      for copy in 0..<2 { put(value, (reserved + copy * fatSectors) * 512 + cluster * 4, 4) }
    }
    func entry(_ at: Int, _ name: String, _ attributes: Int, _ cluster: Int, _ size: Int) {
      var padded = Array(name.utf8)
      while padded.count < 11 { padded.append(0x20) }
      for i in 0..<11 { bytes[at + i] = padded[i] }
      put(attributes, at + 11, 1)
      put(0x21, at + 16, 2)
      put(0x21, at + 24, 2)
      put(cluster >> 16, at + 20, 2)
      put(cluster & 0xffff, at + 26, 2)
      put(size, at + 28, 4)
    }
    func start(_ cluster: Int) -> Int { (data + (cluster - 2) * perCluster) * 512 }
    link(0, 0x0fff_fff8)
    link(1, 0x0fff_ffff)
    // Root at 2 and as many clusters after it as its entries need, then
    // EFI, then TARWIN, then the other files.
    let rootClusters = ((others + 1) * 32 + perCluster * 512 - 1) / (perCluster * 512)
    for i in 0..<rootClusters { link(2 + i, i + 1 < rootClusters ? 3 + i : 0x0fff_ffff) }
    let efi = 2 + rootClusters
    let tarwin = efi + 1
    link(efi, 0x0fff_ffff)
    link(tarwin, 0x0fff_ffff)
    entry(start(2), "EFI", 0x10, efi, 0)
    entry(start(efi), ".", 0x10, efi, 0)
    entry(start(efi) + 32, "..", 0x10, 0, 0)
    entry(start(efi) + 64, "TARWIN", 0x10, tarwin, 0)
    entry(start(tarwin), ".", 0x10, tarwin, 0)
    entry(start(tarwin) + 32, "..", 0x10, efi, 0)
    for i in 0..<others {
      let digits = String(i)
      let name = "F" + String(repeating: "0", count: 7 - digits.count) + digits + "BIN"
      link(tarwin + 1 + i, 0x0fff_ffff)
      entry(start(2) + 32 * (i + 1), name, 0x20, tarwin + 1 + i, 1)
    }
    // A carried train's system image: `\EFI\TARWIN\TRAIN\IMAGE-B.TDL`.
    if carriedImageMegabytes > 0 {
      let train = tarwin + 1 + others
      let first = train + 1
      let clusters = carriedImageMegabytes << 11
      link(train, 0x0fff_ffff)
      entry(start(tarwin) + 64, "TRAIN", 0x10, train, 0)
      entry(start(train), ".", 0x10, train, 0)
      entry(start(train) + 32, "..", 0x10, tarwin, 0)
      entry(start(train) + 64, "IMAGE-B TDL", 0x20, first, carriedImageMegabytes << 20)
      for i in 0..<clusters { link(first + i, i + 1 < clusters ? first + i + 1 : 0x0fff_ffff) }
      for i in stride(from: start(first), to: start(first) + clusters * 512, by: 8) {
        bytes.storeBytes(of: UInt64(i) &* 0x9e37_79b9_7f4a_7c15, toByteOffset: i, as: UInt64.self)
      }
    }
  }
  deinit { bytes.deallocate() }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    let start = Int(block) * 512
    into.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[start..<(start + 512)]))
    return true
  }
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    UnsafeMutableRawBufferPointer(rebasing: bytes[(Int(block) * 512)...]).copyMemory(from: from)
    return true
  }
  func flush() -> Bool { true }
}

for (megabytes, volume, others) in [(4, 64, 0), (64, 1024, 0), (64, 1024, 20_000)] {
  let size = megabytes << 20
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 4096)
  for i in stride(from: 0, to: size, by: 8) {
    image.storeBytes(of: UInt64(i) &* 0x9e37_79b9_7f4a_7c15, toByteOffset: i, as: UInt64.self)
  }
  let detached = [UInt8](repeating: 0x5a, count: 3373)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: size + 8192, alignment: 4096)
  let disk = BenchEsp(megabytes: volume, others: others)
  var store = EspBootSets(media: disk, scratch: scratch)!
  measure(
    "ESP boot set replace and read back \(megabytes) MiB, \(volume) MiB volume, \(others) other files",
    units: megabytes, unit: "MiB"
  ) {
    let written = detached.withUnsafeBytes {
      store.write(BootSetObjects(archive: UnsafeRawBufferPointer(image), signature: $0), slot: .b)
    }
    precondition(written)
    var read: UInt64 = 0
    precondition(store.read(slot: .b) { read = UInt64($0.archive.count); return true })
    return read
  }
  measure("ESP lost-cluster reclaim, \(volume) MiB volume, \(others) other files", units: volume, unit: "MiB") {
    UInt64(store.reclaim()!)
  }
  scratch.deallocate()
  image.deallocate()
}

// A train carried on a FAT volume (UP-036): reading it costs per byte read,
// not per size of the file read so far or of the volume.
for (megabytes, volume) in [(4, 64), (64, 1024)] {
  let disk = BenchEsp(megabytes: volume, others: 0, carriedImageMegabytes: megabytes)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  let chunk = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 16, alignment: 4096)
  measure("carried train read \(megabytes) MiB, \(volume) MiB volume", units: megabytes, unit: "MiB") {
    var source = EspTrainSource(volume: EspBootSets(media: disk, scratch: scratch)!, slot: .b)
    var offset: UInt64 = 0
    var sum: UInt64 = 0
    while let count = source.read(.delta, at: offset, into: chunk), count > 0 {
      sum &+= UInt64(chunk[count - 1])
      offset += UInt64(count)
    }
    precondition(offset == UInt64(megabytes) << 20)
    return sum
  }
  chunk.deallocate()
  scratch.deallocate()
}

// A repair's comparison of a slot's volume with the image (UP-036): per
// sector compared, at 1 MiB and 64 MiB of system image.
for sectors in [256, 16_384] {
  let disk = BenchDisk(blocks: sectors + 2)
  let other = BenchDisk(blocks: 4)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  var volumes = TrfsSlotVolumes(a: other, b: disk, scratch: scratch)!
  let image = disk.bytes
  measure("repair compare \(sectors) sectors", units: sectors, unit: "sector") {
    image.withUnsafeBytes { raw in
      var same: UInt64 = 0
      for sector in 2..<(sectors + 2) {
        if volumes.holds(
          slot: .b, sector: UInt64(sector),
          UnsafeRawBufferPointer(rebasing: raw[(sector * 4096)..<(sector * 4096 + 4096)]))
        {
          same += 1
        }
      }
      precondition(same == UInt64(sectors))
      return same
    }
  }
  scratch.deallocate()
}

// The platform authority (UP-029): the manifest check is a fixed cost, and
// authenticating a boot set costs with its bytes and nothing else.
struct BenchRoots: EnrolledSigningRoots {
  let root: [UInt8]
  func signerClass(ofRoot candidate: UnsafeRawBufferPointer) -> BootSignerClass? {
    candidate.elementsEqual(root) ? .tesseraRelease : nil
  }
}

do {
  let signer = TrainSigningIdentity(
    rootSeed: [UInt8](repeating: 1, count: 32), ed25519Seed: [UInt8](repeating: 2, count: 32),
    mldsa65Seed: [UInt8](repeating: 3, count: 32), rootName: "Bench root",
    signerName: "Bench signer", serial: [9], notBefore: 1_799_000_000, notAfter: 1_801_000_000)!
  var revocations = [UInt8](repeating: 0, count: 20)
  revocations.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  let driver = Array("drivers/nvme".utf8)
  // A train signed as the release signs one: against a change log that
  // records it (§33.6), here ten years of weekly trains.
  let released = trains(520)
  let some = SHA256.hash(UnsafeRawBufferPointer(start: nil, count: 0))
  let described = TrainManifest(
    window: released.suffix(52).withUnsafeBufferPointer { TrainWindow(history: $0)! }, slot: .b,
    kernelChanged: true, firmwareChanged: false, tarbootChanged: false, securityVersion: 3,
    bootSetSize: 1, bootSetDigest: some, bootSetSignatureSize: 1, bootSetSignatureDigest: some,
    kernelDigest: some, systemCallTable: some, baseRoot: .zero, targetRoot: some,
    deltaSize: UInt64(systemDeltaHeaderBytes),
    deltaDigest: some)!
  var manifestBytes = [UInt8](repeating: 0, count: trainManifestBytes)
  precondition(manifestBytes.withUnsafeMutableBytes { described.encode(into: $0) })
  var log = "# Changes\n\n"
  for train in released {
    log += "## \(train.year).\(train.month).\(train.week)\n\n"
    for raw in 0..<UInt8(ChangeLogHeading.count) {
      log += "**\(ChangeLogHeading(rawValue: raw)!.name):** a change of this train.\n\n"
    }
  }
  let changes = Array(log.utf8)
  var manifestSignature: [UInt8] = []
  measure("train signing against a change log of 520 trains", units: 1, unit: "train") {
    manifestSignature = signer.sign(manifest: manifestBytes, changes: changes).signature!
    return UInt64(manifestSignature.count)
  }
  let work = UnsafeMutableRawBufferPointer.allocate(
    byteCount: platformTrainAuthorityWorkBytes(signatureBytes: manifestSignature.count),
    alignment: 8)
  revocations.withUnsafeBytes { list in
    driver.withUnsafeBytes { name in
      withUnsafePointer(to: name) { names in
        let authority = PlatformTrainAuthority(
          roots: BenchRoots(root: signer.root), trust: .certified,
          revocations: RevocationWireList(list)!, now: 1_800_000_000, securityFloor: 0,
          bootDrivers: UnsafeBufferPointer(start: names, count: 1), work: work)!
        measure("platform authority: manifest signature", units: 1, unit: "manifest") {
          let ok = manifestBytes.withUnsafeBytes { manifest in
            manifestSignature.withUnsafeBytes {
              authority.manifestAuthentic(manifest, signature: $0)
            }
          }
          precondition(ok)
          return 1
        }
        for megabytes in [4, 64] {
          let configuration = Array(
            "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"B\"}".utf8)
          let archive = try! packBootSetArchive([
            BootSetMember(
              path: "kernel",
              bytes: (0..<megabytes << 20).map { UInt8(truncatingIfNeeded: $0 &* 13) }),
            BootSetMember(path: "boot.json", bytes: configuration),
            BootSetMember(path: "tessera.init", bytes: [1]),
            BootSetMember(path: "devicekit.manager", bytes: [2]),
            BootSetMember(path: "LibTessera", bytes: [3]),
            BootSetMember(path: "system.trfs.root", bytes: [UInt8](repeating: 7, count: 32)),
            BootSetMember(path: "drivers/nvme", bytes: [4]),
          ])
          let signature = signer.sign(bootSet: archive)!
          // What a kernel reads to report its own image: must not grow
          // with the boot set.
          measure("running kernel digest, \(megabytes) MiB boot set", units: 100_000, unit: "read") {
            var sum: UInt64 = 0
            archive.withUnsafeBytes { archive in
              for _ in 0..<100_000 { sum &+= kernelImageDigest(ofBootSet: archive)!.w0 }
            }
            return sum
          }
          measure("platform authority: boot set \(megabytes) MiB", units: megabytes, unit: "MiB") {
            let claims = archive.withUnsafeBytes { archive in
              signature.withUnsafeBytes {
                authority.authenticateBootSet(BootSetObjects(archive: archive, signature: $0))
              }
            }
            precondition(claims?.slot == .b)
            return claims!.securityVersion
          }
        }
      }
    }
  }
  work.deallocate()
}

// Soft reboot on the hosted machine (UP-034), from the boot set in its slot
// to the entered kernel accepting its entry: load into the kept memory,
// measure, place the kernel and compose the handoff, jump, then the
// arrival's checks. Every step is a pass over the boot set, so the cost per
// MiB must not rise with its size; the map work is fixed.
struct BenchLifecycle: SoftRebootLifecycle {
  mutating func deliverTermination(deadline: UInt64) {}
  func applicationsPending() -> Bool { false }
  mutating func waitForApplications(until deadline: UInt64) {}
  mutating func stopProcesses() {}
  mutating func resumeProcesses() -> Bool { true }
}
struct BenchDevices: SoftRebootDevices {
  mutating func quiesceDevices() -> Bool { true }
  mutating func resumeDevices() -> Bool { true }
}
struct BenchScheduler: SoftRebootThreadRelease {
  mutating func releaseStop(thread: UInt64) -> Bool { true }
}
struct BenchBootSets: BootSetStore {
  let archive: [UInt8]
  let signature: [UInt8]
  mutating func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool { false }
  mutating func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    archive.withUnsafeBytes { archive in
      signature.withUnsafeBytes { body(BootSetObjects(archive: archive, signature: $0)) }
    }
  }
}

let hostedSigner = TrainSigningIdentity(
  rootSeed: [UInt8](repeating: 14, count: 32), ed25519Seed: [UInt8](repeating: 15, count: 32),
  mldsa65Seed: [UInt8](repeating: 16, count: 32), rootName: "Bench hosted root",
  signerName: "Bench hosted signer", serial: [8], notBefore: 1_799_000_000,
  notAfter: 1_801_000_000)!
var hostedFeatures = [UInt8](repeating: 0, count: baselineCPUFeatureSetByteCount(ElfMachine.x64))
precondition(
  hostedFeatures.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(ElfMachine.x64, into: $0) }
    == hostedFeatures.count)
var hostedRevocations = [UInt8](repeating: 0, count: 20)
hostedRevocations.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
let hostedDriver = Array("drivers/nvme".utf8)
for megabytes in [2, 24] {
  let hostedTrain = TarwinBoot.TarwinTrainVersion(year: 26, month: 11, week: 1)!
  let archive = try! packBootSetArchive([
    BootSetMember(
      path: "kernel",
      bytes: signedKernelImage(
        .x64, train: hostedTrain, signer: hostedSigner, codeBytes: megabytes << 20)),
    BootSetMember(
      path: "boot.json",
      bytes: Array("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"B\"}".utf8)),
    BootSetMember(path: "tessera.init", bytes: [1]),
    BootSetMember(path: "devicekit.manager", bytes: [2]),
    BootSetMember(path: "LibTessera", bytes: [3]),
    BootSetMember(path: "system.trfs.root", bytes: [UInt8](repeating: 7, count: 32)),
    BootSetMember(path: "drivers/nvme", bytes: [4]),
  ])
  let archiveSignature = hostedSigner.sign(bootSet: archive)!
  let hostedWork = UnsafeMutableRawBufferPointer.allocate(
    byteCount: platformTrainAuthorityWorkBytes(signatureBytes: archiveSignature.count + 4096),
    alignment: 8)
  defer { hostedWork.deallocate() }
  let digest = archive.withUnsafeBytes { SHA256.hash($0) }
  let base: UInt64 = 0x10_0000
  let reserved = PhysicalExtent(base: 0x40_0000, length: 0x3c0_0000)
  var oldMap = [UInt8](repeating: 0, count: 5 * 32)
  for (i, entry) in [
    (UInt64(0), UInt64(0x10_0000), UInt32(1)), (0x10_0000, 0x10_0000, 1), (0x20_0000, 0x2000, 8),
    (0x20_2000, 0xe000, 7), (0x21_0000, 0x3df_0000, 0),
  ].enumerated() {
    oldMap.withUnsafeMutableBytes {
      $0.storeBytes(of: entry.0.littleEndian, toByteOffset: i * 32, as: UInt64.self)
      $0.storeBytes(of: entry.1.littleEndian, toByteOffset: i * 32 + 8, as: UInt64.self)
      $0.storeBytes(of: entry.2.littleEndian, toByteOffset: i * 32 + 16, as: UInt32.self)
    }
  }
  var carried = emptyBootInfo()
  carried.year = 26
  carried.month = 11
  carried.week = 1
  carried.rsdp = 0xe_0000
  carried.mapAddress = 0x20_1000
  carried.mapCount = 5
  carried.logAddress = 0x1f_0000
  carried.logSize = UInt64(logHeader.count)
  let producer = [TarwinTrainVersion(year: 26, month: 11, week: 1)!]
  measure("hosted soft reboot, \(megabytes) MiB boot set", units: megabytes, unit: "MiB") {
    let domain = HostedResetDomain(reservedBytes: 0x3f0_0000)!
    let memory = HostedPhysicalMemory(domain: domain, base: base)!
    memory.bytes(PhysicalExtent(base: 0x20_1000, length: UInt64(oldMap.count)))!.copyBytes(from: oldMap)
    memory.bytes(PhysicalExtent(base: 0x1f_0000, length: UInt64(logHeader.count)))!
      .copyBytes(from: logHeader)
    let machine = HostedMachine(cpuCount: 1, counter: .manual(start: 1), resetDomain: domain)!
    var pcr = InlineArray<32, UInt8>(repeating: 0)
    let entered = machine.run(cpu: 0) { () -> Bool in
     hostedFeatures.withUnsafeBytes { features in
      hostedRevocations.withUnsafeBytes { list in
       hostedDriver.withUnsafeBytes { name in
        withUnsafePointer(to: name) { names in
      let authority = PlatformTrainAuthority(
        roots: BenchRoots(root: hostedSigner.root), trust: .certified,
        revocations: RevocationWireList(list)!, now: 1_800_000_000, securityFloor: 0,
        bootDrivers: UnsafeBufferPointer(start: names, count: 1), work: hostedWork)!
      var platform = HostedSoftRebootPlatform(
        machine: machine, memory: memory, reserved: reserved, carried: carried,
        ownImage: PhysicalExtent(base: 0x10_0000, length: 0x8_0000), pageSize: 4096,
        bootSetSize: UInt64(archive.count), logCapacity: 4096,
        processor: SoftRebootProcessor(
          machine: ElfMachine.x64, trustedFeatures: features, baselineSupported: true,
          processVScale: bootVectorScale(machine: ElfMachine.x64)),
        port: BenchTpm(),
        initialSystemPCR: .init(repeating: 0), initialSoftRebootPCR: .init(repeating: 0),
        lifecycle: BenchLifecycle(), devices: BenchDevices(),
        store: BenchBootSets(archive: archive, signature: archiveSignature))!
      let started = platform.now()
      guard let loaded = platform.loadBootSet(slot: .b),
        platform.admitKernelImage(
          bootSet: loaded, train: hostedTrain,
          signed: { authority.kernelImageSigned(kernel: $0, bootSet: loaded) }),
        platform.extendPCR12(bootSet: loaded.archive, digest: digest)
      else { return false }
      platform.maskInterrupts()
      guard platform.parkSecondaryCPUs(),
        let handoff = platform.prepareHandoff(bootSet: loaded.archive, options: 0),
        let info = softRebootBootInfo(
          carried: carried, producer: producer[0], slot: .b, bootSetSize: UInt64(archive.count),
          handoff: handoff, debugImage: false)
      else { return false }
      for offset in 0..<4096 { handoff.block[offset] = bootInfoByte(info, offset: UInt64(offset)) }
      platform.enterKernel(blockAddress: handoff.blockAddress, quiesceStarted: started)
      for i in 0..<32 { pcr[i] = platform.measurements.port.pcr[i] }
      return platform.refusal == nil
        }
       }
      }
     }
    }
    precondition(entered == true)
    let result = producer.withUnsafeBufferPointer {
      acceptHostedSoftReboot(
        memory: memory, machine: ElfMachine.x64, currentTrain: producer[0], trainHistory: $0, softRebootPCR: pcr,
        initialPCR: .init(repeating: 0))
    }
    guard case .accepted(let arrival) = result else { preconditionFailure("\(result)") }
    return arrival.kernel.length
  }
}

// §29.3 step 3's device quiesce (UP-041): the power plane built from the
// registry, the stop order, and one request and reply for each device, with
// a manager that answers at once. The cost per device must not rise with
// how many devices the registry holds.
struct BenchTeardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { true }
}
struct BenchManager: DeviceManagerLink {
  var clock: UInt64 = 1
  var pending: DeviceSleepReply?
  mutating func bootNow() -> UInt64 { clock }
  mutating func post(_ request: DeviceSleepRequest) -> Bool {
    pending = DeviceSleepReply(id: request.id, status: .done)
    return true
  }
  mutating func nextReply(until deadline: UInt64) -> DeviceSleepReply? {
    clock += 1
    return pending.take()
  }
  mutating func unanswered(_ request: DeviceSleepRequest) {}
}

struct BenchSwitchSlots: ProtectedSlotStore {
  var configuration = ProtectedSlotConfiguration(
    active: BootSlot.b.rawValue, a: SlotState(tries: 3, confirmed: true),
    b: SlotState(tries: 3, confirmed: false))
  mutating func read() -> ProtectedSlotConfiguration? { configuration }
  mutating func write(_ next: ProtectedSlotConfiguration) -> Bool {
    configuration = next
    return true
  }
}
// A restart through firmware asks nothing of the authority: `tarboot`
// verifies what it boots.
struct BenchSwitchAuthority: SoftRebootAuthority {
  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool { false }
  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? { nil }
  func securityFloor() -> UInt64 { 0 }
  func kernelImageSigned(kernel: UnsafeRawBufferPointer, bootSet: BootSetObjects) -> Bool { false }
}

for count in [256, 4096] {
  // Buses of sixteen: device n hangs below device n / 16.
  let hardware = (1...count).map { n -> HardwareDevice in
    HardwareDevice(
      location: .pci(segment: 0, requester: UInt16(n)),
      parent: n >= 16 ? .pci(segment: 0, requester: UInt16(n / 16)) : nil,
      stable: StableDeviceID(high: 7, low: UInt64(n)), identity: UInt64(n), deviceClass: 0,
      group: UInt64(n),
      mmio: [MmioAperture(range: DeviceRange(base: UInt64(n) << 12, length: 4096), frameBuffer: false)],
      wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: false)
  }
  let registry = UnsafeMutablePointer<HardwareRegistry>.allocate(capacity: 1)
  registry.initialize(to: HardwareRegistry(limit: count)!)
  var teardown = BenchTeardown()
  precondition(registry.pointee.stage(hardware, reason: .orderly) && registry.pointee.commit(&teardown))
  let memory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: SoftRebootQuiesceStorage.bytes(devices: count, dependencies: 0)!, alignment: 8)
  measure("soft reboot device quiesce, \(count) devices", units: count, unit: "device") {
    var devices = SoftRebootDeviceKit(
      registry: registry, extra: UnsafeBufferPointer(start: nil, count: 0),
      storage: SoftRebootQuiesceStorage(devices: count, dependencies: 0, memory: memory)!,
      budget: DeviceSleepBudget(suspend: 1 << 40, resume: 1 << 40)!, link: BenchManager())!
    precondition(devices.quiesceDevices() && devices.devicesDown == count)
    return UInt64(devices.devicesDown)
  }
  // UP-048: the devices stop and, the jump not being made, run again.
  var stopped = SoftRebootDeviceKit(
    registry: registry, extra: UnsafeBufferPointer(start: nil, count: 0),
    storage: SoftRebootQuiesceStorage(devices: count, dependencies: 0, memory: memory)!,
    budget: DeviceSleepBudget(suspend: 1 << 40, resume: 1 << 40)!, link: BenchManager())!
  measure(
    "soft reboot device quiesce undone, \(count) devices", units: count, unit: "device"
  ) {
    precondition(stopped.quiesceDevices() && stopped.devicesDown == count)
    precondition(stopped.resumeDevices() && stopped.devicesDown == 0)
    return UInt64(count)
  }
  // UP-050: the switch to a train that updates firmware, on the hosted
  // machine: applications are told, every device stops in order, every
  // process stops and the machine resets. One request and reply for each
  // device, so the cost per device must not rise with their number.
  let switchWindow = trains(2)
  let switchDigest = SHA256.hash(UnsafeRawBufferPointer(memory))
  let switchManifest = TrainManifest(
    window: switchWindow.withUnsafeBufferPointer { TrainWindow(history: $0)! }, slot: .b,
    kernelChanged: true, firmwareChanged: true, tarbootChanged: false, securityVersion: 1,
    bootSetSize: 4096, bootSetDigest: switchDigest, bootSetSignatureSize: 64,
    bootSetSignatureDigest: switchDigest, kernelDigest: switchDigest,
    systemCallTable: switchDigest, baseRoot: .zero, targetRoot: switchDigest, deltaSize: 4096,
    deltaDigest: switchDigest)!
  let switchRunning = RunningSystem(
    train: switchWindow[0], slot: .a, kernelDigest: .zero, systemCallTable: .zero,
    softRebootAvailable: true)
  var switchMap = [UInt8](repeating: 0, count: 5 * 32)
  for (i, entry) in [
    (UInt64(0), UInt64(0x10_0000), UInt32(1)), (0x10_0000, 0x10_0000, 1), (0x20_0000, 0x2000, 8),
    (0x20_2000, 0xe000, 7), (0x21_0000, 0x3df_0000, 0),
  ].enumerated() {
    switchMap.withUnsafeMutableBytes {
      $0.storeBytes(of: entry.0.littleEndian, toByteOffset: i * 32, as: UInt64.self)
      $0.storeBytes(of: entry.1.littleEndian, toByteOffset: i * 32 + 8, as: UInt64.self)
      $0.storeBytes(of: entry.2.littleEndian, toByteOffset: i * 32 + 16, as: UInt32.self)
    }
  }
  var switchCarried = emptyBootInfo()
  switchCarried.year = 26
  switchCarried.month = 11
  switchCarried.week = 1
  switchCarried.rsdp = 0xe_0000
  switchCarried.mapAddress = 0x20_1000
  switchCarried.mapCount = 5
  switchCarried.logAddress = 0x1f_0000
  switchCarried.logSize = UInt64(logHeader.count)
  measure(
    "switch to a train through firmware, \(count) devices", units: count, unit: "device"
  ) {
    let domain = HostedResetDomain(reservedBytes: 0x3f0_0000)!
    let physical = HostedPhysicalMemory(domain: domain, base: 0x10_0000)!
    physical.bytes(PhysicalExtent(base: 0x20_1000, length: UInt64(switchMap.count)))!
      .copyBytes(from: switchMap)
    physical.bytes(PhysicalExtent(base: 0x1f_0000, length: UInt64(logHeader.count)))!
      .copyBytes(from: logHeader)
    let machine = HostedMachine(cpuCount: 1, counter: .manual(start: 1), resetDomain: domain)!
    let outcome = machine.run(cpu: 0) { () -> TrainSwitch in
      hostedFeatures.withUnsafeBytes { features in
        var platform = HostedSoftRebootPlatform(
          machine: machine, memory: physical,
          reserved: PhysicalExtent(base: 0x40_0000, length: 0x3c0_0000), carried: switchCarried,
          ownImage: PhysicalExtent(base: 0x10_0000, length: 0x8_0000), pageSize: 4096,
          bootSetSize: 4096, logCapacity: 4096,
          processor: SoftRebootProcessor(
            machine: ElfMachine.x64, trustedFeatures: features, baselineSupported: true,
            processVScale: bootVectorScale(machine: ElfMachine.x64)),
          port: BenchTpm(),
          initialSystemPCR: .init(repeating: 0), initialSoftRebootPCR: .init(repeating: 0),
          lifecycle: BenchLifecycle(),
          devices: SoftRebootDeviceKit(
            registry: registry, extra: UnsafeBufferPointer(start: nil, count: 0),
            storage: SoftRebootQuiesceStorage(devices: count, dependencies: 0, memory: memory)!,
            budget: DeviceSleepBudget(suspend: 1 << 40, resume: 1 << 40)!, link: BenchManager())!,
          store: BenchBootSets(archive: [], signature: []))!
        var slots = BenchSwitchSlots()
        return switchToInstalledTrain(
          .installed(slot: .b, path: updatePath(manifest: switchManifest, running: switchRunning)),
          manifest: switchManifest, running: switchRunning, carried: switchCarried,
          terminationBudget: 1_000_000, authority: BenchSwitchAuthority(), slots: &slots,
          platform: &platform)
      }
    }
    precondition(outcome == .restarting(.train) && domain.takeResetIndication() != nil)
    _ = machine.powerOff()
    return UInt64(count)
  }
  memory.deallocate()
  registry.deinitialize(count: 1)
  registry.deallocate()
}

// §33.3 (UP-042): a train checked against the required drivers the DeviceKit
// manager reports, none of which blocks it, so every driver is examined. The
// cost per driver must not depend on how many drivers the system requires.
for count in [256, 65536] {
  let train = TarwinTrainVersion(year: 27, month: 6, week: 1)!
  var report: [RequiredDriverAPI] = []
  report.reserveCapacity(count)
  for index in 0..<count {
    let version = TarwinDeviceKit.DriverAPIVersion(
      year: index % 2 == 0 ? 26 : 27, month: index % 2 == 0 ? 12 : UInt16(1 + index % 6))!
    report.append(RequiredDriverAPI(package: "com.maker.p\(index)", driver: "d", version: version))
  }
  let inventory = DeviceKitRequiredDrivers(report)
  measure("required drivers checked for a train, \(count) drivers", units: count, unit: "driver") {
    precondition(driverBlocking(train: train, inventory: inventory) == nil)
    return UInt64(inventory.requiredDriverCount)
  }
  measure("required drivers, the manager's decision, \(count) drivers", units: count, unit: "driver") {
    precondition(inventory.admission(of: train) == .allow)
    return UInt64(inventory.requiredDriverCount)
  }
}

// §29.3 step 3's stop of every process (UP-044): one mark on the root job.
// The cost of a stop must not depend on how many jobs and threads there
// are beyond the job index's depth. A resume, which only a soft reboot that
// failed after the stop makes, visits each job once; its figure includes
// stopping each job's thread at its return to user space, a lookup by
// thread each, so it too rises only with the indexes' depth.
for count in [1_000, 200_000] {
  let jobSlots = UnsafeMutableBufferPointer<JobSlot>.allocate(capacity: count + 1)
  let threadSlots = UnsafeMutableBufferPointer<JobFreezeSlot>.allocate(capacity: count)
  jobSlots.initialize(repeating: JobSlot())
  threadSlots.initialize(repeating: JobFreezeSlot())
  let jobs = UnsafeMutablePointer<JobTable>.allocate(capacity: 1)
  let threads = UnsafeMutablePointer<JobFreezeController>.allocate(capacity: 1)
  jobs.initialize(to: JobTable(storage: jobSlots))
  threads.initialize(to: JobFreezeController(storage: threadSlots))
  let policy = JobPolicy(
    memoryLimit: 1 << 40, jetsamBand: 3, qosCeiling: 5, cpuLimitPpb: 1_000_000_000,
    cpuWindowNS: 1_000, ioCeiling: 5, maximumProcesses: 1 << 20, maximumThreadsPerProcess: 64,
    maximumHandlesPerProcess: 64, entitlementCeiling: .max, killOnClose: false,
    realtimeLimitPpb: .max)!
  precondition(jobs.pointee.createRoot(id: 1, policy: policy))
  for index in 0..<count {
    // A tree sixteen jobs wide at each level, one thread in each job.
    let job = UInt64(index + 2)
    precondition(jobs.pointee.createJob(parent: UInt64(index / 16 + 1), id: job, policy: policy))
    precondition(threads.pointee.addThread(job << 8, to: job, in: jobs.pointee))
  }
  let stops = 100_000
  measure("processes stopped for soft reboot, \(count) jobs", units: stops, unit: "stop") {
    var stopped: UInt64 = 0
    for _ in 0..<stops {
      var stop = SoftRebootJobStop(
      jobs: jobs, threads: threads, root: 1, scheduler: BenchScheduler())!
      stop.stopProcesses()
      stopped += stop.stopped ? 1 : 0
      jobs.pointee.thaw(1)
    }
    precondition(stopped == UInt64(stops))
    return stopped
  }
  measure("processes resumed after a failed soft reboot, \(count) jobs", units: count, unit: "job") {
    var stop = SoftRebootJobStop(
      jobs: jobs, threads: threads, root: 1, scheduler: BenchScheduler())!
    stop.stopProcesses()
    for index in 0..<count {
      let thread = UInt64(index + 2) << 8
      precondition(threads.pointee.enterKernel(thread, in: jobs.pointee))
      precondition(threads.pointee.returnToUser(thread, in: jobs.pointee) == .stoppedByFreeze)
    }
    guard case .running(let released) = stop.resume() else {
      preconditionFailure()
    }
    precondition(released == count)
    return UInt64(released)
  }
  threads.deinitialize(count: 1)
  jobs.deinitialize(count: 1)
  threads.deallocate()
  jobs.deallocate()
  jobSlots.deallocate()
  threadSlots.deallocate()
}

// §29.2 (UP-046): the mounted system snapshots over real TRFS volumes.
// Mounting an installed snapshot beside the running one and unmounting it
// again reads the volume's anchors and its head, so the cost of a mount
// must not depend on how many files the image holds; finding the mounted
// snapshot a process reads from must not depend on how many are mounted.
// The measurement answers at once (PCR 12's figure above is the TPM path).
extension BenchDisk: TrfsMedia {}
struct BenchRootMeasure: SystemRootMeasurement {
  mutating func measureSystemRoot(expected: Digest256, observed: Digest256) -> Bool {
    expected == observed
  }
}
struct BenchServices: SystemServiceManager {
  mutating func restartServices(
    _ snapshots: inout LiveSnapshots, retired: inout RetiredSnapshots
  ) -> Bool { true }
}
typealias BenchImages = LiveSystemImages<BenchDisk, BenchRootMeasure, BenchServices>
let imageStorage = UnsafeMutableRawBufferPointer.allocate(
  byteCount: BenchImages.storageBytes, alignment: 4096)
/// A volume whose image holds `files` files, and its root.
func imageVolume(
  files: Int, blocks: Int, scratch: UnsafeMutableRawBufferPointer
) -> (BenchDisk, Digest256) {
  let disk = BenchDisk(blocks: blocks)
  var volume = TrfsVolume(media: disk, scratch: scratch)!
  precondition(volume.mount())
  let content = [UInt8](repeating: 0x5a, count: 4096)
  for index in 0..<files {
    let file = volume.create(1, name: Array("file-\(index)".utf8), kind: .file)!
    precondition(content.withUnsafeBytes { volume.writePage(file, index: 0, bytes: $0) })
  }
  var raw = [UInt8](repeating: 0, count: 32)
  precondition(raw.withUnsafeMutableBytes { volume.snapshot!.digest.encode(into: $0) })
  return (disk, raw.withUnsafeBytes { Digest256($0, at: 0) })
}
for files in [32, 1024] {
  let (disk, root) = imageVolume(files: files, blocks: files * 64 + 64, scratch: page)
  let empty = BenchDisk(blocks: 16)
  var images = BenchImages(
    a: empty, b: disk, storage: imageStorage, measurements: BenchRootMeasure(),
    services: BenchServices())!
  measure("live snapshot mount and unmount, image of \(files) files", units: 2_000, unit: "mount") {
    var done: UInt64 = 0
    for _ in 0..<2_000 where images.mountMeasured(root) == .mounted {
      images.retireSnapshot(root)
      done &+= 1
    }
    precondition(done == 2_000)
    return done
  }
}
for mounted in [1, 16] {
  // Each snapshot extends the one before it on the same volume, as trains
  // activated one after another without a reboot do.
  let disk = BenchDisk(blocks: 4096)
  var images = BenchImages(
    a: BenchDisk(blocks: 16), b: disk, storage: imageStorage, measurements: BenchRootMeasure(),
    services: BenchServices())!
  var newest = Digest256.zero
  for index in 0..<mounted {
    var volume = TrfsVolume(media: disk, scratch: page)!
    precondition(volume.mount())
    precondition(volume.create(1, name: Array("train-\(index)".utf8), kind: .file) != nil)
    var raw = [UInt8](repeating: 0, count: 32)
    precondition(raw.withUnsafeMutableBytes { volume.snapshot!.digest.encode(into: $0) })
    newest = raw.withUnsafeBytes { Digest256($0, at: 0) }
    precondition(images.mountMeasured(newest) == .mounted)
  }
  precondition(images.mountedCount == mounted)
  measure("mounted snapshot found, \(mounted) mounted", units: 2_000_000, unit: "lookup") {
    var found: UInt64 = 0
    for _ in 0..<2_000_000 {
      found &+= images.withSnapshot(newest) { $0.snapshot == nil ? 0 : 1 } ?? 0
    }
    precondition(found == 2_000_000)
    return found
  }
}

for mounted in [1, 16] {
  // Mounting a train whose snapshot replaces the unused current one of a
  // full table transiently needs one slot beyond the snapshots already
  // held. Measure that worst case against the first mount; both bounds are
  // fixed, so per-mount cost must not grow unboundedly.
  let disk = BenchDisk(blocks: 4096)
  var images = BenchImages(
    a: BenchDisk(blocks: 16), b: disk, storage: imageStorage, measurements: BenchRootMeasure(),
    services: BenchServices())!
  for index in 0..<mounted {
    var volume = TrfsVolume(media: disk, scratch: page)!
    precondition(volume.mount())
    precondition(volume.create(1, name: Array("held-\(index)".utf8), kind: .file) != nil)
    var raw = [UInt8](repeating: 0, count: 32)
    precondition(raw.withUnsafeMutableBytes { volume.snapshot!.digest.encode(into: $0) })
    let root = raw.withUnsafeBytes { Digest256($0, at: 0) }
    precondition(images.mountMeasured(root) == .mounted)
  }
  var volume = TrfsVolume(media: disk, scratch: page)!
  precondition(volume.mount())
  precondition(volume.create(1, name: Array("replacement".utf8), kind: .file) != nil)
  var raw = [UInt8](repeating: 0, count: 32)
  precondition(raw.withUnsafeMutableBytes { volume.snapshot!.digest.encode(into: $0) })
  let replacement = raw.withUnsafeBytes { Digest256($0, at: 0) }
  precondition(images.mountedCount == mounted)
  measure(
    "live snapshot mount and unmount beside \(mounted) mounted", units: 2_000, unit: "mount"
  ) {
    var done: UInt64 = 0
    for _ in 0..<2_000 where images.mountMeasured(replacement) == .mounted {
      images.retireSnapshot(replacement)
      done &+= 1
    }
    precondition(done == 2_000)
    return done
  }
}

// §29.3 steps 2 and 3: the next kernel's image admitted and installed. Both
// read every byte of the image once (the signature's digest, the segments'
// copy), so the cost per byte must not rise with the image.
private final class BenchMachine: SoftRebootPhysicalMemory {
  let base: UInt64 = 0x8000_0000
  let storage: UnsafeMutableRawBufferPointer
  init(bytes: Int) {
    storage = .allocate(byteCount: bytes, alignment: 1 << 21)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
  }
  deinit { storage.deallocate() }
  func bytes(_ range: PhysicalExtent) -> UnsafeMutableRawBufferPointer? {
    guard PhysicalExtent(base: base, length: UInt64(storage.count)).contains(range) else {
      return nil
    }
    let start = Int(range.base - base)
    return UnsafeMutableRawBufferPointer(rebasing: storage[start..<(start + Int(range.length))])
  }
}
do {
  let signer = TrainSigningIdentity(
    rootSeed: [UInt8](repeating: 4, count: 32), ed25519Seed: [UInt8](repeating: 5, count: 32),
    mldsa65Seed: [UInt8](repeating: 6, count: 32), rootName: "Bench kernel root",
    signerName: "Bench kernel signer", serial: [7], notBefore: 1_799_000_000,
    notAfter: 1_801_000_000)!
  var revocations = [UInt8](repeating: 0, count: 20)
  revocations.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  let driver = Array("drivers/nvme".utf8)
  let train = TarwinBoot.TarwinTrainVersion(year: 26, month: 11, week: 2)!
  var features = [UInt8](repeating: 0, count: baselineCPUFeatureSetByteCount(ElfMachine.x64))
  precondition(
    features.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(ElfMachine.x64, into: $0) }
      == features.count)
  for codeBytes in [1 << 20, 16 << 20] {
    let kernel = signedKernelImage(.x64, train: train, signer: signer, codeBytes: codeBytes)
    let configuration = "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"B\"}"
    let archive = try! packBootSetArchive([
      BootSetMember(path: "kernel", bytes: kernel),
      BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
      BootSetMember(path: "tessera.init", bytes: [1]),
      BootSetMember(path: "devicekit.manager", bytes: [2]),
      BootSetMember(path: "LibTessera", bytes: [3]),
      BootSetMember(path: "system.trfs.root", bytes: [UInt8](repeating: 9, count: 32)),
      BootSetMember(path: "drivers/nvme", bytes: [4]),
    ])
    let signature = signer.sign(bootSet: archive)!
    let machine = BenchMachine(bytes: (3 * archive.count + (8 << 20)) & ~0xfffff)
    let layout = SoftRebootLayout(
      reserved: PhysicalExtent(base: machine.base, length: UInt64(machine.storage.count)),
      bootSetSize: UInt64(archive.count), mapEntries: 16, pageSize: 4096)!
    machine.bytes(layout.bootSet)!.copyBytes(from: archive)
    let bootSet = UnsafeRawBufferPointer(machine.bytes(layout.bootSet)!)
    let work = UnsafeMutableRawBufferPointer.allocate(
      byteCount: platformTrainAuthorityWorkBytes(signatureBytes: signature.count + 4096),
      alignment: 8)
    defer { work.deallocate() }
    let megabytes = codeBytes >> 20
    revocations.withUnsafeBytes { list in
      driver.withUnsafeBytes { name in
        withUnsafePointer(to: name) { names in
          signature.withUnsafeBytes { signature in
            features.withUnsafeBytes { features in
              let authority = PlatformTrainAuthority(
                roots: BenchRoots(root: signer.root), trust: .certified,
                revocations: RevocationWireList(list)!, now: 1_800_000_000, securityFloor: 0,
                bootDrivers: UnsafeBufferPointer(start: names, count: 1), work: work)!
              let objects = BootSetObjects(archive: bootSet, signature: signature)
              let processor = SoftRebootProcessor(
                machine: ElfMachine.x64, trustedFeatures: features, baselineSupported: true,
                processVScale: bootVectorScale(machine: ElfMachine.x64))
              var admitted: AdmittedSoftRebootKernel? = nil
              measure(
                "soft reboot kernel admitted, \(megabytes) MiB of code", units: kernel.count,
                unit: "byte"
              ) {
                let admission = admitSoftRebootKernel(
                  bootSet: bootSet, train: train, processor: processor
                ) { authority.kernelImageAdmitted(kernel: $0, notes: $1, bootSet: objects) }
                guard case .admitted(let kernel) = admission else { preconditionFailure() }
                admitted = kernel
                return kernel.bytes
              }
              var placed: PlacedSoftRebootKernel? = nil
              measure(
                "soft reboot kernel installed, \(megabytes) MiB of code", units: kernel.count,
                unit: "byte"
              ) {
                placed = placeSoftRebootKernel(
                  admitted!, bootSet: bootSet, layout: layout, memory: machine,
                  physicalWord: 0x1234_5678, virtualWord: 0x9abc_def0)
                return placed!.entry
              }
              measure(
                "entered kernel holds its code to the boot set, \(megabytes) MiB",
                units: kernel.count, unit: "byte"
              ) {
                installedKernelCodeMatches(
                  bootSet: bootSet, machine: ElfMachine.x64, physical: placed!.physical.base,
                  memory: machine)!.length
              }
            }
          }
        }
      }
    }
  }
}

// Publishing a train (UP-052): both boot sets signed and held to what a
// device verifies, the whole image and the delta from the previous train's
// volume streamed out, four manifests signed. The signatures are a fixed
// cost, measured by the publication of a small image; the rest is one pass
// over the base and over each edition's sectors, so the cost per sector
// published must not rise with the image.
struct BenchPublication: TrainPublishSink {
  var bytes: UInt64 = 0
  mutating func begin(_ path: String) -> Bool { true }
  mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    self.bytes &+= UInt64(bytes.count)
    return true
  }
  mutating func end() -> Bool { true }
  mutating func abandon() {}
  mutating func alias(_ path: String, of existing: String) -> Bool { true }
  mutating func withdrawTrain() -> Bool { true }
}

// Withdrawing the publication a directory already holds. An edition cannot
// be deleted without existing, so this upper bound includes making one file
// in each edition directory; the point is that the cost stays proportional
// to the edition directories the publication directory holds.
for editions in [16, 256] {
  measure(
    "train publication withdraw, \(editions) editions", units: editions, unit: "edition"
  ) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-update-bench-withdraw-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for index in 0..<editions {
      let edition = root.appendingPathComponent(
        String(format: "FROM-%064x", index), isDirectory: true)
      try! FileManager.default.createDirectory(at: edition, withIntermediateDirectories: true)
      try! Data([UInt8](repeating: 0, count: 224)).write(
        to: edition.appendingPathComponent("TRAIN-A.MAN"))
    }
    try! Data([UInt8](repeating: 0, count: 224)).write(
      to: root.appendingPathComponent("TRAIN-A.MAN"))
    try! Data([UInt8](repeating: 0, count: 224)).write(
      to: root.appendingPathComponent("TRAIN-B.MAN"))
    var directory = TrainDirectory(path: root.path)
    precondition(directory.withdrawTrain())
    precondition((try! FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty)
    return UInt64(editions)
  }
}
do {
  let signer = TrainSigningIdentity(
    rootSeed: [UInt8](repeating: 1, count: 32), ed25519Seed: [UInt8](repeating: 2, count: 32),
    mldsa65Seed: [UInt8](repeating: 3, count: 32), rootName: "Bench root",
    signerName: "Bench signer", serial: [9], notBefore: 1_799_000_000, notAfter: 1_801_000_000)!
  let released = trains(52)
  var log = "# Changes\n\n"
  for train in released {
    log += "## \(train.year).\(train.month).\(train.week)\n\n"
    for raw in 0..<UInt8(ChangeLogHeading.count) {
      log += "**\(ChangeLogHeading(rawValue: raw)!.name):** a change of this train.\n\n"
    }
  }
  let kernel = signedKernelImage(.x64, train: released.last!, signer: signer)
  let some = SHA256.hash(UnsafeRawBufferPointer(start: nil, count: 0))
  for files in [1, 64, 512] {
    // The previous train's volume holds half the files; the release's
    // volume is that one with the other half appended.
    let base = BenchDisk(blocks: files * 128 + 64)
    let target = BenchDisk(blocks: files * 128 + 64)
    var root = Digest256.zero
    var previousRoot = Digest256.zero
    do {
      var volume = TrfsVolume(media: target, scratch: page)!
      precondition(volume.mount())
      let content = [UInt8](repeating: 0x5a, count: 4096)
      for index in 0..<(files * 2) {
        if index == files {
          base.bytes = target.bytes
          var raw = [UInt8](repeating: 0, count: 32)
          precondition(raw.withUnsafeMutableBytes { volume.snapshot!.digest.encode(into: $0) })
          previousRoot = raw.withUnsafeBytes { Digest256($0, at: 0) }
        }
        let file = volume.create(1, name: Array("file-\(index)".utf8), kind: .file)!
        precondition(content.withUnsafeBytes { volume.writePage(file, index: 0, bytes: $0) })
      }
      var raw = [UInt8](repeating: 0, count: 32)
      precondition(raw.withUnsafeMutableBytes { volume.snapshot!.digest.encode(into: $0) })
      root = raw.withUnsafeBytes { Digest256($0, at: 0) }
    }
    var rootBytes = [UInt8](repeating: 0, count: 32)
    rootBytes.withUnsafeMutableBytes { root.write(into: $0, at: 0) }
    func bootSet(_ slot: String) -> [UInt8] {
      try! packBootSetArchive([
        BootSetMember(path: "kernel", bytes: kernel),
        BootSetMember(
          path: "boot.json",
          bytes: Array(
            "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"\(slot)\"}".utf8)),
        BootSetMember(path: "tessera.init", bytes: [1]),
        BootSetMember(path: "devicekit.manager", bytes: [2]),
        BootSetMember(path: "LibTessera", bytes: [3]),
        BootSetMember(path: "system.trfs.root", bytes: rootBytes),
        BootSetMember(path: "drivers/nvme", bytes: [4]),
      ])
    }
    let before = TrainManifest(
      window: released.dropLast().withUnsafeBufferPointer { TrainWindow(history: $0)! }, slot: .a,
      kernelChanged: true, firmwareChanged: false, tarbootChanged: false, securityVersion: 3,
      bootSetSize: 1, bootSetDigest: some, bootSetSignatureSize: 1, bootSetSignatureDigest: some,
      kernelDigest: some, systemCallTable: some, baseRoot: .zero, targetRoot: previousRoot,
      deltaSize: UInt64(systemDeltaHeaderBytes), deltaDigest: some)!
    var previous = [UInt8](repeating: 0, count: trainManifestBytes)
    precondition(previous.withUnsafeMutableBytes { before.encode(into: $0) })
    guard case .signed(let previousSignature) = signer.sign(
      manifest: previous, changes: Array(log.utf8))
    else { preconditionFailure() }
    let release = TrainRelease(
      train: released.last!, changes: Array(log.utf8), bootSetA: bootSet("A"),
      bootSetB: bootSet("B"), systemCallTable: some, previousManifest: previous,
      previousManifestSignature: previousSignature,
      signerClass: .tesseraRelease, bootDrivers: ["drivers/nvme"], instant: 1_800_000_000)
    var sectors = 0
    var publication = BenchPublication()
    guard
      case .published(let train) = publishTrain(
        release, system: target, bases: [base], signer: signer, into: &publication)
    else { preconditionFailure() }
    sectors = Int((train.wholeImageBytes + train.deltaBytes) / UInt64(systemSectorBytes))
    measure(
      "train publication, whole image and one delta, image of \(files * 2) files",
      units: sectors, unit: "sector published"
    ) {
      var publication = BenchPublication()
      guard
        case .published = publishTrain(
          release, system: target, bases: [base], signer: signer, into: &publication)
      else { preconditionFailure() }
      return publication.bytes
    }
  }
}

// The writable volume image file behind direct FAT publication (UP-068):
// exact positional writes and reads at two operation sizes. The file is
// synchronized once after each measured batch; the point is the adapter's
// positioning and copying cost, not the host disk's durability flush.
do {
  for byteCount in [64, 16_384] {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-update-bench-volume-\(UUID().uuidString)")
    precondition(FileManager.default.createFile(
      atPath: path.path, contents: Data([UInt8](repeating: 0, count: byteCount * 16))))
    defer { try? FileManager.default.removeItem(at: path) }
    let medium = MutableVolumeImageFile(path: path.path)!
    let outgoing = [UInt8](repeating: 0x62, count: byteCount)
    let operations = 200
    measure(
      "mutable volume image write and read, \(byteCount)-byte operations",
      units: operations * 2, unit: "medium operation"
    ) {
      var total: UInt64 = 0
      for i in 0..<operations {
        let offset = UInt64((i & 15) * byteCount)
        precondition(medium.write(at: offset, bytes: outgoing))
        guard let incoming = medium.read(at: offset, count: byteCount), incoming.count == byteCount
        else { preconditionFailure() }
        total &+= UInt64(incoming[0])
      }
      precondition(medium.flush())
      return total
    }
  }
}

// The endpoint train connection (§29.1 over LibTessera.md section 15): the
// adapter's cost per asynchronous endpoint operation and per open/close. The
// gate completes synchronously so the measurement is the connection's own
// call, buffer-list and completion handling, not a network or a scheduler.
final class BenchEndpointGate: NativeGate {
  let isa: CallISA = .x64
  private var nextHandle: UInt64 = 100
  private var completions: [Completion] = []
  private var sink: UInt64 = 0

  private func complete(key: UInt64, result0: UInt64 = 0) {
    var completion = Completion(key: key)
    completion.result0 = result0
    completion.words.3 = UInt64(CompletionKind.net.rawValue).littleEndian
    completions.append(completion)
  }

  private func buffer(_ word: UInt64) -> Buffer? {
    guard let pointer = UnsafePointer<Buffer>(bitPattern: UInt(word)) else { return nil }
    return pointer.pointee
  }

  func enter(number: UInt64, registers r: CallRegisters) -> CallResult {
    switch number {
    case TarwinSyscall.TarwinCall.portCreate, TarwinSyscall.TarwinCall.endpointCreate:
      nextHandle += 1
      return CallResult(first: nextHandle)
    case TarwinSyscall.TarwinCall.endpointConnect:
      complete(key: r.a3)
      return CallResult()
    case TarwinSyscall.TarwinCall.endpointSend:
      guard let first = buffer(r.a1), first.length != 0,
        let bytes = UnsafeRawPointer(bitPattern: UInt(first.address))
      else { return CallResult(status: TesseraError(.invalidArgument).status) }
      sink = bytes.load(as: UInt8.self) == 0 ? sink &+ 1 : sink
      complete(key: r.a5, result0: first.length)
      return CallResult()
    case TarwinSyscall.TarwinCall.endpointReceive:
      guard let first = buffer(r.a1), first.length != 0,
        let bytes = UnsafeMutableRawPointer(bitPattern: UInt(first.address))
      else { return CallResult(status: TesseraError(.invalidArgument).status) }
      bytes.fillPattern(sink, count: Int(first.length))
      sink &+= first.length
      complete(key: r.a5, result0: first.length)
      return CallResult()
    case TarwinSyscall.TarwinCall.portWait:
      guard !completions.isEmpty, r.a1 != 0 else {
        return CallResult(status: TesseraError(.timeout).status)
      }
      var completion = completions.removeFirst()
      withUnsafeBytes(of: &completion) { bytes in
        UnsafeMutableRawPointer(bitPattern: UInt(r.a1))!.copyMemory(
          from: bytes.baseAddress!, byteCount: bytes.count)
      }
      return CallResult(first: 1)
    case TarwinSyscall.TarwinCall.endpointShutdown, TarwinSyscall.TarwinCall.handleClose:
      return CallResult()
    default:
      return CallResult(status: TesseraError(.unsupported).status)
    }
  }
}

extension UnsafeMutableRawPointer {
  fileprivate func fillPattern(_ seed: UInt64, count: Int) {
    for i in 0..<count {
      storeBytes(
        of: UInt8(truncatingIfNeeded: seed &+ UInt64(i) &+ UInt64(i >> 3)),
        toByteOffset: i, as: UInt8.self)
    }
  }
}

do {
  typealias BenchNetAddress = LibTesseraNative.NetAddress
  let remote = BenchNetAddress(ipv4: (127, 0, 0, 1), port: 8080)
  for byteCount in [64, 16_384] {
    let gate = BenchEndpointGate()
    let connection = EndpointTrainConnection(gate: gate, remote: remote)
    precondition(connection.open())
    let outgoing = [UInt8](repeating: 0x61, count: byteCount)
    var incoming = [UInt8](repeating: 0, count: byteCount)
    let operations = 200
    measure(
      "endpoint train connection send and receive, \(byteCount)-byte messages",
      units: operations * 2, unit: "endpoint operation"
    ) {
      var total: UInt64 = 0
      outgoing.withUnsafeBytes { out in
        incoming.withUnsafeMutableBytes { input in
          for _ in 0..<operations {
            guard let sent = connection.send(out), let received = connection.receive(into: input)
            else { preconditionFailure() }
            total &+= UInt64(sent) &+ UInt64(received) &+ UInt64(input[0])
          }
        }
      }
      return total
    }
    connection.close()
  }

  let operations = 200
  measure(
    "endpoint train connection open and close", units: operations,
    unit: "connection"
  ) {
    let gate = BenchEndpointGate()
    let connection = EndpointTrainConnection(gate: gate, remote: remote)
    var total: UInt64 = 0
    for _ in 0..<operations {
      if connection.open() { total &+= 1 }
      connection.close()
    }
    return total
  }
}

// The file-backed download store (§29.1 over LibTessera.md section 14): the
// adapter's cost per asynchronous file operation. The gate copies the bytes
// and completes synchronously, so the measurement is the backing's own call,
// buffer-list and completion handling rather than a disk or a scheduler.
final class BenchFileGate: NativeGate {
  let isa: CallISA = .x64
  private var nextHandle: UInt64 = 100
  private var completions: [Completion] = []
  private var bytes = [UInt8](repeating: 0, count: (1 << 20) + 8192)
  private var fileSize: UInt64 = 1 << 20

  private func complete(key: UInt64, result0: UInt64 = 0, kind: CompletionKind = .io) {
    var completion = Completion(key: key)
    completion.result0 = result0
    completion.words.3 = UInt64(kind.rawValue).littleEndian
    completions.append(completion)
  }

  private func buffer(_ word: UInt64) -> Buffer? {
    guard let pointer = UnsafePointer<Buffer>(bitPattern: UInt(word)) else { return nil }
    return pointer.pointee
  }

  func enter(number: UInt64, registers r: CallRegisters) -> CallResult {
    switch number {
    case TarwinSyscall.TarwinCall.portCreate:
      nextHandle += 1
      return CallResult(first: nextHandle)
    case TarwinSyscall.TarwinCall.fileOpen:
      complete(key: r.a3, result0: 77, kind: .namespace)
      return CallResult()
    case TarwinSyscall.TarwinCall.fileResize:
      fileSize = max(fileSize, r.a1)
      complete(key: r.a3)
      return CallResult()
    case TarwinSyscall.TarwinCall.fileLock:
      complete(key: r.a5)
      return CallResult()
    case TarwinSyscall.TarwinCall.fileUnlock:
      return CallResult()
    case TarwinSyscall.TarwinCall.fileInfo:
      guard r.a1 != 0, let output = UnsafeMutableRawPointer(bitPattern: UInt(r.a1))
      else { return CallResult(status: TesseraError(.invalidArgument).status) }
      var info = [UInt8](repeating: 0, count: 48)
      for index in 0..<8 {
        info[index] = UInt8((fileSize >> UInt64(index * 8)) & 0xff)
        info[8 + index] = info[index]
      }
      for index in 0..<4 {
        info[24 + index] = UInt8((UInt64(4096) >> UInt64(index * 8)) & 0xff)
        info[28 + index] = UInt8((UInt64(3) >> UInt64(index * 8)) & 0xff)
      }
      info.withUnsafeBytes { wire in
        output.copyMemory(from: wire.baseAddress!, byteCount: wire.count)
      }
      return CallResult()
    case TarwinSyscall.TarwinCall.fileRead:
      guard r.a0 == 77, r.a3 == 1, let first = buffer(r.a2), first.length != 0,
        let output = UnsafeMutableRawPointer(bitPattern: UInt(first.address))
      else { return CallResult(status: TesseraError(.invalidArgument).status) }
      let offset = Int(r.a1)
      let count = Int(first.length)
      guard offset >= 0, UInt64(offset + count) <= fileSize else {
        return CallResult(status: TesseraError(.outOfRange).status)
      }
      bytes.withUnsafeBytes { input in
        output.copyMemory(from: input.baseAddress!.advanced(by: offset), byteCount: count)
      }
      complete(key: r.a5, result0: first.length)
      return CallResult()
    case TarwinSyscall.TarwinCall.fileWrite:
      guard r.a0 == 77, r.a3 == 1, let first = buffer(r.a2), first.length != 0,
        let input = UnsafeRawPointer(bitPattern: UInt(first.address))
      else { return CallResult(status: TesseraError(.invalidArgument).status) }
      let offset = Int(r.a1)
      let count = Int(first.length)
      guard offset >= 0, UInt64(offset + count) <= fileSize else {
        return CallResult(status: TesseraError(.outOfRange).status)
      }
      for i in 0..<count { bytes[offset + i] = input.load(fromByteOffset: i, as: UInt8.self) }
      complete(key: r.a5, result0: first.length)
      return CallResult()
    case TarwinSyscall.TarwinCall.fileSync:
      complete(key: r.a3)
      return CallResult()
    case TarwinSyscall.TarwinCall.portWait:
      guard !completions.isEmpty, r.a1 != 0 else {
        return CallResult(status: TesseraError(.timeout).status)
      }
      var completion = completions.removeFirst()
      withUnsafeBytes(of: &completion) { record in
        UnsafeMutableRawPointer(bitPattern: UInt(r.a1))!.copyMemory(
          from: record.baseAddress!, byteCount: record.count)
      }
      return CallResult(first: 1)
    case TarwinSyscall.TarwinCall.handleClose:
      return CallResult()
    default:
      return CallResult(status: TesseraError(.unsupported).status)
    }
  }
}

do {
  for byteCount in [64, 16_384] {
    let gate = BenchFileGate()
    guard let backing = FileTrainDownloadBacking(
      tessera: LibTessera(gate: gate), file: Handle(raw: 77))
    else { preconditionFailure() }
    let outgoing = [UInt8](repeating: 0x62, count: byteCount)
    var incoming = [UInt8](repeating: 0, count: byteCount)
    let operations = 200
    measure(
      "file train download backing write, read and flush, \(byteCount)-byte operations",
      units: operations * 3, unit: "file operation"
    ) {
      var total: UInt64 = 0
      outgoing.withUnsafeBytes { out in
        incoming.withUnsafeMutableBytes { input in
          for i in 0..<operations {
            let offset = (i & 15) * byteCount
            precondition(backing.write(at: offset, from: out))
            precondition(backing.read(at: offset, into: input))
            precondition(backing.flush())
            total &+= UInt64(input[0])
          }
        }
      }
      return total
    }
    backing.close()
  }
}

// Preparing a node is a constant-size sequence of open, lock, resize, sync
// and size checks before the first byte of train traffic. It is measured
// apart from the steady-state transfer loop because a service pays it once
// for a download file, not once per chunk.
do {
  let operations = 200
  measure(
    "file train download backing preparation", units: operations * 6, unit: "file operation"
  ) {
    var total: UInt64 = 0
    for _ in 0..<operations {
      let gate = BenchFileGate()
      guard let backing = FileTrainDownloadBacking(
        tessera: LibTessera(gate: gate), node: Handle(raw: 55), stagingBytes: 1 << 20)
      else { preconditionFailure() }
      total &+= backing.lockedBytes
      backing.close()
    }
    return total
  }
}
