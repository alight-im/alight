import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import Testing

// The hypervisor domain (Tarwin.md section 23.3, section 33 rule 5) against
// the kernel's providers for it, on each instruction set's calling
// convention. See HypervisorKernel.swift for what is the kernel's and what
// stands in for hardware.

private func onEveryISA(
  _ body: (inout LibTessera<HypervisorGate>, HvWorld) throws -> Void
) rethrows {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let world = HvWorld()
    var tessera = LibTessera(gate: HypervisorGate(isa: isa, world: world))
    try body(&tessera, world)
  }
}

private func machine(
  _ tessera: inout LibTessera<HypervisorGate>, _ architecture: GuestArchitecture = .aarch64
) throws -> Handle {
  let controller: GuestInterruptController
  switch architecture {
  case .aarch64: controller = .gicV3WithIts
  case .x64: controller = .localApic
  case .rv64: controller = .aiaWithImsic
  }
  return try tessera.virtualMachineCreate(
    VirtualMachineConfiguration(
      architecture: architecture, interruptController: controller, addressBits: 40))
}

private let page: UInt64 = 4096
private let readOnly: UInt64 = 1 << 2
private let signalOnly: UInt64 = 1 << 6

@Suite struct HypervisorKernelTests {
  @Test func aMachineIsCreatedWithTheConfigurationAsked() throws {
    try onEveryISA { tessera, world in
      var configuration = VirtualMachineConfiguration(
        architecture: .rv64, interruptController: .aiaWithImsic, addressBits: 44,
        cpuFeatures: 0xF00D)
      configuration.nested = true
      // This kernel's hardware has no nested virtualization.
      #expect(refusal { _ = try tessera.virtualMachineCreate(configuration) } == .unsupported)
      #expect(world.machine == nil)

      configuration.nested = false
      let vm = try tessera.virtualMachineCreate(configuration)
      #expect(vm.isValid)
      #expect(world.configured == "rv64 aiaImsic 44 61453")
      // The object limit of this kernel is one machine.
      #expect(refusal { _ = try tessera.virtualMachineCreate(configuration) } == .quotaExceeded)

      world.refusal = .accessDenied
      #expect(refusal { _ = try tessera.virtualMachineCreate(configuration) } == .accessDenied)
    }
  }

  @Test func memoryIsMappedAndUnmappedInGuestPhysicalSpace() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let memory = Handle(raw: 0x77)
      try tessera.virtualMachineMap(
        vm, memory: memory, offset: 2 * page, length: 16 * page, guestAddress: 0x8000_0000,
        permissions: [.read, .execute])
      #expect(
        world.mappings == [
          HvMapping(
            memory: 0x77, offset: 2 * page, length: 16 * page, guestAddress: 0x8000_0000,
            permissions: 5)
        ])
      // A range already mapped is busy, and stays as it was.
      #expect(
        refusal {
          try tessera.virtualMachineMap(
            vm, memory: memory, offset: 0, length: page, guestAddress: 0x8000_1000,
            permissions: .all)
        } == .busy)
      #expect(world.mappings.count == 1)

      // No permission at all, or an empty range, never reaches the kernel.
      let entries = world.entries
      #expect(
        refusal {
          try tessera.virtualMachineMap(
            vm, memory: memory, offset: 0, length: page, guestAddress: 0, permissions: [])
        } == .invalidArgument)
      #expect(
        refusal {
          try tessera.virtualMachineMap(
            vm, memory: memory, offset: 0, length: 0, guestAddress: 0, permissions: .read)
        } == .invalidArgument)
      #expect(refusal { try tessera.virtualMachineUnmap(vm, guestAddress: 0, length: 0) } == .invalidArgument)
      #expect(world.entries == entries)

      #expect(
        refusal { try tessera.virtualMachineUnmap(vm, guestAddress: 0x9000_0000, length: page) }
          == .invalidArgument)
      try tessera.virtualMachineUnmap(vm, guestAddress: 0x8000_0000, length: 16 * page)
      #expect(world.mappings.isEmpty)
    }
  }

  @Test func eachOperationNeedsItsRightAndItsObjectType() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let cpu = try tessera.virtualCpuCreate(vm, index: 0)
      let reader = Handle(raw: world.weakened(vm.raw, rights: readOnly))
      let signaler = Handle(raw: world.weakened(vm.raw, rights: signalOnly))
      let cpuReader = Handle(raw: world.weakened(cpu.raw, rights: readOnly))
      let cpuSignaler = Handle(raw: world.weakened(cpu.raw, rights: signalOnly))
      var bitmap = [UInt64](repeating: .max, count: 1)

      // Read inspects dirty state and registers and changes nothing.
      try bitmap.withUnsafeMutableBufferPointer {
        try tessera.virtualMachineDirtyLog(
          reader, guestAddress: 0, length: page, pageSize: page, into: $0)
      }
      #expect(
        refusal {
          try tessera.virtualMachineMap(
            reader, memory: Handle(raw: 9), offset: 0, length: page, guestAddress: 0,
            permissions: .read)
        } == .accessDenied)
      #expect(refusal { try tessera.virtualMachineInjectInterrupt(reader, .line(1)) } == .accessDenied)
      #expect(refusal { _ = try tessera.virtualCpuCreate(reader, index: 1) } == .accessDenied)
      #expect(refusal { try tessera.virtualMachineAssignDevice(reader, slot: Handle(raw: 5)) } == .accessDenied)

      // Signal injects and cancels, and neither reads nor manages.
      try tessera.virtualMachineInjectInterrupt(signaler, .line(1))
      try tessera.virtualCpuRequestExit(cpuSignaler)
      #expect(
        refusal {
          try bitmap.withUnsafeMutableBufferPointer {
            try tessera.virtualMachineDirtyLog(
              signaler, guestAddress: 0, length: page, pageSize: page, into: $0)
          }
        } == .accessDenied)
      #expect(refusal { _ = try tessera.virtualCpuRun(cpuSignaler) } == .accessDenied)
      #expect(refusal { _ = try tessera.virtualCpuRun(cpuReader) } == .accessDenied)
      #expect(refusal { try tessera.virtualCpuRequestExit(cpuReader) } == .accessDenied)
      var words = [UInt64](repeating: 0, count: 2)
      try words.withUnsafeMutableBufferPointer {
        try tessera.virtualCpuGetRegisters(cpuReader, set: .program, into: $0)
      }
      #expect(
        refusal {
          try words.withUnsafeBufferPointer {
            try tessera.virtualCpuSetRegisters(cpuReader, set: .program, from: $0)
          }
        } == .accessDenied)

      // A machine is not a virtual CPU, nor the reverse, nor is an event.
      let other = Handle(raw: world.foreignHandle())
      #expect(refusal { _ = try tessera.virtualCpuRun(vm) } == .wrongType)
      #expect(refusal { try tessera.virtualMachineUnmap(cpu, guestAddress: 0, length: page) } == .wrongType)
      #expect(refusal { try tessera.virtualCpuRequestExit(other) } == .wrongType)
      #expect(refusal { _ = try tessera.virtualCpuCreate(Handle(raw: 0xDEAD_0000), index: 1) } == .invalidHandle)
      #expect(world.cpus.count == 1 && world.mappings.isEmpty && world.slots.isEmpty)
    }
  }

  @Test func theDirtyLogOfAShortRangeIsOneEntry() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let base: UInt64 = 0x4000_0000
      world.dirty = [base / page + 0, base / page + 65, base / page + 99, base / page + 100]
      var bitmap = [UInt64](repeating: .max, count: 2)
      let entries = world.entries
      try bitmap.withUnsafeMutableBufferPointer {
        try tessera.virtualMachineDirtyLog(
          vm, guestAddress: base, length: 100 * page, pageSize: page, into: $0)
      }
      #expect(world.entries == entries + 1)
      #expect(bitmap == [1, 1 << 1 | 1 << 35])
      // Reading cleared what it reported; the page past the range stays.
      #expect(world.dirty == [base / page + 100])
      try bitmap.withUnsafeMutableBufferPointer {
        try tessera.virtualMachineDirtyLog(
          vm, guestAddress: base, length: 100 * page, pageSize: page, into: $0)
      }
      #expect(bitmap == [0, 0])
    }
  }

  @Test func aLongDirtyLogIsReadInPiecesThatAgreeWithTheKernelsState() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let base: UInt64 = 0x1_0000_0000
      let pages: UInt64 = 2 * 4096 + 100
      var expected = [UInt64](repeating: 0, count: 130)
      var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
      for _ in 0..<700 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let index = (seed >> 33) % pages
        world.dirty.insert(base / page + index)
        expected[Int(index / 64)] |= 1 << (index % 64)
      }
      // The last page of the range, and the first one past it.
      world.dirty.insert(base / page + pages - 1)
      expected[129] |= 1 << ((pages - 1) % 64)
      world.dirty.insert(base / page + pages)

      var bitmap = [UInt64](repeating: .max, count: 130)
      let entries = world.entries
      var completed = 0
      try bitmap.withUnsafeMutableBufferPointer {
        try tessera.virtualMachineDirtyLog(
          vm, guestAddress: base, length: pages * page, pageSize: page, into: $0,
          completedWords: &completed)
      }
      #expect(bitmap == expected)
      #expect(completed == 130)
      #expect(world.entries == entries + 3)
      #expect(world.dirty == [base / page + pages])
    }
  }

  @Test func aDirtyLogTheBitmapDoesNotFitNeverEntersTheKernel() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      world.dirty = [0, 1, 2]
      var bitmap = [UInt64](repeating: 7, count: 3)
      let entries = world.entries
      func read(_ address: UInt64, _ length: UInt64, _ pageSize: UInt64, words: Int) -> ErrorCode? {
        refusal {
          try bitmap.withUnsafeMutableBufferPointer {
            try tessera.virtualMachineDirtyLog(
              vm, guestAddress: address, length: length, pageSize: pageSize,
              into: UnsafeMutableBufferPointer(rebasing: $0[..<words]))
          }
        }
      }
      #expect(read(0, 65 * page, page, words: 1) == .invalidArgument)  // too few words
      #expect(read(0, 64 * page, page, words: 2) == .invalidArgument)  // too many
      #expect(read(0, 0, page, words: 1) == .invalidArgument)
      #expect(read(0, page + 1, page, words: 1) == .invalidArgument)
      #expect(read(12, page, page, words: 1) == .invalidArgument)
      #expect(read(0, 3000, 3000, words: 1) == .invalidArgument)  // not a page size
      #expect(read(UInt64.max - page + 1, 2 * page, page, words: 1) == .invalidArgument)
      #expect(read(0, 1 << 62, 1 << 62, words: 2) == .invalidArgument)
      #expect(world.entries == entries)
      #expect(world.dirty == [0, 1, 2] && bitmap == [7, 7, 7])
    }
  }

  @Test func aDirtyLogThatFailsPartWayTellsWhichWordsItAlreadyTook() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      world.dirty = [3, 4096 + 5, 2 * 4096 + 7]
      world.failDirtyCall = 2
      var bitmap = [UInt64](repeating: 0, count: 130)
      var completed = -1
      let code = refusal {
        try bitmap.withUnsafeMutableBufferPointer {
          try tessera.virtualMachineDirtyLog(
            vm, guestAddress: 0, length: (2 * 4096 + 100) * page, pageSize: page, into: $0,
            completedWords: &completed)
        }
      }
      #expect(code == .invalidArgument)
      // The first piece was consumed and is reported; the rest is intact.
      #expect(completed == 64)
      #expect(bitmap[0] == 1 << 3)
      let left: Set<UInt64> = [4096 + 5, 2 * 4096 + 7]
      #expect(world.dirty == left)
    }
  }

  @Test func interruptsReachTheControllerAsLinesAndMessages() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      try tessera.virtualMachineInjectInterrupt(vm, .line(33))
      try tessera.virtualMachineInjectInterrupt(vm, .message(0xFEE0_0000, 0x41, 7))
      try tessera.virtualMachineInjectInterrupt(vm, .line(0))
      #expect(world.lines == [33, 0])
      #expect(world.messages == [[0xFEE0_0000, 0x41, 7]])
      world.refusal = .invalid
      #expect(refusal { try tessera.virtualMachineInjectInterrupt(vm, .line(9999)) } == .invalidArgument)
      #expect(world.lines == [33, 0])
    }
  }

  @Test func aDeviceSlotIsAssignedOnce() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      try tessera.virtualMachineAssignDevice(vm, slot: Handle(raw: 0x31))
      #expect(world.slots == [0x31])
      #expect(refusal { try tessera.virtualMachineAssignDevice(vm, slot: Handle(raw: 0x31)) } == .busy)
      let entries = world.entries
      #expect(refusal { try tessera.virtualMachineAssignDevice(vm, slot: .invalid) } == .invalidHandle)
      #expect(world.entries == entries)
    }
  }

  @Test func virtualCpusAreCreatedByIndexUpToTheLimit() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let first = try tessera.virtualCpuCreate(vm, index: 0)
      #expect(refusal { _ = try tessera.virtualCpuCreate(vm, index: 0) } == .busy)
      let second = try tessera.virtualCpuCreate(vm, index: 1)
      #expect(first != second && world.cpus.count == 2)
      // The first index past section 32's virtual CPUs for each machine.
      #expect(refusal { _ = try tessera.virtualCpuCreate(vm, index: 512) } == .quotaExceeded)
      #expect(world.cpus.count == 2)
    }
  }

  @Test func registerSetsRoundTripAndHoldTheirExactSize() throws {
    for architecture in [GuestArchitecture.aarch64, .x64, .rv64] {
      try onEveryISA { tessera, world in
        let vm = try machine(&tessera, architecture)
        let cpu = try tessera.virtualCpuCreate(vm, index: 0)
        let count = GuestRegisterSet.integer.wordCount(for: architecture)!
        // Word 0 stays zero: rv64's x0 is hardwired.
        let written = (0..<count).map { $0 == 0 ? 0 : 0x1111_0000_0000_0000 | UInt64($0) }
        try written.withUnsafeBufferPointer {
          try tessera.virtualCpuSetRegisters(cpu, set: .integer, from: $0)
        }
        var read = [UInt64](repeating: .max, count: count)
        try read.withUnsafeMutableBufferPointer {
          try tessera.virtualCpuGetRegisters(cpu, set: .integer, into: $0)
        }
        #expect(read == written)

        // One word short or long is refused and reads nothing.
        var short = [UInt64](repeating: 0xAA, count: count - 1)
        #expect(
          refusal {
            try short.withUnsafeMutableBufferPointer {
              try tessera.virtualCpuGetRegisters(cpu, set: .integer, into: $0)
            }
          } == .invalidArgument)
        #expect(short.allSatisfy { $0 == 0xAA })
        let entries = world.entries
        #expect(
          refusal {
            try tessera.virtualCpuGetRegisters(
              cpu, set: .integer, into: UnsafeMutableBufferPointer(start: nil, count: 0))
          } == .invalidArgument)
        #expect(world.entries == entries)

        // The program state: counter and flags.
        var program = [UInt64](repeating: 0, count: 2)
        try program.withUnsafeMutableBufferPointer {
          try tessera.virtualCpuGetRegisters(cpu, set: .program, into: $0)
        }
        let flags: UInt64 = architecture == .aarch64 ? 0x3C5 : architecture == .x64 ? 0x2 : 1 << 8
        try [0x8_0000, flags].withUnsafeBufferPointer {
          try tessera.virtualCpuSetRegisters(cpu, set: .program, from: $0)
        }
        try program.withUnsafeMutableBufferPointer {
          try tessera.virtualCpuGetRegisters(cpu, set: .program, into: $0)
        }
        #expect(program == [0x8_0000, flags])
        #expect(world.cpus[0].pc == 0x8_0000)

        // The system set exists where the library says it does.
        let systemCount = GuestRegisterSet.system.wordCount(for: architecture)
        var system = [UInt64](repeating: 0, count: systemCount ?? 24)
        let outcome = refusal {
          try system.withUnsafeMutableBufferPointer {
            try tessera.virtualCpuGetRegisters(cpu, set: .system, into: $0)
          }
        }
        #expect(outcome == (systemCount == nil ? .unsupported : nil))
        #expect(
          refusal {
            try program.withUnsafeMutableBufferPointer {
              try tessera.virtualCpuGetRegisters(cpu, set: GuestRegisterSet(rawValue: 99), into: $0)
            }
          } == .unsupported)
      }
    }
  }

  @Test func aLoadExitIsCompletedWithTheValueTheMonitorSupplies() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let cpu = try tessera.virtualCpuCreate(vm, index: 0)
      try [0x4000, 0x3C5].withUnsafeBufferPointer {
        try tessera.virtualCpuSetRegisters(cpu, set: .program, from: $0)
      }
      world.cpus[0].script = [
        HvWorld.mmioRead(0x0900_0018, width: 4, register: 3),
        HvWorld.mmioWrite(0x0900_0000, width: 1, data: 0x41),
        HvWorld.hvc(immediate: 0x1234),
      ]

      let load = try tessera.virtualCpuRun(cpu)
      #expect(load.reason == .mmio && !load.write)
      #expect(load.address == 0x0900_0018 && load.width == 4 && load.registerIndex == 3)
      #expect(load.portIO == nil && load.hypercall == nil)

      // Entering again without the value would invent the device's answer.
      #expect(refusal { _ = try tessera.virtualCpuRun(cpu) } == .invalidArgument)
      #expect(world.cpus[0].entries == 1)

      try tessera.virtualCpuComplete(cpu, value: 0xC0FF_EE00)
      let store = try tessera.virtualCpuRun(cpu)
      #expect(store.reason == .mmio && store.write && store.data == 0x41 && store.width == 1)
      var bank = [UInt64](repeating: 0, count: 32)
      try bank.withUnsafeMutableBufferPointer {
        try tessera.virtualCpuGetRegisters(cpu, set: .integer, into: $0)
      }
      #expect(bank[3] == 0xC0FF_EE00)
      #expect(world.cpus[0].pc == 0x4004)
      // A store is owed nothing: a value offered for it is refused.
      #expect(refusal { try tessera.virtualCpuComplete(cpu, value: 1) } != nil)

      let call = try tessera.virtualCpuRun(cpu)
      #expect(call.reason == .hypercall)
      #expect(call.hypercall == VirtualCpuExit.Hypercall(kind: .hvc, immediate: 0x1234, aarch32: false))
      #expect(world.cpus[0].pc == 0x4008)

      // The script is over: the guest shuts down.
      #expect(try tessera.virtualCpuRun(cpu).reason == .shutdown)
      #expect(world.cpus[0].pc == 0x400C)
    }
  }

  @Test func portAccessesAndSupervisorCallsCarryTheirArchitecturalFacts() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera, .x64)
      let cpu = try tessera.virtualCpuCreate(vm, index: 0)
      world.cpus[0].script = [
        HvWorld.portOut(0x3F8, width: 1, data: 0x58),
        HvWorld.portStringIn(0x1F0, width: 2, count: 256, memory: 0x7000),
        HvWorld.sbi(), HvWorld.reset(),
      ]
      let out = try tessera.virtualCpuRun(cpu)
      #expect(out.reason == .portIo && out.write && out.address == 0x3F8)
      #expect(
        out.portIO
          == VirtualCpuExit.PortIO(
            port: 0x3F8, width: 1, input: false, string: false, repeated: false,
            immediatePort: false, count: 1, memoryAddress: 0, data: 0x58))
      let string = try tessera.virtualCpuRun(cpu)
      #expect(
        string.portIO
          == VirtualCpuExit.PortIO(
            port: 0x1F0, width: 2, input: true, string: true, repeated: true,
            immediatePort: false, count: 256, memoryAddress: 0x7000, data: 0))
      let call = try tessera.virtualCpuRun(cpu)
      #expect(call.hypercall == VirtualCpuExit.Hypercall(kind: .sbiEcall, immediate: 0, aarch32: false))
      #expect(try tessera.virtualCpuRun(cpu).reason == .reset)
    }
  }

  @Test func anIdleCpuSleepsInTheKernelUntilAnInterruptOrACancellation() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let cpu = try tessera.virtualCpuCreate(vm, index: 0)
      world.cpus[0].script = [HvWorld.waitForInterrupt(), HvWorld.waitForInterrupt()]
      #expect(try tessera.virtualCpuRun(cpu).reason == .wait)

      // Nothing is deliverable: the run sleeps, and another thread's
      // injection is what lets it enter the guest.
      let isa = tessera.gate.isa
      world.whileAsleep = {
        var other = LibTessera(gate: HypervisorGate(isa: isa, world: world))
        try? other.virtualMachineInjectInterrupt(vm, .line(27))
      }
      #expect(try tessera.virtualCpuRun(cpu).reason == .wait)
      #expect(world.sleeps == 1 && world.cpus[0].interruptsTaken == 1)
      #expect(world.cpus[0].entries == 2)

      // Asleep again, a request to exit returns the run as canceled with
      // the guest not entered.
      world.whileAsleep = {
        var other = LibTessera(gate: HypervisorGate(isa: isa, world: world))
        try? other.virtualCpuRequestExit(cpu)
      }
      #expect(try tessera.virtualCpuRun(cpu).reason == .canceled)
      #expect(world.sleeps == 2 && world.cpus[0].entries == 2)
    }
  }

  @Test func aRequestToExitAStoppedCpuCancelsItsNextRun() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let cpu = try tessera.virtualCpuCreate(vm, index: 0)
      try tessera.virtualCpuRequestExit(cpu)
      #expect(try tessera.virtualCpuRun(cpu).reason == .canceled)
      #expect(world.cpus[0].entries == 0)
      // The request was for one run.
      #expect(try tessera.virtualCpuRun(cpu).reason == .shutdown)
      #expect(world.cpus[0].entries == 1)
    }
  }

  @Test func onlyTheThreadThatCreatedACpuRunsIt() throws {
    try onEveryISA { tessera, world in
      let vm = try machine(&tessera)
      let cpu = try tessera.virtualCpuCreate(vm, index: 0)
      world.thread = 2
      #expect(refusal { _ = try tessera.virtualCpuRun(cpu) } == .badState)
      #expect(world.cpus[0].entries == 0)
      world.thread = 1
      #expect(try tessera.virtualCpuRun(cpu).reason == .shutdown)
    }
  }

  @Test func anExitRecordTheKernelCannotProduceIsRefusedWhole() {
    func decode(_ words: [UInt64]) -> VirtualCpuExit? {
      words.withUnsafeBufferPointer { VirtualCpuExit(wire: $0) }
    }
    let wait: [UInt64] = [5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    #expect(decode(wait)?.reason == .wait)
    #expect(decode(Array(wait.dropLast())) == nil)
    for index in 6..<12 {
      // Port or hypercall facts on an exit that is neither.
      var words = wait
      words[index] = 1
      #expect(decode(words) == nil)
    }
    var unknown = wait
    unknown[0] = 11
    #expect(decode(unknown) == nil)
    unknown[0] = 0
    #expect(decode(unknown) == nil)
    var direction = wait
    direction[3] = 2
    #expect(decode(direction) == nil)

    // A scalar input that claims to be a write, a three-byte access, a
    // scalar with a memory operand.
    let input: [UInt64] = [2, 0x60, 1, 0, 0, 0, 0x60, 1 | 1 << 8, 1, 0, 0, 0]
    #expect(decode(input)?.portIO?.input == true)
    var bad = input
    bad[3] = 1
    #expect(decode(bad) == nil)
    bad = input
    bad[7] = 3 | 1 << 8
    #expect(decode(bad) == nil)
    bad = input
    bad[9] = 0x1000
    #expect(decode(bad) == nil)
    bad = input
    bad[7] |= 1 << 12
    #expect(decode(bad) == nil)

    // Port facts that disagree with the exit's own address, width or data.
    bad = input
    bad[1] = 0x64
    #expect(decode(bad) == nil)
    // A port or hypercall exit the kernel did not decode further is whole.
    let bare: [UInt64] = [2, 0x60, 1, 1, 0x5A, 0, 0, 0, 0, 0, 0, 0]
    #expect(decode(bare)?.portIO == nil && decode(bare)?.data == 0x5A)
    #expect(decode([3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])?.reason == .hypercall)

    let vmcall: [UInt64] = [3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    #expect(decode(vmcall)?.hypercall?.kind == .vmcall)
    bad = vmcall
    bad[11] = 2 | 5 << 8  // only HVC has an immediate
    #expect(decode(bad) == nil)
    bad[11] = 9
    #expect(decode(bad) == nil)
    bad[11] = 1 | 1 << 40
    #expect(decode(bad) == nil)
  }
}
