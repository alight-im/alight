import FuzzCore
import TarwinHV

/// Malformed-input harness for one virtual CPU's run path on Intel VMX
/// (Tarwin sections 23.2 to 23.4, `VMXGuestCpu`): everything between a
/// `VirtualCpu.run` call and the exit record it returns, with a hostile
/// guest on one side and a careless VMM on the other.
///
/// Input layout: four header bytes (CPU count; optional controls and the
/// preemption timer's shift; the mode the guest starts in; the extended
/// state the host processor has), then runs. A run is a byte of VMM actions
/// (supply a load, kick, NMI, a device message, read and rewrite the system
/// registers, INIT, startup), a slice, their operands, and then one guest
/// step for each time the kernel enters the guest: a byte whose low four
/// bits pick how the guest stops and whose high bits change what a guest
/// changes without leaving.
///
/// The oracle is a processor model (`VMXMachineModel`): the state the kernel
/// loads must pass the processor's VM-entry checks whatever the guest did,
/// an event is injected only when the guest can take it, the guest runs no
/// longer than its slice, and the kernel reads guest memory only as the
/// processor boundary allows. Around a run it holds the kernel to what it
/// owes the VMM: an exit that matches what the guest did, no entry while a
/// load is unanswered or after a failure, and a completed load in the
/// right register.
public enum VMXGuestFuzz: FuzzTarget {
  public static let name = "vmx-guest"
  public static let surface = "hypervisor-vmx-run-path"
  public static let maximumInputBytes = 384
  public static let failureVocabulary = [
    "fixture-refused", "control-changed-on-run-path", "wrote-host-or-exit-field",
    "entry-invalid-cr0", "entry-invalid-cr4", "entry-invalid-efer", "entry-invalid-task-register",
    "entry-invalid-rip", "entry-invalid-flags", "entry-invalid-interruptibility",
    "entry-invalid-event", "entry-injects-blocked-interrupt", "entry-injects-blocked-nmi",
    "guest-outruns-slice", "host-refuses-extended-control", "port-load-differs",
    "cpuid-answer-wrong", "instruction-pointer-wrong", "ran-after-failure", "launch-state-wrong",
    "guest-load-outside-contract", "guest-record-outside-contract", "guest-record-misaligned", "msr-passed-unswitched",
    "entered-with-load-pending", "failed-without-cause", "ambiguous-exit-published",
    "exit-kind-differs", "mmio-exit-for-guest-memory", "apic-page-left-kernel",
    "halted-with-interrupt-pending", "wrote-outside-save-area", "effect-names-absent-cpu",
  ]

  // MARK: seeds

  /// Builds an input in the order `evaluate` reads it.
  struct Script {
    var writer = FuzzWriter()
    init(cpus: UInt8 = 0, controls: UInt8 = 3, mode: UInt8 = 0, hostState: UInt8 = 2) {
      for byte in [cpus, controls, mode, hostState] { writer.u8(byte) }
    }
    /// VMM actions: 1 supply, 2 kick, 4 NMI, 8 device message, 16 read
    /// system registers, 32 rewrite them, 64 INIT, 128 startup after it.
    mutating func run(
      _ actions: UInt8 = 0, slice: UInt8 = 7, value: UInt64 = 0, message: (UInt8, UInt8) = (0, 0),
      vector: UInt8 = 0
    ) {
      writer.u8(actions)
      writer.u8(slice)
      if actions & 1 != 0 { writer.u64(value) }
      if actions & 8 != 0 {
        writer.u8(message.0)
        writer.u8(message.1)
      }
      if actions >> 6 == 3 { writer.u8(vector) }
    }
    /// A guest step other than a memory access; `state` is the high bits.
    mutating func step(_ kind: UInt8, state: UInt8 = 0, length: UInt8 = 1, _ operands: [UInt8] = []) {
      writer.u8(kind | state & 0x70)
      writer.u8(length)
      writer.append(operands)
    }
    mutating func cpuid(_ pick: UInt8) { step(1, length: 1, [pick, 0, 0]) }
    mutating func halt(state: UInt8 = 0) { step(2, state: state, length: 0) }
    mutating func rdmsr(_ pick: UInt8) { step(6, length: 1, [pick]) }
    mutating func wrmsr(_ pick: UInt8, _ value: UInt64, state: UInt8 = 0) {
      var operands = FuzzWriter()
      operands.u8(pick)
      operands.u64(value)
      step(7, state: state, length: 1, operands.bytes)
    }
    mutating func control(_ qualification: UInt16, _ value: UInt64) {
      var operands = FuzzWriter()
      operands.u16(qualification)
      operands.u16(0)
      operands.u64(value)
      step(4, length: 2, operands.bytes)
    }
    mutating func port(_ qualification: UInt32, rax: UInt64) {
      var operands = FuzzWriter()
      operands.u64(rax)
      operands.u64(1)
      operands.u64(0)
      operands.u32(qualification)
      step(5, length: 1, operands.bytes)
    }
    /// An access the guest makes to memory nothing maps; `text` is the
    /// instruction at its instruction pointer.
    mutating func access(
      _ qualification: UInt8, place: UInt8, offset: UInt16, text: [UInt8], word: UInt64 = 0x10
    ) {
      writer.u8(8)
      writer.u8(qualification)
      writer.u8(place)
      writer.u16(offset)
      writer.u8(0x40)
      writer.append((text + [UInt8](repeating: 0x90, count: 8)).prefix(8).map { $0 })
      writer.u64(word)
      writer.u8(UInt8(text.count - 1))
    }
    /// A fault while the event the kernel injected was being delivered.
    mutating func deliveryFault(resolved: Bool) {
      writer.u8(8)
      writer.u8(2)
      writer.u8(0x10 | (resolved ? 8 : 3))
      writer.u16(0x800)
      writer.u8(0)
    }
  }

  /// A run ends when the guest's step leaves for the VMM or when the slice
  /// is spent, one entry for each hundred ticks: a seed gives every run
  /// exactly the steps it enters for.
  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Real mode: the processor identifies itself, then waits.
    var s = Script()
    s.run(slice: 4)
    for pick: UInt8 in 0..<5 { s.cpuid(pick) }
    s.run()
    for pick: UInt8 in 5..<10 { s.cpuid(pick) }
    s.halt()
    out.append(s.writer.bytes)
    // The APIC goes to x2APIC and is enabled; a message to itself arrives
    // with interrupts off, is held, and is taken when they come on. A kick
    // ends a halt.
    s = Script(cpus: 1)
    s.run()
    s.wrmsr(1, 0xfee0_0000 | 1 << 8 | 1 << 10 | 1 << 11)
    s.wrmsr(6, 0x1ff)
    s.rdmsr(4)
    s.step(9)
    s.halt()
    s.run(8, message: (0, 0x51))
    s.halt(state: 0x10)
    s.halt()
    s.run(2)
    s.halt()
    s.step(11)
    out.append(s.writer.bytes)
    // Port output, then input the VMM answers; and input it does not.
    s = Script()
    s.run()
    s.port(0x3f8 << 16, rax: 0x1241)
    s.run()
    s.port(0x60 << 16 | 8, rax: 0x1234_5678)
    s.run(1, value: 0xab)
    s.port(0x64 << 16 | 8 | 1, rax: 0)
    s.run()
    s.run(1, value: 0xffff_ffff_ffff_ffff)
    s.step(11)
    out.append(s.writer.bytes)
    // Long mode: a store to a device, a load from the APIC's page, a load
    // from a device, one from memory that is neither, and an access
    // through tables the guest broke.
    s = Script(mode: 1)
    s.run()
    s.access(0x82, place: 2, offset: 0x10, text: [0x89, 0x08])
    s.run()
    s.access(0x81, place: 1, offset: 0x20, text: [0x8b, 0x08])
    s.access(0x81, place: 2, offset: 0x18, text: [0x8b, 0x08])
    s.run(1, value: 0x77)
    s.access(0x81, place: 3, offset: 0, text: [0x8b, 0x08])
    s.run()
    s.writer.u8(15)
    s.writer.u16(0x1000)
    s.writer.u64(0xffff_ffff_ffff_f003)
    s.access(0x82, place: 2, offset: 0, text: [0x48, 0x89, 0x08])
    out.append(s.writer.bytes)
    // An NMI whose delivery faults on a page the kernel then maps, so it
    // is delivered again; and one that faults on memory nothing backs.
    s = Script(mode: 2)
    s.run(4, slice: 1)
    s.deliveryFault(resolved: true)
    s.step(9, state: 0x40)
    s.run(4)
    s.deliveryFault(resolved: false)
    out.append(s.writer.bytes)
    // Protected mode to long mode: PAE, EFER.LME, paging; then extended
    // state, a refused XCR0, refused registers and an unknown one.
    s = Script(mode: 2, hostState: 3)
    s.run(slice: 6)
    s.control(4, 1 << 5 | 1 << 18)
    s.wrmsr(11, 1 << 8 | 1 << 11)
    s.control(0, 0x8000_0031)
    s.step(10, length: 3, [0, 2])
    s.step(10, length: 3, [0, 4])
    s.step(10, length: 3, [1, 1])
    s.wrmsr(11, 1 << 12)
    s.run(slice: 4)
    s.rdmsr(27)
    s.control(0, 0x31)
    s.control(0x308, 0xf)
    s.control(0x318, 0)
    s.step(12, length: 3, [2])
    out.append(s.writer.bytes)
    // The paravirtual clocks, a kick, a yield and a call for the VMM.
    s = Script(cpus: 3, mode: 1)
    s.run(slice: 6)
    s.wrmsr(19, 0x2000)
    s.wrmsr(20, 0x2100 | 1)
    s.wrmsr(21, 0x2200 | 1)
    s.wrmsr(21, 0x3fc0 | 1)
    s.wrmsr(19, 0x3ff8)
    s.wrmsr(0, 0x1_0000_0000)
    s.wrmsr(2, 0x9000)
    s.run()
    s.step(3, length: 3, [5, 0, 0, 1])
    s.step(3, length: 3, [5, 0, 0, 9])
    s.step(3, length: 3, [0x77, 0, 0, 0])
    s.run(16 | 32)
    s.step(3, length: 3, [11, 0, 1, 0])
    out.append(s.writer.bytes)
    // PAE paging outside long mode; the system registers read back and
    // rewritten; INIT, and the startup message after it.
    s = Script(cpus: 1, mode: 3)
    s.run(16, slice: 0)
    s.cpuid(1)
    s.run(16 | 32)
    s.halt()
    s.run(64 | 2, slice: 0)
    s.cpuid(0)
    s.run(64 | 128, vector: 1)
    s.access(0x82, place: 2, offset: 4, text: [0x88, 0x08])
    out.append(s.writer.bytes)
    // Ends of a vCPU: a triple fault, an exception, an exit nothing asked
    // for, a VM-entry failure, and VMfail; nothing runs afterwards.
    for (kind, operands) in [
      (11, []), (14, [3, 3, 0, 0x80]), (14, [2, 2, 0, 0x80]), (13, [44, 0] + [UInt8](repeating: 0, count: 8)),
      (13, [0, 0x80] + [UInt8](repeating: 0, count: 8)), (12, [0xff]),
    ] as [(UInt8, [UInt8])] {
      s = Script()
      s.run()
      s.step(kind, operands)
      s.run(slice: 0)
      s.cpuid(1)
      out.append(s.writer.bytes)
    }
    // INIT reaches a CPU that was preempted in the instruction after STI.
    s = Script()
    s.run(slice: 0)
    s.step(0, state: 0x30)
    s.run(64, slice: 0)
    s.cpuid(0)
    out.append(s.writer.bytes)
    // The guest puts its system-time record at an address that is not a
    // multiple of four.
    s = Script(mode: 1)
    s.run(slice: 0)
    s.wrmsr(20, 0x2102 | 1)
    out.append(s.writer.bytes)
    // A load from the APIC's page into R15.
    s = Script(mode: 1)
    s.run(slice: 0)
    s.access(0x81, place: 1, offset: 0x20, text: [0x4c, 0x8b, 0x38])
    out.append(s.writer.bytes)
    return out
  }

  // MARK: evaluation

  private static let startModes = ["real", "long", "protected", "pae"]

  private static func loadStart(_ mode: Int, into system: UnsafeMutablePointer<UInt64>) {
    X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: system, count: 24))
    guard mode != 0 else { return }
    func descriptor(_ attributes: UInt64) -> UInt64 { 8 | attributes << 16 | 0xffff_ffff << 32 }
    system[0] = mode == 2 ? 0x31 : 0x8005_0033
    system[1] = mode == 2 ? 0 : 0x1000
    system[2] = mode == 2 ? 0 : 1 << 5
    system[3] = mode == 1 ? 0xd01 : 0
    system[8] = descriptor(mode == 1 ? 0x29b : 0xc9b)
    system[9] = 0
    for segment in 1...5 { system[8 + 2 * segment] = descriptor(0xc93) }
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let cpuCount = 1 + Int(bytes.u8() & 3)
    let optional = bytes.u8()
    let mode = Int(bytes.u8() & 3)
    let hostState: UInt32 = [1, 3, 7, 0xe7][Int(bytes.u8() & 3)]
    var evaluation = FuzzEvaluation(outcome: "none")
    evaluation.edge("start:" + startModes[mode])

    let all: UInt64 = 0xffff_ffff_0000_0000
    let secondary: UInt64 =
      1 << 1 | 1 << 7 | (optional & 1 != 0 ? 1 << 3 : 0) | (optional & 2 != 0 ? 1 << 12 : 0)
    let busStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: X64ApicBus.storageBytes(cpus: cpuCount), alignment: X64ApicBus.storageAlignment)
    defer { busStorage.deallocate() }
    guard
      let controls = VMXGuestControls(
        VMXCapabilities(
          basic: 1 << 55 | 6 << 50 | 7, pin: all, primary: all, secondary: secondary << 32,
          entry: all, exit: all, misc: UInt64(optional >> 2 & 31),
          cr0Fixed0: 1 << 5 | 1 << 31 | 1, cr4Fixed0: 1 << 13)),
      var bus = unsafe X64ApicBus(
        storage: busStorage, cpus: cpuCount, identifier: { UInt32($0) }, running: { $0 == 0 })
    else {
      evaluation.fail("fixture-refused")
      return evaluation
    }
    let configuration = VMXGuestConfiguration(
      index: 0, cpuCount: cpuCount, physicalBits: 40,
      cr4Allowed: 1 << 4 | 1 << 5 | 1 << 7 | 1 << 9 | 1 << 10 | 1 << 18, eptPointer: 0x8000 | 0x1e,
      msrBitmap: 0x9000, tscHz: 2_000_000_000, tscOffset: 0, clockOrigin: 0,
      wallClock: 1_700_000_000_123_456_789)

    // The save areas, each between guard words the kernel must not touch.
    let guardWord: UInt64 = 0x5afe_5afe_5afe_5afe
    let words = UnsafeMutablePointer<UInt64>.allocate(capacity: 43)
    words.initialize(repeating: guardWord, count: 43)
    let bitmap = UnsafeMutableRawPointer.allocate(byteCount: 4096 + 16, alignment: 8)
    bitmap.storeBytes(of: guardWord, as: UInt64.self)
    bitmap.storeBytes(of: guardWord, toByteOffset: 4104, as: UInt64.self)
    defer {
      words.deallocate()
      bitmap.deallocate()
    }
    let registers = words + 1, system = words + 18
    for i in 0..<16 { registers[i] = 0 }
    loadStart(mode, into: system)

    let model = VMXMachineModel(
      bytes: bytes, evaluation: evaluation, controls: controls, configuration: configuration,
      hostExtendedState: hostState)
    // Identity tables for the paged starts: one 2 MiB page at zero, and
    // the four PAE directory pointers beside the long-mode root.
    model.poke(0x1000, mode == 3 ? 0x3001 : 0x2003, width: 8)
    model.poke(0x2000, 0x3003, width: 8)
    model.poke(0x3000, 0x83, width: 8)
    var processor = VMXModelProcessor(model: model)
    guard
      X64SystemRegisters(words: system, cr4Allowed: configuration.cr4Allowed, physicalBits: 40)?
        .valid(UnsafeMutableBufferPointer(start: system, count: 24)) == true,
      var cpu = VMXGuestCpu(
        controls: controls, configuration: configuration, apicIdentifier: 0, registers: registers,
        system: system, bitmap: bitmap + 8)
    else {
      model.evaluation.fail("fixture-refused")
      return model.evaluation
    }
    // Only a register the VMCS or the entry switches may be the guest's
    // to touch without an exit; anything else would be the host's own.
    let switched: Set<UInt32> = [
      0x174, 0x175, 0x176, 0x277, 0xc000_0081, 0xc000_0082, 0xc000_0083, 0xc000_0084,
      0xc000_0100, 0xc000_0101, 0xc000_0102, 0xc000_0103,
    ]
    for at in 0..<4096 {
      let byte = bitmap.load(fromByteOffset: 8 + at, as: UInt8.self)
      guard byte != 0xff else { continue }
      for bit in 0..<8 where byte >> UInt8(bit) & 1 == 0 {
        let index = UInt32(at % 1024 * 8 + bit) | (at / 1024 & 1 != 0 ? 0xc000_0000 : 0)
        model.evaluation.require(switched.contains(index), "msr-passed-unswitched")
      }
    }
    cpu.install(&processor)
    var installed: [UInt32: UInt64] = [:]
    for field in VMCSField.fixed { installed[field] = model.field(field) }
    model.installed = installed

    var effects: [VMXGuestEffect] = []
    var runs = 0
    var input: (registers: [UInt64], width: UInt8)?
    while !model.bytes.exhausted && runs < 12 {
      runs += 1
      let actions = model.bytes.u8()
      model.slice = VMXMachineModel.ticksPerEntry * UInt64(1 + model.bytes.u8() & 7)
      if actions & 1 != 0 {
        let value = model.bytes.u64()
        if cpu.completion.supply(value), let input {
          model.expectedLoad = (input.registers, input.width, value)
        }
      }
      if actions & 2 != 0 { cpu.kick() }
      if actions & 4 != 0 { bus.access(cpu: 0) { $0.acceptNmi() } }
      if actions & 8 != 0 {
        let destination = UInt64(model.bytes.u8()), vector = UInt64(model.bytes.u8())
        _ = bus.deliver(address: 0xfee0_0000 | destination << 12, data: vector) { _ in }
      }
      if actions & 16 != 0 {
        cpu.captureSystem(&processor)
        if actions & 32 != 0 { cpu.systemDirty = true }
      }
      // INIT from another CPU, and the startup message that may follow it;
      // a startup message reaches only a CPU that INIT left waiting.
      if actions & 64 != 0 {
        cpu.initialize()
        model.pending = nil
        model.expectedLoad = nil
        model.evaluation.edge("vmm:init")
        if actions & 128 != 0 { cpu.start(vector: model.bytes.u8()) }
      }
      input = nil
      let owed = cpu.completion.supplied == .some(nil)
      model.runStart = model.tsc
      model.entriesThisRun = 0
      effects.removeAll(keepingCapacity: true)
      let outcome = cpu.run(&processor, bus: &bus, slice: model.slice) { effects.append($0) }

      model.evaluation.require(
        UInt64(model.entriesThisRun) <= model.slice / VMXMachineModel.ticksPerEntry + 1,
        "guest-outruns-slice")
      if owed { model.evaluation.require(model.entriesThisRun == 0, "entered-with-load-pending") }
      for i in [0, 17, 42] where words[i] != guardWord { model.evaluation.fail("wrote-outside-save-area") }
      for offset in [0, 4104] where bitmap.load(fromByteOffset: offset, as: UInt64.self) != guardWord {
        model.evaluation.fail("wrote-outside-save-area")
      }
      var reset = false
      for effect in effects {
        let named: Int
        switch effect {
        case .kick(let target), .yield(let target): named = target
        case .ipi(.interrupt(let target)), .ipi(.nmi(let target)), .ipi(.started(let target, _)):
          named = target
        case .ipi(.initialized(let target)):
          named = target
          reset = reset || target == 0
        }
        model.evaluation.require(named >= 0 && named < cpuCount, "effect-names-absent-cpu")
      }
      let kind = model.lastKind
      switch outcome {
      case .preempted: model.evaluation.outcome = "preempted"
      case .incomplete:
        model.evaluation.outcome = "incomplete"
        model.evaluation.require(model.entriesThisRun == 0, "entered-with-load-pending")
      case .failed:
        model.evaluation.outcome = "failed"
        model.evaluation.require(model.failCause, "failed-without-cause")
        model.dead = true
      case .exit(let record):
        model.evaluation.outcome = "exit:\(record.reason)"
        var encoded = [UInt64](repeating: 0, count: exitRecordWordCount)
        let sound = encoded.withUnsafeMutableBufferPointer { encodeExit(record, into: $0) }
        model.evaluation.require(sound, "ambiguous-exit-published")
        let expected: Bool
        switch (kind, record.reason) {
        case (2, .wait), (3, .hypercall), (5, .portIo), (5, .exception), (8, .mmio), (8, .exception),
          (11, .shutdown), (14, .exception), (13, _):
          expected = true
        default: expected = false
        }
        model.evaluation.require(expected, "exit-kind-differs")
        switch record.reason {
        case .mmio:
          model.evaluation.edge(record.write ? "mmio:store" : "mmio:load")
          model.evaluation.require(
            record.address >= VMXMachineModel.deviceBase && [1, 2, 4, 8].contains(record.width),
            "mmio-exit-for-guest-memory")
          model.evaluation.require(
            bus.apics[0].mode != .xapic || record.address >> 12 != 0xfee00, "apic-page-left-kernel")
        case .wait:
          model.evaluation.require(
            bus.apics[0].deliverable == nil && !bus.apics[0].nmiPending,
            "halted-with-interrupt-pending")
        case .portIo:
          if let port = record.portIO, port.input, !port.string {
            input = ((0..<15).map { registers[$0] }, port.width)
          }
        default: break
        }
      }
      model.evaluation.edges.insert("outcome:" + model.evaluation.outcome)
      model.evaluation.edge("apic:\(bus.apics[0].mode)")
      if reset {
        // INIT addressed to this CPU: it waits for a startup message that
        // no other CPU of this machine is running to send.
        model.evaluation.edge("init:self")
        break
      }
    }
    return model.evaluation
  }
}
