import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall
import Testing

private let create = TarwinCall.virtualMachineCreate
private let map = TarwinCall.virtualMachineMap
private let unmap = TarwinCall.virtualMachineUnmap
private let dirty = TarwinCall.virtualMachineDirtyLog
private let inject = TarwinCall.virtualMachineInjectInterrupt
private let assign = TarwinCall.virtualMachineAssignDevice
private let cpuCreate = TarwinCall.virtualCpuCreate
private let run = TarwinCall.virtualCpuRun
private let requestExit = TarwinCall.virtualCpuRequestExit

private func expectStatus(_ result: CallResult, _ code: UInt32) {
  #expect(result.status == syscallStatus(code, 1))
  #expect(result.detail == 0 && result.first == 0 && result.second == 0)
}

@Test func virtualMachineCreationDecodesConfigurationBeforeAdmission() {
  withMachineFixture { provider, _ in
    provider.context.createOutcome = .created(99)
    let result = invokeMachineCall(&provider, number: create, [1, 1, 36, 7, 3])
    #expect(result.status == 0 && result.first == 99)
    #expect(provider.context.configurationFacts?.0 == 36)
    #expect(provider.context.configurationFacts?.1 == 7)
    #expect(provider.context.configurationFacts?.2 == true)
    #expect(provider.context.configurationFacts?.3 == true)
    #expect(provider.context.events == [.createVM])
  }

  withMachineFixture { provider, _ in
    for words in [
      [UInt64(0), 1, 36, 0, 0], [1, 2, 36, 0, 0], [2, 1, 48, 0, 0],
      [1, 1, 0, 0, 0], [1, 1, 64, 0, 0], [1, 1, 36, 0, 4],
    ] {
      provider.context.events = []
      expectStatus(invokeMachineCall(&provider, number: create, words), 1)
      #expect(provider.context.events.isEmpty)
    }
  }

  for outcome in [
    VirtualObjectCreateOutcome.accessDenied,
    .featureUnavailable,
    .limit,
    .busy,
    .outOfMemory,
  ] {
    withMachineFixture { provider, _ in
      provider.context.createOutcome = outcome
      let result = invokeMachineCall(&provider, number: create, [1, 1, 36, 0, 0])
      switch outcome {
      case .accessDenied: expectStatus(result, 4)
      case .featureUnavailable: expectStatus(result, 10)
      case .limit: expectStatus(result, 32)
      case .busy: expectStatus(result, 22)
      case .outOfMemory: expectStatus(result, 30)
      default: Issue.record("unexpected outcome")
      }
    }
  }
}

@Test func machineControlOperationsPassExactArgumentsAfterTypedAuthorityCheck() {
  withMachineFixture { provider, name in
    var result = invokeMachineCall(
      &provider, number: map, [name, 44, 0x1000, 0x4000, 0x8000, 3])
    #expect(result.status == 0)
    #expect(provider.context.mapArguments?.0 == 44)
    #expect(provider.context.mapArguments?.1 == 0x1000)
    #expect(provider.context.mapArguments?.2 == 0x4000)
    #expect(provider.context.mapArguments?.3 == 0x8000)
    #expect(provider.context.mapArguments?.4 == 3)

    result = invokeMachineCall(&provider, number: unmap, [name, 0x8000, 0x4000])
    #expect(result.status == 0 && provider.context.unmapArguments?.0 == 0x8000)
    #expect(provider.context.unmapArguments?.1 == 0x4000)

    result = invokeMachineCall(&provider, number: inject, [name, 0, 33, 0, 0])
    #expect(result.status == 0 && provider.context.injectArguments?.0 == 0)
    #expect(provider.context.injectArguments?.1 == 33)

    result = invokeMachineCall(&provider, number: inject, [name, 1, 0x11, 0x22, 0x33])
    #expect(result.status == 0 && provider.context.injectArguments?.0 == 1)
    #expect(provider.context.injectArguments?.3 == 0x33)

    result = invokeMachineCall(&provider, number: assign, [name, 55])
    #expect(result.status == 0 && provider.context.assignSlot == 55)

    provider.context.createOutcome = .created(100)
    result = invokeMachineCall(&provider, number: cpuCreate, [name, 2])
    #expect(result.status == 0 && result.first == 100 && provider.context.cpuIndex == 2)

    #expect(
      provider.context.events == [
        .lookup, .map, .lookup, .unmap, .lookup, .inject, .lookup, .inject,
        .lookup, .assign, .lookup, .createCPU,
      ])
  }
}

@Test func malformedControlWordsStopBeforeHandleLookupOrObjectEffects() {
  withMachineFixture { provider, name in
    expectStatus(invokeMachineCall(&provider, number: map, [name, 44, 0, 0x1000, 0, 0]), 1)
    expectStatus(invokeMachineCall(&provider, number: map, [name, 44, 0, 0x1000, 0, 8]), 1)
    expectStatus(invokeMachineCall(&provider, number: inject, [name, 2, 0, 0, 0]), 1)
    expectStatus(invokeMachineCall(&provider, number: inject, [name, 0, 1, 1, 0]), 1)
    #expect(provider.context.events.isEmpty)
  }
}

@Test func wrongMissingOrWeakHandlesFailBeforeOperationAndUserAccess() {
  let operations: [(UInt64, (UInt64) -> [UInt64], UInt64)] = [
    (map, { [$0, 1, 0, 0x1000, 0, 3] }, TarwinRights.manage),
    (unmap, { [$0, 0, 0x1000] }, TarwinRights.manage),
    (dirty, { [$0, 0, 0x1000, 0x2000, 1] }, TarwinRights.read),
    (inject, { [$0, 0, 1, 0, 0] }, TarwinRights.signal),
    (assign, { [$0, 1] }, TarwinRights.manage),
    (cpuCreate, { [$0, 0] }, TarwinRights.manage),
  ]

  for (number, makeArguments, neededRight) in operations {
    withMachineFixture { provider, name in
      expectStatus(invokeMachineCall(&provider, number: number, makeArguments(name ^ (1 << 20))), 2)
      #expect(provider.context.events == [.lookup])
    }
    withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
      if number == cpuCreate || number == map || number == unmap || number == dirty
        || number == inject || number == assign
      {
        expectStatus(invokeMachineCall(&provider, number: number, makeArguments(name)), 3)
        #expect(provider.context.events == [.lookup])
      }
    }
    withMachineFixture(rights: neededRight == TarwinRights.read ? TarwinRights.manage : TarwinRights.read) {
      provider, name in
      expectStatus(invokeMachineCall(&provider, number: number, makeArguments(name)), 4)
      #expect(provider.context.events == [.lookup])
    }
  }
}

@Test func dirtyLogPinsOutputConsumesAtomicallyAndCopiesOnlySuccess() {
  withMachineFixture { provider, name in
    let result = invokeMachineCall(&provider, number: dirty, [name, 0x4000, 0x2000, 0x2000, 2])
    #expect(result.status == 0)
    #expect(provider.context.dirtyArguments?.0 == 0x4000)
    #expect(provider.context.dirtyArguments?.1 == 0x2000)
    #expect(provider.context.dirtyArguments?.2 == 2)
    #expect(provider.context.memory[0] == provider.context.dirtyPattern)
    #expect(provider.context.memory[1] == provider.context.dirtyPattern + 1)
    #expect(provider.context.events == [.lookup, .pinOutput, .dirty, .write, .unpin])

    provider.context.events = []
    let widest = invokeMachineCall(&provider, number: dirty, [name, 0x4000, 0x10000, 0x2000, 64])
    #expect(widest.status == 0)
    #expect(provider.context.dirtyArguments?.2 == 64)
    #expect(provider.context.memory[63] == provider.context.dirtyPattern + 63)
    #expect(provider.context.events == [.lookup, .pinOutput, .dirty, .write, .unpin])
  }

  withMachineFixture { provider, name in
    let before = Array(provider.context.memory)
    for status in [
      HvError.invalid, .accessDenied, .featureUnavailable, .limit, .busy,
      .wrongThread, .outOfMemory,
    ] {
      provider.context.events = []
      provider.context.operationStatus = status
      let result = invokeMachineCall(&provider, number: dirty, [name, 0, 0x1000, 0x2000, 1])
      switch status {
      case .invalid: expectStatus(result, 1)
      case .accessDenied: expectStatus(result, 4)
      case .featureUnavailable: expectStatus(result, 10)
      case .busy: expectStatus(result, 22)
      case .wrongThread: expectStatus(result, 23)
      case .outOfMemory: expectStatus(result, 30)
      case .limit: expectStatus(result, 32)
      case .ok: Issue.record("unexpected status")
      }
      #expect(Array(provider.context.memory) == before)
      #expect(provider.context.events == [.lookup, .pinOutput, .dirty, .unpin])
    }

    provider.context.events = []
    provider.context.operationStatus = .ok
    provider.context.failPin = true
    expectStatus(invokeMachineCall(&provider, number: dirty, [name, 0, 0x1000, 0x2000, 1]), 1)
    #expect(provider.context.events == [.lookup, .pinOutput])
    #expect(Array(provider.context.memory) == before)
  }

  withMachineFixture { provider, name in
    for count in [UInt64(0), UInt64(65)] {
      expectStatus(invokeMachineCall(&provider, number: dirty, [name, 0, 0x1000, 0x2000, count]), 1)
    }
    for address in [UInt64(0), UInt64(0x2004), UInt64(0x4000)] {
      expectStatus(invokeMachineCall(&provider, number: dirty, [name, 0, 0x1000, address, 1]), 1)
    }
    #expect(provider.context.events.isEmpty)
  }
}

@Test func runPublishesTheExactMmioExitRecordOnlyAfterEntrySucceeds() {
  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    provider.context.runOutcome = .success(
      ExitRecord(
        reason: .mmio, address: 0x9000, width: 4, write: true, data: 0xaabb_ccdd,
        registerIndex: 9))
    let result = invokeMachineCall(&provider, number: run, [name, 0x2000])
    #expect(result.status == 0)
    #expect(provider.context.memory[0] == 1)
    #expect(provider.context.memory[1] == 0x9000)
    #expect(provider.context.memory[2] == 4)
    #expect(provider.context.memory[3] == 1)
    #expect(provider.context.memory[4] == 0xaabb_ccdd)
    #expect(provider.context.memory[5] == 9)
    #expect(Array(provider.context.memory[6..<12]) == Array(repeating: UInt64(0), count: 6))
    #expect(provider.context.events == [.lookup, .pinOutput, .run, .write, .unpin])
  }

  for status in [HvError.busy, .wrongThread, .featureUnavailable] {
    withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
      let before = Array(provider.context.memory)
      provider.context.runOutcome = .failure(status)
      let result = invokeMachineCall(&provider, number: run, [name, 0x2000])
      switch status {
      case .busy: expectStatus(result, 22)
      case .wrongThread: expectStatus(result, 23)
      case .featureUnavailable: expectStatus(result, 10)
      default: Issue.record("unexpected status")
      }
      #expect(Array(provider.context.memory) == before)
      #expect(provider.context.events == [.lookup, .pinOutput, .run, .unpin])
    }
  }
}

@Test func runPublishesPortAndHypercallMetadataInSeparateContractWords() {
  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    let port = X64PortIOInfo(
      port: 0x3f, width: 2, input: false, string: false, repeated: false,
      immediatePort: true, count: 1, memoryAddress: 0, data: 0xabcd)
    provider.context.runOutcome = .success(
      ExitRecord(
        reason: .portIo, address: 0x3f, width: 2, write: true, data: 0xabcd,
        registerIndex: 0, portIO: port))
    #expect(invokeMachineCall(&provider, number: run, [name, 0x2000]).status == 0)
    #expect(provider.context.memory[0] == 2)
    #expect(provider.context.memory[6] == 0x3f)
    #expect(provider.context.memory[7] == 2 | (1 << 11))
    #expect(provider.context.memory[8] == 1)
    #expect(provider.context.memory[9] == 0)
    #expect(provider.context.memory[10] == 0xabcd)
    #expect(provider.context.memory[11] == 0)
  }

  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    provider.context.runOutcome = .success(
      ExitRecord(
        reason: .hypercall, address: 0, width: 0, write: false, data: 0,
        registerIndex: 0,
        hypercall: HypercallInfo(kind: .hvc, immediate: 0x1234, aarch32: true)))
    #expect(invokeMachineCall(&provider, number: run, [name, 0x2000]).status == 0)
    #expect(provider.context.memory[0] == 3)
    #expect(provider.context.memory[11] == 1 | (0x1234 << 8) | (UInt64(1) << 63))
  }
}

@Test func malformedExitMetadataDoesNotBecomeAmbiguousUserState() {
  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    let before = Array(provider.context.memory)
    provider.context.runOutcome = .success(
      ExitRecord(
        reason: .mmio, address: 1, width: 1, write: false, data: 0, registerIndex: 0,
        hypercall: HypercallInfo(kind: .vmcall, immediate: 0)))
    expectStatus(invokeMachineCall(&provider, number: run, [name, 0x2000]), 23)
    #expect(Array(provider.context.memory) == before)
    #expect(provider.context.events == [.lookup, .pinOutput, .run, .unpin])
  }
}

@Test func requestExitRequiresSignalAndReachesTheSameVcpuObject() {
  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    #expect(invokeMachineCall(&provider, number: requestExit, [name]).status == 0)
    #expect(provider.context.events == [.lookup, .request])
  }
  withMachineFixture(kind: TarwinKind.virtualCpu, rights: TarwinRights.manage) { provider, name in
    expectStatus(invokeMachineCall(&provider, number: requestExit, [name]), 4)
    #expect(provider.context.events == [.lookup])
  }
}

@Test func runHandleErrorsPrecedeOutputPinning() {
  withMachineFixture(kind: TarwinKind.virtualCpu) { provider, name in
    expectStatus(invokeMachineCall(&provider, number: run, [name ^ (1 << 20), 0x2000]), 2)
    #expect(provider.context.events == [.lookup])
  }
  withMachineFixture(kind: TarwinKind.virtualMachine) { provider, name in
    expectStatus(invokeMachineCall(&provider, number: run, [name, 0x2000]), 3)
    #expect(provider.context.events == [.lookup])
  }
  withMachineFixture(kind: TarwinKind.virtualCpu, rights: TarwinRights.signal) { provider, name in
    expectStatus(invokeMachineCall(&provider, number: run, [name, 0x2000]), 4)
    #expect(provider.context.events == [.lookup])
  }
}
