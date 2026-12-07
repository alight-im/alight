import TarwinTaskCore
import Testing

private func key(_ low: UInt64) -> ProcessKey128 { ProcessKey128(low: low, high: low + 1) }

private func keys() -> ProcessKeySet {
  ProcessKeySet(ia: key(11), ib: key(21), da: key(31), db: key(41), ga: key(51))
}

private func shadowConfig(
  _ isa: TaskISA, hardwarePresent: Bool = true
) -> ProcessShadowStackConfiguration {
  ProcessShadowStackConfiguration(isa: isa, hardwareShadowStackPresent: hardwarePresent)!
}

private func identity() -> ProcessIdentity {
  ProcessIdentity(
    application: 7, process: 8, team: 9, signingSource: .tessera, developerMode: false,
    isMain: false)
}

private func launchContract(
  _ isa: TaskISA, channel: UInt64 = 55, features: UInt64 = 0,
  shadowHardwarePresent: Bool = true
) -> ProcessLaunchContract {
  let range = SyscallRange(lowerBound: 1, upperBound: 200)!
  return ProcessLaunchContract(
    isa: isa, identity: identity(), entitlements: 0x33, entitlementCeiling: 0xff,
    keys: keys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(isa, hardwarePresent: shadowHardwarePresent),
    syscallRange: range,
    bootstrapChannel: channel, startupHandles: 2,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64, requiredIsaFeatures: features)!
}

private func taggingLaunchContract(
  isa: TaskISA,
  mode: MemoryTaggingMode,
  machinePresent: Bool,
  subject: ProcessMemoryTaggingSubject,
  signingSource: CodeSigningSource = .tessera,
  developerMode: Bool = false,
  entitlements: UInt64 = 0,
  entitlementCeiling: UInt64 = 0
) -> ProcessLaunchContract? {
  let identity = ProcessIdentity(
    application: 7, process: 8, team: 9, signingSource: signingSource,
    developerMode: developerMode, isMain: false)
  return ProcessLaunchContract(
    isa: isa, identity: identity, entitlements: entitlements,
    entitlementCeiling: entitlementCeiling,
    keys: keys(), memoryTagging: mode,
    machineMemoryTaggingPresent: machinePresent, memoryTaggingSubject: subject,
    vscale: 0, shadowStackConfiguration: shadowConfig(isa),
    syscallRange: SyscallRange(lowerBound: 1, upperBound: 200)!,
    bootstrapChannel: 55, startupHandles: 0,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64)
}

private func entryImage(_ isa: TaskISA) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 32)
  func put32(_ offset: Int, _ value: UInt32) {
    bytes[offset] = UInt8(truncatingIfNeeded: value)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }
  put32(12, FirstEntryValidation.tag)
  switch isa {
  case .aarch64: put32(16, 0xd503_245f)
  case .x64:
    bytes[11] = 0xb8
    bytes[16] = 0xf3
    bytes[17] = 0x0f
    bytes[18] = 0x1e
    bytes[19] = 0xfa
  case .rv64: put32(16, 0xe764_3017)
  }
  return bytes
}

private func startupAuthorityBytes() -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: StartupMessageContract.headerByteCount + 16)
  func put32(_ value: UInt32, at offset: Int) {
    bytes[offset] = UInt8(truncatingIfNeeded: value)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }
  func put64(_ value: UInt64, at offset: Int) {
    put32(UInt32(truncatingIfNeeded: value), at: offset)
    put32(UInt32(truncatingIfNeeded: value >> 32), at: offset + 4)
  }
  put32(StartupMessageContract.magic, at: 0)
  put32(StartupMessageContract.version, at: 4)
  put32(2, at: 8)
  put64(7, at: 16)
  put64(8, at: 24)
  put64(22, at: 32)
  put32(9, at: 48)
  put32(0, at: 52)
  put32(10, at: 56)
  put32(1, at: 60)
  return bytes
}

private func withStartupAuthorityEvidence<T>(
  bytes: [UInt8], _ body: (StartupMessageEvidence?) -> T
) -> T {
  let handles: [UInt64] = [101, 102]
  return bytes.withUnsafeBytes { raw in
    handles.withUnsafeBufferPointer { handleBuffer in
      body(StartupMessageEvidence(bytes: raw, handles: handleBuffer))
    }
  }
}

private func withStartupAuthorityEvidence<T>(_ body: (StartupMessageEvidence?) -> T) -> T {
  withStartupAuthorityEvidence(bytes: startupAuthorityBytes(), body)
}

extension ProcessLaunchValidation {
  static func validateMainThread(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessagePresent: Bool,
    handlesInMessage: UInt32
  ) -> Bool {
    guard startupMessagePresent, handlesInMessage == contract.startupHandles else {
      return validateMainThread(
        contract: contract, job: 22, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable, startupMessage: nil)
    }
    return withStartupAuthorityEvidence { evidence in
      validateMainThread(
        contract: contract, job: 22, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable, startupMessage: evidence)
    }
  }

  static func aarch64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessagePresent: Bool,
    handlesInMessage: UInt32,
    processKeysInstalled: Bool,
    guardedControlStack: Bool
  ) -> AArch64FirstEntryFrame? {
    guard startupMessagePresent, handlesInMessage == contract.startupHandles else {
      return aarch64Frame(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable, startupMessage: nil, job: 22,
        processKeysInstalled: processKeysInstalled, guardedControlStack: guardedControlStack)
    }
    return withStartupAuthorityEvidence { evidence in
      aarch64Frame(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable, startupMessage: evidence, job: 22,
        processKeysInstalled: processKeysInstalled, guardedControlStack: guardedControlStack)
    }
  }

  static func x64Frame(
    contract: ProcessLaunchContract,
    executableRX: UnsafeRawBufferPointer,
    executableBase: UInt64,
    entryOffset: Int,
    entryAddress: UInt64,
    mainThread: ThreadCreateContract,
    channelInHandleTable: UInt64,
    startupMessagePresent: Bool,
    handlesInMessage: UInt32,
    ibtActive: Bool,
    shadowStackActive: Bool
  ) -> X64FirstEntryFrame? {
    guard startupMessagePresent, handlesInMessage == contract.startupHandles else {
      return x64Frame(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable, startupMessage: nil, job: 22,
        ibtActive: ibtActive, shadowStackActive: shadowStackActive)
    }
    return withStartupAuthorityEvidence { evidence in
      x64Frame(
        contract: contract, executableRX: executableRX, executableBase: executableBase,
        entryOffset: entryOffset, entryAddress: entryAddress, mainThread: mainThread,
        channelInHandleTable: channelInHandleTable, startupMessage: evidence, job: 22,
        ibtActive: ibtActive, shadowStackActive: shadowStackActive)
    }
  }
}

private func threadContract(_ isa: TaskISA, entry: UInt64 = 0x20_0000, argument: UInt64 = 55) -> ThreadCreateContract {
  let page = isa.pageSize
  let base = page * 16
  let stackBytes = page * 8
  let top = base + stackBytes
  let sp = isa == .x64 ? top - 8 : top
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: entry, argument: argument, stackPointer: sp, tcb: top,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func policy(
  memory: UInt64 = 1_000_000,
  processes: UInt32 = 8,
  cpuPpb: UInt64 = 1_000_000_000,
  cpuWindow: UInt64 = 1_000,
  entitlements: UInt64 = .max,
  kill: Bool = false,
  denials: UInt32 = 0,
  realtimePpb: UInt64 = .max
) -> JobPolicy {
  JobPolicy(
    memoryLimit: memory, jetsamBand: 3, qosCeiling: 5, cpuLimitPpb: cpuPpb,
    cpuWindowNS: cpuWindow, ioCeiling: 5, maximumProcesses: processes,
    maximumThreadsPerProcess: 4, maximumHandlesPerProcess: 8,
    entitlementCeiling: entitlements, killOnClose: kill, denials: denials,
    realtimeLimitPpb: realtimePpb)!
}

private func withJobTable(_ body: (inout JobTable) throws -> Void) throws {
  var storage = [JobSlot](repeating: JobSlot(), count: 16)
  try storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    try body(&table)
  }
}

@Test func firstEntryValidationUsesExactArchitecturalBytes() {
  for isa in [TaskISA.aarch64, .x64, .rv64] {
    var bytes = entryImage(isa)
    #expect(bytes.withUnsafeBytes {
      FirstEntryValidation.validate(isa: isa, executableRX: $0, entryOffset: 16)
    })
    bytes[19] ^= 1
    #expect(bytes.withUnsafeBytes {
      !FirstEntryValidation.validate(isa: isa, executableRX: $0, entryOffset: 16)
    })
    bytes = entryImage(isa)
    #expect(bytes.withUnsafeBytes {
      !FirstEntryValidation.validate(isa: isa, executableRX: $0, entryOffset: 8)
    })
    bytes[14] ^= 1
    #expect(bytes.withUnsafeBytes {
      !FirstEntryValidation.validate(isa: isa, executableRX: $0, entryOffset: 16)
    })
  }
}

@Test func firstEntryFramesCarryOnlyTheBootstrapAuthority() {
  let shadowProof = UserShadowStackProof(
    bytes: 16 * 1024, privateToThread: true, guardBelow: true, guardAbove: true)!
  let aarch64 = AArch64FirstEntryFrame(
    entry: 0x1000, channel: 55, stack: 0x2000, tcb: 0x3000,
    processKeysInstalled: true, guardedControlStack: true,
    userShadowStack: shadowProof)!
  #expect(aarch64.generalRegisters[0] == 55)
  for i in 1..<31 { #expect(aarch64.generalRegisters[i] == 0) }
  #expect(aarch64.zeroedFloatingPointAndVectorState)
  #expect(aarch64.userShadowStack == shadowProof)
  #expect(AArch64FirstEntryFrame(
    entry: 0x1000, channel: 0, stack: 0x2000, tcb: 0x3000,
    processKeysInstalled: true, guardedControlStack: true,
    userShadowStack: shadowProof) == nil)
  #expect(AArch64FirstEntryFrame(
    entry: 0x1000, channel: 55, stack: 0x2000, tcb: 0x3000,
    processKeysInstalled: false, guardedControlStack: true,
    userShadowStack: shadowProof) == nil)

  let x64 = X64FirstEntryFrame(
    entry: 0x1000, channel: 55, stack: 0x2008, tcb: 0x3000,
    ibtActive: true, shadowStackActive: true,
    userShadowStack: shadowProof)!
  #expect(x64.rdi == 55 && x64.rsp == 0x2008 && x64.fsBase == 0x3000)
  #expect(x64.zeroedGeneralRegisters && x64.zeroedFloatingPointAndVectorState)
  #expect(x64.userShadowStack == shadowProof)
  #expect(X64FirstEntryFrame(
    entry: 0x1000, channel: 55, stack: 0x2000, tcb: 0x3000,
    ibtActive: true, shadowStackActive: true,
    userShadowStack: shadowProof) == nil)

  let rv = Rv64FirstEntryFrame(
    entry: 0x1000, channel: 55, stack: 0x2000, tcb: 0x3000,
    zicfilpActive: true, zicfissActive: true,
    userShadowStack: shadowProof)!
  #expect(rv.t2 == UInt64(bitPattern: Int64(Int32(bitPattern: 0xe764_3000))))
  #expect(rv.zeroedGeneralRegisters && rv.zeroedFloatingPointAndVectorState)
  #expect(rv.userShadowStack == shadowProof)
  #expect(Rv64FirstEntryFrame(
    entry: 0x1000, channel: 55, stack: 0x2000, tcb: 0x3000,
    zicfilpActive: false, zicfissActive: true,
    userShadowStack: shadowProof) == nil)
}

@Test func processKeysAreKernelGeneratedAndWeakEntropyIsRefused() {
  var stream = (1...10).map(UInt64.init).makeIterator()
  let generated = ProcessKeySet.generate { stream.next() }
  #expect(generated?.ia == ProcessKey128(low: 1, high: 2))
  #expect(generated?.ib == ProcessKey128(low: 3, high: 4))
  #expect(generated?.da == ProcessKey128(low: 5, high: 6))
  #expect(generated?.db == ProcessKey128(low: 7, high: 8))
  #expect(generated?.ga == ProcessKey128(low: 9, high: 10))
  #expect(ProcessKeySet.generate { nil } == nil)
  #expect(ProcessKeySet.generate { UInt64(0) } == nil)
  // Constant nonzero entropy must not become five copied signing keys.
  #expect(ProcessKeySet.generate { UInt64(1) } == nil)
}

@Test func processShadowStackConfigurationIsMachineEvidenceNotAPreference() {
  #expect(ProcessShadowStackConfiguration(isa: .x64, hardwareShadowStackPresent: false) == nil)
  #expect(ProcessShadowStackConfiguration(isa: .rv64, hardwareShadowStackPresent: false) == nil)
  #expect(shadowConfig(.x64).userShadowStackActive)
  #expect(shadowConfig(.rv64).userShadowStackActive)
  #expect(!shadowConfig(.aarch64, hardwarePresent: false).userShadowStackActive)
  #expect(shadowConfig(.aarch64, hardwarePresent: true).userShadowStackActive)

  let range = SyscallRange(lowerBound: 1, upperBound: 200)!
  #expect(ProcessLaunchContract(
    isa: .x64, identity: identity(), entitlements: 0, entitlementCeiling: 0,
    keys: keys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(.aarch64), syscallRange: range,
    bootstrapChannel: 55, startupHandles: 0,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64) == nil)
}

@Test func launchMemoryTaggingIsMachineAndSubjectEvidence() {
  for subject in [ProcessMemoryTaggingSubject.application, .system, .driver, .development] {
    #expect(MemoryTaggingMode.required(
      isa: .aarch64, machineMemoryTaggingPresent: false, subject: subject) == .disabled)
    #expect(MemoryTaggingMode.required(
      isa: .x64, machineMemoryTaggingPresent: true, subject: subject) == .disabled)
    #expect(MemoryTaggingMode.required(
      isa: .rv64, machineMemoryTaggingPresent: true, subject: subject) == .disabled)
  }
  #expect(MemoryTaggingMode.required(
    isa: .aarch64, machineMemoryTaggingPresent: true, subject: .application) == .asymmetric)
  for subject in [ProcessMemoryTaggingSubject.system, .driver, .development] {
    #expect(MemoryTaggingMode.required(
      isa: .aarch64, machineMemoryTaggingPresent: true, subject: subject) == .synchronous)
  }
}

@Test func launchRejectsMemoryTaggingModeWithoutExactEvidence() {
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .asymmetric, machinePresent: true, subject: .application) != nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .system) != nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .driver) != nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .development,
    signingSource: .developer, developerMode: true) != nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .disabled, machinePresent: false, subject: .system) != nil)

  // The caller cannot choose a weaker or stronger mode than the machine and
  // launch subject prove. In particular, an MTE machine never makes tagging
  // optional, and non-aarch64 machine evidence cannot invent the feature.
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .disabled, machinePresent: true, subject: .application) == nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .application) == nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .asymmetric, machinePresent: true, subject: .driver) == nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .asymmetric, machinePresent: false, subject: .application) == nil)
  #expect(taggingLaunchContract(
    isa: .x64, mode: .synchronous, machinePresent: true, subject: .driver) == nil)
  #expect(taggingLaunchContract(
    isa: .rv64, mode: .asymmetric, machinePresent: true, subject: .application) == nil)

  // Development evidence is a developer-certificate signing fact, not merely
  // the machine's developer mode: a release system process remains a system
  // process in developer mode, while a developer-signed development build is both
  // required to be in developer mode and classified exactly as development.
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .development,
    signingSource: .developer, developerMode: true) != nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .system,
    developerMode: true) != nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .development,
    signingSource: .developer) == nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .development) == nil)
  #expect(taggingLaunchContract(
    isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .system,
    signingSource: .developer, developerMode: true) == nil)
}

@Test func memoryTaggingModeIsImmutableRestoreState() {
  let launch = taggingLaunchContract(
    isa: .aarch64, mode: .asymmetric, machinePresent: true, subject: .application)!
  let thread = threadContract(.aarch64)
  let runtime = ThreadRuntimeState(
    isa: .aarch64, tcb: thread.tcb, availableUnits: [])!
  let restore = MachineContextRestoreContract(
    process: launch, thread: thread, runtime: runtime)
  #expect(restore?.accessControl.memoryTagging == .asymmetric)
  #expect(restore?.processInstall(after: nil) == .installProcessState)

  // Reusing the process identity with another copy of immutable tagging state
  // is corruption evidence, not a benign same-process thread switch.
  if let restore {
    let divergent = ProcessAccessControlState(contract: taggingLaunchContract(
      isa: .aarch64, mode: .synchronous, machinePresent: true, subject: .driver)!)
    #expect(restore.processInstall(after: divergent) == nil)
  }
}

@Test func memoryTaggingAdmissionValidationAtScale() {
  measureKernelOperations {
    var admitted = 0
    for index in 0..<4096 {
      let application = index & 1 == 0
      let contract = taggingLaunchContract(
        isa: .aarch64,
        mode: application ? .asymmetric : .synchronous,
        machinePresent: true,
        subject: application ? .application : .driver)
      if contract != nil { admitted += 1 }
    }
    #expect(admitted == 4096)
  }
}

@Test func firstEntryShadowActivationIsBoundToProcessConfiguration() {
  let image = entryImage(.aarch64)
  let thread = threadContract(.aarch64)
  let withoutGCS = launchContract(.aarch64, shadowHardwarePresent: false)
  let inactive = image.withUnsafeBytes {
    ProcessLaunchValidation.aarch64Frame(
      contract: withoutGCS, executableRX: $0, executableBase: 0x1f_fff0,
      entryOffset: 16, entryAddress: 0x20_0000, mainThread: thread,
      channelInHandleTable: withoutGCS.bootstrapChannel,
      startupMessagePresent: true, handlesInMessage: withoutGCS.startupHandles,
      processKeysInstalled: true, guardedControlStack: false)
  }
  #expect(inactive?.guardedControlStack == false)
  let forgedActive = image.withUnsafeBytes {
    ProcessLaunchValidation.aarch64Frame(
      contract: withoutGCS, executableRX: $0, executableBase: 0x1f_fff0,
      entryOffset: 16, entryAddress: 0x20_0000, mainThread: thread,
      channelInHandleTable: withoutGCS.bootstrapChannel,
      startupMessagePresent: true, handlesInMessage: withoutGCS.startupHandles,
      processKeysInstalled: true, guardedControlStack: true)
  }
  #expect(forgedActive == nil)

  let withGCS = launchContract(.aarch64, shadowHardwarePresent: true)
  let missingActive = image.withUnsafeBytes {
    ProcessLaunchValidation.aarch64Frame(
      contract: withGCS, executableRX: $0, executableBase: 0x1f_fff0,
      entryOffset: 16, entryAddress: 0x20_0000, mainThread: thread,
      channelInHandleTable: withGCS.bootstrapChannel,
      startupMessagePresent: true, handlesInMessage: withGCS.startupHandles,
      processKeysInstalled: true, guardedControlStack: false)
  }
  #expect(missingActive == nil)

  let x64Image = entryImage(.x64)
  let x64Thread = threadContract(.x64)
  let x64Process = launchContract(.x64)
  let x64Inactive = x64Image.withUnsafeBytes {
    ProcessLaunchValidation.x64Frame(
      contract: x64Process, executableRX: $0, executableBase: 0x1f_fff0,
      entryOffset: 16, entryAddress: 0x20_0000, mainThread: x64Thread,
      channelInHandleTable: x64Process.bootstrapChannel,
      startupMessagePresent: true, handlesInMessage: x64Process.startupHandles,
      ibtActive: true, shadowStackActive: false)
  }
  #expect(x64Inactive == nil)
}

@Test func frameConstructionConsumesTheExactStartupMessageEvidence() {
  let contract = launchContract(.x64)
  let image = entryImage(.x64)
  let thread = threadContract(.x64)
  let valid = withStartupAuthorityEvidence { evidence in
    image.withUnsafeBytes {
      ProcessLaunchValidation.x64Frame(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0,
        entryOffset: 16, entryAddress: 0x20_0000,
        mainThread: thread, channelInHandleTable: contract.bootstrapChannel,
        startupMessage: evidence, job: 22,
        ibtActive: true, shadowStackActive: true)
    }
  }
  #expect(valid != nil)
  let wrongJob = withStartupAuthorityEvidence { evidence in
    image.withUnsafeBytes {
      ProcessLaunchValidation.x64Frame(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0,
        entryOffset: 16, entryAddress: 0x20_0000,
        mainThread: thread, channelInHandleTable: contract.bootstrapChannel,
        startupMessage: evidence, job: 23,
        ibtActive: true, shadowStackActive: true)
    }
  }
  #expect(wrongJob == nil)

  var forgedBytes = startupAuthorityBytes()
  forgedBytes[0] ^= 1
  let forged = withStartupAuthorityEvidence(bytes: forgedBytes) { evidence in
    image.withUnsafeBytes {
      ProcessLaunchValidation.x64Frame(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0,
        entryOffset: 16, entryAddress: 0x20_0000,
        mainThread: thread, channelInHandleTable: contract.bootstrapChannel,
        startupMessage: evidence, job: 22,
        ibtActive: true, shadowStackActive: true)
    }
  }
  #expect(forged == nil)
}

@Test func launchRequiresLaunchResourceAndFreshKernelObjects() {
  let range = SyscallRange(lowerBound: 1, upperBound: 200)!
  #expect(ProcessLaunchContract(
    isa: .x64, identity: identity(), entitlements: 0x33, entitlementCeiling: 0xff,
    keys: keys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(.x64), syscallRange: range,
    bootstrapChannel: 55, startupHandles: 2,
    launchResource: 0, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64) == nil)
  #expect(ProcessLaunchContract(
    isa: .x64, identity: identity(), entitlements: 0x33, entitlementCeiling: 0xff,
    keys: keys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(.x64), syscallRange: range,
    bootstrapChannel: 55, startupHandles: 2,
    launchResource: 77, addressSpace: 0, handleTable: 62,
    processHandle: 63, launcherChannel: 64) == nil)

  let zero = ProcessKey128(low: 0, high: 0)
  let zeroKeys = ProcessKeySet(ia: zero, ib: zero, da: zero, db: zero, ga: zero)
  #expect(ProcessLaunchContract(
    isa: .aarch64, identity: identity(), entitlements: 0x33, entitlementCeiling: 0xff,
    keys: zeroKeys, memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(.aarch64), syscallRange: range,
    bootstrapChannel: 55, startupHandles: 2,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64) == nil)
  let copied = key(7)
  let copiedKeys = ProcessKeySet(ia: copied, ib: copied, da: copied, db: copied, ga: copied)
  #expect(ProcessLaunchContract(
    isa: .aarch64, identity: identity(), entitlements: 0x33, entitlementCeiling: 0xff,
    keys: copiedKeys, memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(.aarch64), syscallRange: range,
    bootstrapChannel: 55, startupHandles: 2,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64) == nil)
}

@Test func launchValidationRunsBeforeMainThreadBecomesRunnable() {
  for isa in [TaskISA.aarch64, .x64, .rv64] {
    let contract = launchContract(isa)
    let image = entryImage(isa)
    let thread = threadContract(isa)
    let valid = image.withUnsafeBytes {
      ProcessLaunchValidation.validateMainThread(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0, entryOffset: 16,
        entryAddress: 0x20_0000, mainThread: thread,
        channelInHandleTable: contract.bootstrapChannel,
        startupMessagePresent: true, handlesInMessage: contract.startupHandles)
    }
    #expect(valid)
    let mismatchedThread = threadContract(isa, entry: 0x30_0000)
    let wrongAddress = image.withUnsafeBytes {
      ProcessLaunchValidation.validateMainThread(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0, entryOffset: 16,
        entryAddress: 0x30_0000, mainThread: mismatchedThread,
        channelInHandleTable: contract.bootstrapChannel,
        startupMessagePresent: true, handlesInMessage: contract.startupHandles)
    }
    #expect(!wrongAddress)
    let wrongArgument = image.withUnsafeBytes {
      ProcessLaunchValidation.validateMainThread(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0, entryOffset: 16,
        entryAddress: 0x20_0000, mainThread: threadContract(isa, argument: 99),
        channelInHandleTable: contract.bootstrapChannel,
        startupMessagePresent: true, handlesInMessage: contract.startupHandles)
    }
    #expect(!wrongArgument)
    var started = thread
    let didStart = started.start()
    #expect(didStart)
    let refused = image.withUnsafeBytes {
      ProcessLaunchValidation.validateMainThread(
        contract: contract, executableRX: $0, executableBase: 0x1f_fff0, entryOffset: 16,
        entryAddress: 0x20_0000, mainThread: started,
        channelInHandleTable: contract.bootstrapChannel,
        startupMessagePresent: true, handlesInMessage: contract.startupHandles)
    }
    #expect(!refused)
  }

  let contract = launchContract(.x64)
  let image = entryImage(.x64)
  let thread = threadContract(.x64)
  let frame = image.withUnsafeBytes {
    ProcessLaunchValidation.x64Frame(
      contract: contract, executableRX: $0, executableBase: 0x1f_fff0,
      entryOffset: 16, entryAddress: 0x20_0000,
      mainThread: thread, channelInHandleTable: contract.bootstrapChannel,
      startupMessagePresent: true, handlesInMessage: contract.startupHandles,
      ibtActive: true, shadowStackActive: true)
  }
  #expect(frame?.rdi == contract.bootstrapChannel)
  #expect(frame?.rsp == thread.stackPointer)
  #expect(frame?.fsBase == thread.tcb)
  #expect(frame?.userShadowStack == thread.userShadowStack)
  let noAuthorityFrame = image.withUnsafeBytes {
    ProcessLaunchValidation.x64Frame(
      contract: contract, executableRX: $0, executableBase: 0x1f_fff0,
      entryOffset: 16, entryAddress: 0x20_0000,
      mainThread: thread, channelInHandleTable: contract.bootstrapChannel,
      startupMessagePresent: false, handlesInMessage: contract.startupHandles,
      ibtActive: true, shadowStackActive: true)
  }
  #expect(noAuthorityFrame == nil)
}

@Test func startupAuthorityRequiresChannelAndStartupMessage() {
  let contract = launchContract(.x64)
  #expect(ProcessLaunchValidation.validateStartupAuthority(
    contract: contract, channelInHandleTable: contract.bootstrapChannel,
    startupMessagePresent: true, handlesInMessage: 2))
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: contract, channelInHandleTable: 0,
    startupMessagePresent: true, handlesInMessage: 2))
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: contract, channelInHandleTable: contract.bootstrapChannel,
    startupMessagePresent: false, handlesInMessage: 2))
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: contract, channelInHandleTable: contract.bootstrapChannel,
    startupMessagePresent: true, handlesInMessage: 1))
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: contract, channelInHandleTable: contract.bootstrapChannel,
    startupMessagePresent: true, handlesInMessage: 65))

  let range = SyscallRange(lowerBound: 1, upperBound: 200)!
  let empty = ProcessLaunchContract(
    isa: .x64, identity: identity(), entitlements: 0x33, entitlementCeiling: 0xff,
    keys: keys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: shadowConfig(.x64), syscallRange: range,
    bootstrapChannel: 55, startupHandles: 0,
    launchResource: 77, addressSpace: 61, handleTable: 62,
    processHandle: 63, launcherChannel: 64)!
  // An ordinary Launcher-created process is not a system process merely
  // because its Startup message is absent. Absence is valid only for the
  // early system-process shape: every entitlement, system tagging evidence,
  // zero handles and no phantom handle count.
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: empty, channelInHandleTable: 55,
    startupMessagePresent: false, handlesInMessage: 0))

  let system = taggingLaunchContract(
    isa: .x64, mode: .disabled, machinePresent: false, subject: .system,
    entitlements: .max, entitlementCeiling: .max)!
  #expect(ProcessLaunchValidation.validateStartupAuthority(
    contract: system, channelInHandleTable: system.bootstrapChannel,
    startupMessagePresent: false, handlesInMessage: 0))
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: system, channelInHandleTable: system.bootstrapChannel,
    startupMessagePresent: false, handlesInMessage: 1))

  let fullyEntitledApplication = taggingLaunchContract(
    isa: .x64, mode: .disabled, machinePresent: false, subject: .application,
    entitlements: .max, entitlementCeiling: .max)!
  #expect(!ProcessLaunchValidation.validateStartupAuthority(
    contract: fullyEntitledApplication,
    channelInHandleTable: fullyEntitledApplication.bootstrapChannel,
    startupMessagePresent: false, handlesInMessage: 0))
}

@Test func startupAuthorityValidationAtScale() {
  let ordinary = launchContract(.x64)
  let system = taggingLaunchContract(
    isa: .x64, mode: .disabled, machinePresent: false, subject: .system,
    entitlements: .max, entitlementCeiling: .max)!
  measureKernelOperations {
    var accepted = 0
    for index in 0..<4096 {
      let earlySystem = index & 1 == 0
      let valid = ProcessLaunchValidation.validateStartupAuthority(
        contract: earlySystem ? system : ordinary,
        channelInHandleTable: earlySystem ? system.bootstrapChannel : ordinary.bootstrapChannel,
        startupMessagePresent: !earlySystem,
        handlesInMessage: earlySystem ? 0 : ordinary.startupHandles)
      if valid { accepted += 1 }
    }
    #expect(accepted == 4096)
  }
}

@Test func threadCreateEnforcesStacksGuardsAlignmentAndSuspendedStart() {
  for isa in [TaskISA.aarch64, .x64, .rv64] {
    var thread = threadContract(isa)
    #expect(thread.phase == .suspended)
    #expect(thread.shadowStackBytes >= 16 * 1024)
    #expect(thread.shadowStackBytes * 8 >= thread.userStackBytes)
    #expect(thread.kernelStackBytes == (isa == .aarch64 ? 32 * 1024 : 24 * 1024))
    #expect(thread.kernelShadowStackBytes != 0)
    let firstStart = thread.start()
    let secondStart = thread.start()
    #expect(firstStart)
    #expect(!secondStart)
  }

  let isa = TaskISA.x64
  let good = threadContract(isa)
  #expect(ThreadCreateContract(
    isa: isa, entry: good.entry, argument: 0, stackPointer: good.stackPointer, tcb: good.tcb,
    userStackBase: good.userStackBase, userStackBytes: good.userStackBytes,
    userGuardBytes: 32 * 1024, userGuardBelow: true, shadowStackBytes: good.shadowStackBytes,
    shadowGuardBelow: true, shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: good.kernelStackBytes,
    kernelGuardBelow: true, kernelShadowStackBytes: 4096) == nil)
  #expect(ThreadCreateContract(
    isa: isa, entry: good.entry, argument: 0, stackPointer: good.stackPointer, tcb: good.tcb,
    userStackBase: good.userStackBase, userStackBytes: good.userStackBytes,
    userGuardBytes: good.userGuardBytes, userGuardBelow: false, shadowStackBytes: good.shadowStackBytes,
    shadowGuardBelow: true, shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: good.kernelStackBytes,
    kernelGuardBelow: true, kernelShadowStackBytes: 4096) == nil)
  #expect(ThreadCreateContract(
    isa: isa, entry: good.entry, argument: 0, stackPointer: good.stackPointer, tcb: good.tcb,
    userStackBase: 32 * 1024, userStackBytes: good.userStackBytes,
    userGuardBytes: good.userGuardBytes, userGuardBelow: true, shadowStackBytes: good.shadowStackBytes,
    shadowGuardBelow: true, shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: good.kernelStackBytes,
    kernelGuardBelow: true, kernelShadowStackBytes: 4096) == nil)
  #expect(ThreadCreateContract(
    isa: isa, entry: good.entry, argument: 0, stackPointer: good.stackPointer, tcb: good.tcb,
    userStackBase: good.userStackBase, userStackBytes: good.userStackBytes,
    userGuardBytes: good.userGuardBytes, userGuardBelow: true, shadowStackBytes: good.shadowStackBytes,
    shadowGuardBelow: true, shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: good.kernelStackBytes,
    kernelGuardBelow: true, kernelShadowStackBytes: 0) == nil)
  #expect(ThreadCreateContract(
    isa: isa, entry: good.entry, argument: 0, stackPointer: good.stackPointer, tcb: good.tcb,
    userStackBase: good.userStackBase, userStackBytes: good.userStackBytes,
    userGuardBytes: good.userGuardBytes, userGuardBelow: true, shadowStackBytes: good.shadowStackBytes,
    shadowGuardBelow: true, shadowGuardAbove: true, userShadowStackPrivate: false,
    kernelStackBytes: good.kernelStackBytes,
    kernelGuardBelow: true, kernelShadowStackBytes: 4096) == nil)
}

@Test func launchRecordsRequiredIsaFeaturesForPlacementConfinement() throws {
  #expect(launchContract(.aarch64).requiredIsaFeatures == 0)
  #expect(launchContract(.x64, features: 0x21).requiredIsaFeatures == 0x21)
  #expect(launchContract(.rv64, features: .max).requiredIsaFeatures == .max)
}

@Test func jobRealtimeCapIsInheritedAndTightestWins() throws {
  try withJobTable { table in
    let root = table.createRoot(id: 1, policy: policy(realtimePpb: 600_000_000))
    let rootCap = table.realtimeLimitPpb(for: 1)
    let widened = table.createJob(parent: 1, id: 2, policy: policy(realtimePpb: 700_000_000))
    let narrowed = table.createJob(parent: 1, id: 2, policy: policy(realtimePpb: 400_000_000))
    let childCap = table.realtimeLimitPpb(for: 2)
    let unlimitedGrandchild = table.createJob(parent: 2, id: 3, policy: policy(realtimePpb: .max))
    let grandchildCap = table.realtimeLimitPpb(for: 3)
    let defaulted = table.createJob(parent: 2, id: 4, policy: policy(realtimePpb: 100_000_000))
    let defaultedCap = table.realtimeLimitPpb(for: 4)
    let missingCap = table.realtimeLimitPpb(for: 99)
    #expect(root)
    #expect(rootCap == 600_000_000)
    #expect(!widened)
    #expect(narrowed)
    #expect(childCap == 400_000_000)
    #expect(!unlimitedGrandchild)
    #expect(grandchildCap == nil)
    #expect(defaulted)
    #expect(defaultedCap == 100_000_000)
    #expect(missingCap == nil)
  }
}

@Test func jobTreeEnforcesInheritedCeilingsAndAccounting() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy(memory: 1_000, processes: 3, entitlements: 0xff))
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy(memory: 500, processes: 2, entitlements: 0x0f))
    let tooMuchMemory = table.createJob(parent: 1, id: 3, policy: policy(memory: 1_001, processes: 2, entitlements: 0x0f))
    let excessEntitlement = table.createJob(parent: 2, id: 4, policy: policy(memory: 500, processes: 2, entitlements: 0x10))
    let narrowerGrandchild = table.createJob(parent: 2, id: 5, policy: policy(memory: 250, processes: 1, entitlements: 0x08))
    #expect(rootCreated)
    #expect(childCreated)
    #expect(!tooMuchMemory)
    #expect(!excessEntitlement)
    #expect(narrowerGrandchild)
    let descendant = table.isDescendant(2, of: 1)
    let reverseDescendant = table.isDescendant(1, of: 2)
    #expect(descendant)
    #expect(!reverseDescendant)
    let firstProcess = table.addProcess(to: 2, initialFootprint: 300)
    let overMemory = table.addProcess(to: 2, initialFootprint: 201)
    let grown = table.growFootprint(of: 2, by: 100)
    let overgrown = table.growFootprint(of: 2, by: 101)
    #expect(firstProcess)
    #expect(!overMemory)
    #expect(grown)
    #expect(!overgrown)
    let allowedEntitlements = table.allowsEntitlements(in: 2, entitlements: 0x0f)
    let excessEntitlements = table.allowsEntitlements(in: 2, entitlements: 0x10)
    let canCreateThread = table.canCreateThread(in: 2, existingThreadsInProcess: 3)
    let tooManyThreads = table.canCreateThread(in: 2, existingThreadsInProcess: 4)
    let canInstallHandle = table.canInstallHandle(in: 2, existingHandlesInProcess: 7)
    let tooManyHandles = table.canInstallHandle(in: 2, existingHandlesInProcess: 8)
    #expect(allowedEntitlements)
    #expect(!excessEntitlements)
    #expect(canCreateThread)
    #expect(!tooManyThreads)
    #expect(canInstallHandle)
    #expect(!tooManyHandles)
    let removed = table.removeProcess(from: 2, finalFootprint: 400)
    let removeAgain = table.removeProcess(from: 2, finalFootprint: 1)
    #expect(removed)
    #expect(!removeAgain)
  }
}

@Test func jobPolicyTighteningIsMonotonicAndUsesEffectiveAncestry() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy(memory: 1_000, processes: 4, realtimePpb: 600_000_000))
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy(memory: 600, processes: 3, realtimePpb: 500_000_000))
    #expect(rootCreated)
    #expect(childCreated)

    let original = table.policy(of: 2)
    let loosened = table.tightenPolicy(of: 2, to: policy(memory: 700, processes: 3, realtimePpb: 500_000_000))
    #expect(loosened == .loosened)
    #expect(table.policy(of: 2) == original)

    if let original {
      let unchanged = table.tightenPolicy(of: 2, to: original)
      #expect(unchanged == .unchanged)
    }
    let missing = table.tightenPolicy(of: 99, to: policy())
    #expect(missing == .missing)

    let tightenedChild = policy(memory: 600, processes: 2, realtimePpb: 400_000_000)
    let childTightened = table.tightenPolicy(of: 2, to: tightenedChild)
    #expect(childTightened == .tightened)
    #expect(table.policy(of: 2) == tightenedChild)

    let processAdded = table.addProcess(to: 2, initialFootprint: 500)
    #expect(processAdded)
    let tightenedRoot = policy(memory: 400, processes: 2, realtimePpb: 300_000_000)
    let rootTightened = table.tightenPolicy(of: 1, to: tightenedRoot)
    #expect(rootTightened == .tightened)

    // The child still stores a 600-byte ceiling, but the root now offers only
    // 400. Creation and replacement beneath the child must use that effective
    // ancestry ceiling rather than reviving the wider stored descendant cap.
    let grandchildCreated = table.createJob(parent: 2, id: 3, policy: policy(memory: 500, processes: 1, realtimePpb: 250_000_000))
    let widerThanEffectiveRoot = table.tightenPolicy(of: 2, to: policy(memory: 500, processes: 2, realtimePpb: 250_000_000))
    let growthAfterTightening = table.growFootprint(of: 2, by: 1)
    #expect(!grandchildCreated)
    #expect(widerThanEffectiveRoot == .loosened)
    #expect(!growthAfterTightening)

    let narrowedToEffectiveRoot = policy(memory: 400, processes: 2, realtimePpb: 250_000_000)
    let narrowedToRoot = table.tightenPolicy(of: 2, to: narrowedToEffectiveRoot)
    #expect(narrowedToRoot == .tightened)
    #expect(table.policy(of: 2) == narrowedToEffectiveRoot)

    // killOnClose is a one-way protective axis: false-to-true tightens, but
    // true-to-false would silently expose member processes after the fact.
    let withKill = policy(memory: 400, processes: 2, kill: true, realtimePpb: 250_000_000)
    let killTightened = table.tightenPolicy(of: 2, to: withKill)
    let killLoosened = table.tightenPolicy(of: 2, to: narrowedToEffectiveRoot)
    #expect(killTightened == .tightened)
    #expect(killLoosened == .loosened)
  }
}

@Test func jobPolicyTighteningAtDeepAncestryDoesNotScanCapacity() {
  var storage = [JobSlot](repeating: JobSlot(), count: 1_024)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: policy())
    #expect(rootCreated)
    var deepest: UInt64 = 1
    var chainFailures = 0
    for id in 2...UInt64(1_024) {
      if !table.createJob(parent: deepest, id: id, policy: policy()) { chainFailures += 1 }
      deepest = id
    }
    #expect(chainFailures == 0)

    var nextMemory: UInt64 = 1_000_000
    var tighteningFailures = 0
    measureKernelOperations {
      nextMemory -= 1
      if table.tightenPolicy(of: deepest, to: policy(memory: nextMemory)) != .tightened
        || table.jobInformation(of: deepest) == nil
        || table.inheritedDenials(in: deepest) == nil
        || !table.chargeKernelMemory(in: deepest, bytes: 1)
        || !table.unchargeKernelMemory(in: deepest, bytes: 1)
      {
        tighteningFailures += 1
      }
    }
    #expect(tighteningFailures == 0)
    #expect(table.policy(of: deepest)?.memoryLimit == nextMemory)
  }
}

@Test func jobPolicyRejectsValuesOutsideArchitecturalPolicyDomains() {
  func make(
    processes: UInt32 = 8, threads: UInt32 = 4, handles: UInt32 = 8,
    jetsamBand: UInt32 = 3, qos: UInt8 = 5, io: UInt8 = 5, denials: UInt32 = 0
  ) -> JobPolicy? {
    JobPolicy(
      memoryLimit: 1_000_000, jetsamBand: jetsamBand, qosCeiling: qos,
      cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000, ioCeiling: io,
      maximumProcesses: processes, maximumThreadsPerProcess: threads,
      maximumHandlesPerProcess: handles, entitlementCeiling: .max,
      killOnClose: false, denials: denials)
  }
  #expect(make(processes: 0) != nil)
  #expect(make(processes: 1_048_576, threads: 65_536, handles: 1_048_576) != nil)
  #expect(make(processes: 1_048_577) == nil)
  #expect(make(threads: 65_537) == nil)
  #expect(make(handles: 1_048_577) == nil)
  #expect(make(jetsamBand: 7) == nil)
  #expect(make(qos: 6) == nil)
  #expect(make(denials: 8) == nil)
}

@Test func zeroProcessJobPolicyIsValidAndAdmitsNoProcess() throws {
  try withJobTable { table in
    #expect(table.createRoot(id: 1, policy: policy()) == true)
    #expect(table.createJob(parent: 1, id: 2, policy: policy(processes: 0)) == true)
    #expect(table.addProcess(to: 2, initialFootprint: 0) == false)
    #expect(table.jobInformation(of: 2)?.processCount == 0)
    #expect(table.jobInformation(of: 2)?.state == .active)
  }
}

@Test func jobDenialsAreInheritedMonotonicAndGateProcessLaunch() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy(denials: JobPolicy.denyNetwork))
    let childCreated = table.createJob(
      parent: 1, id: 2,
      policy: policy(denials: JobPolicy.denyNetwork | JobPolicy.denyJIT))
    let widowedDenialCreate = table.createJob(parent: 2, id: 3, policy: policy(denials: 0))
    #expect(rootCreated)
    #expect(childCreated)
    #expect(!widowedDenialCreate)
    #expect(table.inheritedDenials(in: 2) == JobPolicy.denyNetwork | JobPolicy.denyJIT)

    let removal = table.tightenPolicy(
      of: 2, to: policy(denials: JobPolicy.denyNetwork))
    let additive = table.tightenPolicy(
      of: 2,
      to: policy(denials: JobPolicy.denyNetwork | JobPolicy.denyJIT | JobPolicy.denyLaunch))
    let admittedBeforeLaunchDenial = table.addProcess(to: 1, initialFootprint: 16)
    let refusedByLaunchDenial = table.addProcess(to: 2, initialFootprint: 16)
    #expect(removal == .loosened)
    #expect(additive == .tightened)
    #expect(admittedBeforeLaunchDenial)
    #expect(!refusedByLaunchDenial)
    #expect(table.allowsProcessLaunch(in: 2) == false)
    #expect(table.denialFilteredEntitlements(
      in: 2, requesting: 0x3f, networkMask: 0x30, dynamicCodeBit: 0x1) == 0x0e)
  }
}

@Test func jobInformationUsesDirectCountsAndRecursiveResources() throws {
  try withJobTable { table in
    #expect(table.createRoot(id: 1, policy: policy()) == true)
    #expect(table.createJob(parent: 1, id: 2, policy: policy()) == true)
    #expect(table.createJob(parent: 2, id: 3, policy: policy()) == true)
    #expect(table.addProcess(to: 2, initialFootprint: 100) == true)
    #expect(table.addProcess(to: 3, initialFootprint: 200) == true)
    #expect(table.consumeCPU(in: 3, runtime: 30, now: 10) == true)

    let root = table.jobInformation(of: 1)
    let child = table.jobInformation(of: 2)
    let grandchild = table.jobInformation(of: 3)
    #expect(root?.processCount == 0)
    #expect(root?.childJobCount == 1)
    #expect(root?.residentBytes == 300)
    #expect(root?.cpuTime == 30)
    #expect(child?.processCount == 1)
    #expect(child?.childJobCount == 1)
    #expect(child?.residentBytes == 300)
    #expect(grandchild?.processCount == 1)
    #expect(grandchild?.childJobCount == 0)
    #expect(grandchild?.residentBytes == 200)
    #expect(grandchild?.state == .active)

    #expect(table.kill(3) == .changed)
    #expect(table.jobInformation(of: 3)?.state == .killing)
    #expect(table.removeProcess(from: 3, finalFootprint: 200) == true)
    #expect(table.jobInformation(of: 3)?.state == .dead)
    #expect(table.jobInformation(of: 3)?.processCount == 0)
    #expect(table.jobInformation(of: 2)?.residentBytes == 100)
    #expect(table.jobInformation(of: 2)?.state == .active)
  }
}

@Test func kernelMemorySharesJobCeilingAndSurvivesProcessTeardown() throws {
  try withJobTable { table in
    #expect(table.createRoot(id: 1, policy: policy(memory: 1_000)) == true)
    #expect(table.createJob(parent: 1, id: 2, policy: policy(memory: 1_000)) == true)
    #expect(table.addProcess(to: 2, initialFootprint: 100) == true)

    // Process footprint cannot satisfy a kernel-object debit: the two kinds
    // share the ceiling but their ownership edges are distinct.
    #expect(table.unchargeKernelMemory(in: 2, bytes: 1) == false)
    #expect(table.chargeKernelMemory(in: 2, bytes: 850) == true)
    #expect(table.jobInformation(of: 2)?.residentBytes == 950)
    #expect(table.jobInformation(of: 1)?.residentBytes == 950)
    #expect(table.chargeKernelMemory(in: 2, bytes: 100) == false)
    #expect(table.shrinkFootprint(of: 2, by: 101) == false)
    #expect(table.removeProcess(from: 2, finalFootprint: 101) == false)

    // Object memory is not process footprint. Process teardown removes only
    // its own final footprint, while the object charge remains resident and
    // keeps consuming job memory until its exact destruction edge.
    #expect(table.removeProcess(from: 2, finalFootprint: 100) == true)
    #expect(table.jobInformation(of: 2)?.residentBytes == 850)
    #expect(table.kill(2) == .changed)
    #expect(table.jobInformation(of: 2)?.state == .dead)
    #expect(table.chargeKernelMemory(in: 2, bytes: 1) == false)
    #expect(table.unchargeKernelMemory(in: 2, bytes: 851) == false)
    #expect(table.unchargeKernelMemory(in: 2, bytes: 850) == true)
    #expect(table.jobInformation(of: 2)?.residentBytes == 0)
    #expect(table.jobInformation(of: 1)?.residentBytes == 0)
  }
}

@Test func jobInformationChildCountTracksRemovalAndIndexedSlotReuse() throws {
  try withJobTable { table in
    #expect(table.createRoot(id: 1, policy: policy()) == true)
    #expect(table.createJob(parent: 1, id: 2, policy: policy()) == true)
    #expect(table.createJob(parent: 2, id: 3, policy: policy()) == true)
    #expect(table.jobInformation(of: 2)?.childJobCount == 1)
    #expect(table.closeHandle(to: 3) == .closedWithoutKill)
    #expect(table.removeJob(3) == true)
    #expect(table.jobInformation(of: 2)?.childJobCount == 0)
    #expect(table.createJob(parent: 2, id: 4, policy: policy()) == true)
    #expect(table.jobInformation(of: 2)?.childJobCount == 1)
    #expect(table.jobInformation(of: 4)?.parentJobId == 2)
    #expect(table.jobInformation(of: 4)?.childJobCount == 0)
  }
}

@Test func jobCpuLimitAppliesAcrossTheAncestorChain() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy(cpuPpb: 500_000_000, cpuWindow: 1_000))
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy(cpuPpb: 250_000_000, cpuWindow: 1_000))
    let firstCharge = table.consumeCPU(in: 2, runtime: 250, now: 10)
    let overcharge = table.consumeCPU(in: 2, runtime: 1, now: 11)
    #expect(rootCreated)
    #expect(childCreated)
    #expect(firstCharge)
    #expect(!overcharge)
    let childUsedBeforeRollover = table.cpuUsedInCurrentWindow(of: 2, now: 11)
    let nextWindowCharge = table.consumeCPU(in: 2, runtime: 250, now: 1_010)
    let childUsedAfterRollover = table.cpuUsedInCurrentWindow(of: 2, now: 1_010)
    let rootUsedAfterRollover = table.cpuUsedInCurrentWindow(of: 1, now: 1_010)
    #expect(childUsedBeforeRollover == 250)
    #expect(nextWindowCharge)
    #expect(childUsedAfterRollover == 250)
    #expect(rootUsedAfterRollover == 250)
    #expect(table.cpuTime(of: 2) == 500)
    #expect(table.cpuTime(of: 1) == 500)
  }

  try withJobTable { table in
    let created = table.createRoot(id: 1, policy: policy(cpuPpb: 500_000_000, cpuWindow: 1_000))
    let fullCharge = table.consumeCPU(in: 1, runtime: 500, now: 10)
    let beforeFirstWindowEnds = table.consumeCPU(in: 1, runtime: 1, now: 1_000)
    let nextWindowCharge = table.consumeCPU(in: 1, runtime: 500, now: 1_010)
    #expect(created)
    #expect(fullCharge)
    #expect(!beforeFirstWindowEnds)
    #expect(nextWindowCharge)
    #expect(table.cpuTime(of: 1) == 1_000)
  }
}

@Test func cumulativeJobCPUIsMonotonicAcrossWindowsAndOverflowFailsClosed() throws {
  try withJobTable { table in
    let created = table.createRoot(id: 1, policy: policy(cpuPpb: 1_000_000_000, cpuWindow: 1_000))
    #expect(created)
    #expect(table.cpuTime(of: 99) == nil)

    let halfWord = UInt64.max / 2
    #expect(table.consumeCPU(in: 1, runtime: halfWord, now: 10) == true)
    #expect(table.consumeCPU(in: 1, runtime: halfWord, now: 1_010) == true)
    #expect(table.cpuTime(of: 1) == UInt64.max - 1)
    #expect(table.cpuUsedInCurrentWindow(of: 1, now: 1_010) == halfWord)

    // After the second window rolls, the throttle accumulator has room again.
    // The cumulative object-information account does not: two nanoseconds
    // would wrap it, so the whole charge is refused and neither accumulator
    // mutates.
    #expect(table.consumeCPU(in: 1, runtime: 2, now: 2_010) == false)
    #expect(table.cpuTime(of: 1) == UInt64.max - 1)
    #expect(table.cpuUsedInCurrentWindow(of: 1, now: 2_010) == 0)

    // A one-nanosecond charge is still exact, filling the word without wrap.
    #expect(table.consumeCPU(in: 1, runtime: 1, now: 2_010) == true)
    #expect(table.cpuTime(of: 1) == UInt64.max)
    #expect(table.consumeCPU(in: 1, runtime: 1, now: 3_010) == false)
    #expect(table.cpuTime(of: 1) == UInt64.max)
  }
}

@Test func jobCpuLimitWideWindowProductDoesNotOverflowOrOveradmit() throws {
  try withJobTable { table in
    let created = table.createRoot(
      id: 1, policy: policy(cpuPpb: 500_000_000, cpuWindow: UInt64.max))
    #expect(created)
    // floor((2^64 - 1) * 500_000_000 / 1_000_000_000) == 2^63 - 1.
    let exactCharge = table.consumeCPU(in: 1, runtime: UInt64.max / 2, now: 10)
    let overcharge = table.consumeCPU(in: 1, runtime: 1, now: 11)
    #expect(exactCharge)
    #expect(!overcharge)
  }
}

@Test func jobCpuLimitValidatesEveryAncestorWithoutDepthTruncation() {
  var storage = [JobSlot](repeating: JobSlot(), count: 80)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: policy(cpuPpb: 500_000_000, cpuWindow: 1_000))
    #expect(rootCreated)
    for id in 2...70 {
      let created = table.createJob(
        parent: UInt64(id - 1), id: UInt64(id),
        policy: policy(cpuPpb: 500_000_000, cpuWindow: 1_000))
      #expect(created)
    }
    let firstCharge = table.consumeCPU(in: 70, runtime: 250, now: 10)
    let overcharge = table.consumeCPU(in: 70, runtime: 251, now: 11)
    #expect(firstCharge)
    #expect(!overcharge)
    #expect(table.cpuUsedInCurrentWindow(of: 1, now: 11) == 250)
    #expect(table.cpuUsedInCurrentWindow(of: 70, now: 11) == 250)
  }
}

@Test func jobFreezeStopsThreadsAtUserReturnUntilEveryAncestorThaws() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    #expect(rootCreated)
    #expect(childCreated)
    var freezeSlots = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 4)
    freezeSlots.withUnsafeMutableBufferPointer { buffer in
      var controller = JobFreezeController(storage: buffer)
      let added = controller.addThread(10, to: 2, in: table)
      let entered = controller.enterKernel(10, in: table)
      let frozeChild = controller.freeze(2, in: &table)
      let stopped = controller.returnToUser(10, in: table)
      let stoppedLocation = controller.location(of: 10)
      let repeatedReturn = controller.returnToUser(10, in: table)
      let frozenRank = table.reclamationRank(of: 2)
      #expect(added)
      #expect(entered)
      #expect(frozeChild)
      #expect(stopped == .stoppedByFreeze)
      #expect(stoppedLocation == .stoppedAtUserReturn)
      #expect(repeatedReturn == .invalid)
      #expect(frozenRank == 0)

      let frozeRoot = controller.freeze(1, in: &table)
      let childThawReleased = controller.thaw(2, in: &table) { _ in true }
      let stillStopped = controller.location(of: 10)
      let rootThawReleased = controller.thaw(1, in: &table) { _ in true }
      let releasedLocation = controller.location(of: 10)
      let thawedRank = table.reclamationRank(of: 2)
      #expect(frozeRoot)
      #expect(childThawReleased == .complete(released: 0))
      #expect(stillStopped == .stoppedAtUserReturn)
      #expect(rootThawReleased == .complete(released: 1))
      #expect(releasedLocation == .outsideKernel)
      #expect(thawedRank == 1)
    }
  }
}

@Test func jobFreezeThawReleasesStoppedChainsAcrossTheLiveJobSubtree() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let siblingCreated = table.createJob(parent: 1, id: 3, policy: policy())
    #expect(rootCreated)
    #expect(childCreated)
    #expect(siblingCreated)
    var freezeSlots = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 8)
    freezeSlots.withUnsafeMutableBufferPointer { buffer in
      var controller = JobFreezeController(storage: buffer)
      var setupSucceeded = true
      for (thread, job) in [(UInt64(10), UInt64(2)), (11, 2), (12, 3), (13, 1)] {
        setupSucceeded = controller.addThread(thread, to: job, in: table) && setupSucceeded
      }
      let frozen = controller.freeze(1, in: &table)
      var stopsSucceeded = frozen
      for thread in [UInt64(10), 11, 12, 13] {
        let entered = controller.enterKernel(thread, in: table)
        let returned = controller.returnToUser(thread, in: table)
        stopsSucceeded = entered && returned == .stoppedByFreeze && stopsSucceeded
      }
      #expect(setupSucceeded)
      #expect(stopsSucceeded)

      let childThaw = controller.thaw(2, in: &table) { _ in true }
      let firstLocation = controller.location(of: 10)
      let siblingLocation = controller.location(of: 12)
      let rootThaw = controller.thaw(1, in: &table) { _ in true }
      #expect(childThaw == .complete(released: 0))
      #expect(firstLocation == .stoppedAtUserReturn)
      #expect(siblingLocation == .stoppedAtUserReturn)
      #expect(rootThaw == .complete(released: 4))
      var allReleased = true
      for thread in [UInt64(10), 11, 12, 13] {
        allReleased = controller.location(of: thread) == .outsideKernel && allReleased
      }
      #expect(allReleased)
    }
  }
}

@Test func jobFreezeRemovalAndReuseKeepsStoppedChainsIndexed() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    #expect(rootCreated)
    var freezeSlots = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 4)
    freezeSlots.withUnsafeMutableBufferPointer { buffer in
      var controller = JobFreezeController(storage: buffer)
      let firstAdded = controller.addThread(10, to: 1, in: table)
      let secondAdded = controller.addThread(11, to: 1, in: table)
      let frozen = controller.freeze(1, in: &table)
      var stopsSucceeded = firstAdded && secondAdded && frozen
      for thread in [UInt64(10), 11] {
        let entered = controller.enterKernel(thread, in: table)
        let returned = controller.returnToUser(thread, in: table)
        stopsSucceeded = entered && returned == .stoppedByFreeze && stopsSucceeded
      }
      let removed = controller.removeThread(10)
      let removedLocation = controller.location(of: 10)
      let remainingLocation = controller.location(of: 11)
      let replacementAdded = controller.addThread(12, to: 1, in: table)
      let duplicateAdded = controller.addThread(11, to: 1, in: table)
      let thawed = controller.thaw(1, in: &table) { $0 == 11 }
      let releasedLocation = controller.location(of: 11)
      let outsideLocation = controller.location(of: 12)
      #expect(stopsSucceeded)
      #expect(removed)
      #expect(removedLocation == nil)
      #expect(remainingLocation == .stoppedAtUserReturn)
      #expect(replacementAdded)
      #expect(!duplicateAdded)
      #expect(thawed == .complete(released: 1))
      #expect(releasedLocation == .outsideKernel)
      #expect(outsideLocation == .outsideKernel)

      var reuseSucceeded = true
      for round in UInt64(0)..<64 {
        let thread = 100 + round
        let added = controller.addThread(thread, to: 1, in: table)
        let removedAgain = controller.removeThread(thread)
        reuseSucceeded = added && removedAgain && reuseSucceeded
      }
      #expect(reuseSucceeded)
    }
  }
}

@Test func jobRealtimeAccountingChargesAndReleasesWholeAncestryAtomically() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy(realtimePpb: 500_000_000))
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy(realtimePpb: 300_000_000))
    let siblingCreated = table.createJob(parent: 1, id: 3, policy: policy(realtimePpb: 300_000_000))
    #expect(rootCreated)
    #expect(childCreated)
    #expect(siblingCreated)

    let reserved = table.reserveRealtime(in: 2, request: 200_000_000)
    #expect(reserved)
    #expect(table.realtimeUsedPpb(for: 1) == 200_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 200_000_000)
    #expect(table.realtimeUsedPpb(for: 3) == 0)
    let overChild = table.reserveRealtime(in: 2, request: 100_000_001)
    #expect(!overChild)
    #expect(table.realtimeUsedPpb(for: 1) == 200_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 200_000_000)
    let enlarged = table.replaceRealtime(in: 2, old: 200_000_000, with: 250_000_000)
    let impossibleReplacement = table.replaceRealtime(in: 2, old: 250_000_000, with: 300_000_001)
    let reduced = table.replaceRealtime(in: 2, old: 250_000_000, with: 100_000_000)
    #expect(enlarged)
    #expect(!impossibleReplacement)
    #expect(reduced)
    #expect(table.realtimeUsedPpb(for: 1) == 100_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 100_000_000)

    let siblingReserved = table.reserveRealtime(in: 3, request: 300_000_000)
    #expect(siblingReserved)
    #expect(table.realtimeUsedPpb(for: 1) == 400_000_000)
    let fillRoot = table.reserveRealtime(in: 2, request: 100_000_000)
    #expect(fillRoot)
    #expect(table.realtimeUsedPpb(for: 1) == 500_000_000)
    let overRoot = table.reserveRealtime(in: 2, request: 1)
    let overRelease = table.releaseRealtime(in: 2, request: 200_000_001)
    let released = table.releaseRealtime(in: 2, request: 200_000_000)
    #expect(!overRoot)
    #expect(!overRelease)
    #expect(released)
    #expect(table.realtimeUsedPpb(for: 1) == 300_000_000)
    #expect(table.realtimeUsedPpb(for: 2) == 0)

    #expect(table.reserveRealtime(in: 2, request: 100_000_000) == true)
    #expect(table.kill(2) == .changed)
    #expect(table.reserveRealtime(in: 2, request: 1) == false)
    #expect(table.replaceRealtime(in: 2, old: 100_000_000, with: 150_000_000) == false)
    #expect(table.realtimeUsedPpb(for: 2) == 100_000_000)
    #expect(table.replaceRealtime(in: 2, old: 100_000_000, with: 50_000_000) == true)
    #expect(table.releaseRealtime(in: 2, request: 50_000_000) == true)
    #expect(table.realtimeUsedPpb(for: 2) == 0)
  }
}

@Test func jobExceptionChannelsCollectOwningJobThenAncestorsWithoutTruncation() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let grandchildCreated = table.createJob(parent: 2, id: 3, policy: policy())
    let rootChannel = table.setExceptionChannel(of: 1, to: 10)
    let childChannel = table.setExceptionChannel(of: 2, to: 20)
    let grandchildChannel = table.setExceptionChannel(of: 3, to: 30)
    #expect(rootCreated)
    #expect(childCreated)
    #expect(grandchildCreated)
    #expect(rootChannel)
    #expect(childChannel)
    #expect(grandchildChannel)

    var channels = [UInt64](repeating: 0, count: 4)
    let collected = channels.withUnsafeMutableBufferPointer { buffer in
      table.exceptionChannelChain(of: 3, into: buffer)
    }
    #expect(collected == 3)
    #expect(Array(channels[..<3]) == [30, 20, 10])

    let cleared = table.setExceptionChannel(of: 2, to: 0)
    let skippingZero = channels.withUnsafeMutableBufferPointer { buffer in
      table.exceptionChannelChain(of: 3, into: buffer)
    }
    #expect(cleared)
    #expect(skippingZero == 2)
    #expect(Array(channels[..<2]) == [30, 10])

    var short = [UInt64](repeating: 99, count: 2)
    let truncated = short.withUnsafeMutableBufferPointer { buffer in
      table.exceptionChannelChain(of: 3, into: buffer)
    }
    #expect(truncated == nil)
    #expect(short == [99, 99])
    var empty = [UInt64]()
    let unknown = empty.withUnsafeMutableBufferPointer { buffer in
      table.exceptionChannelChain(of: 99, into: buffer)
    }
    #expect(unknown == nil)
  }
}

@Test func jobFreezeSchedulerStopsCommitBeforeNotificationAndReleaseBeforeClearing() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    #expect(rootCreated)
    var freezeSlots = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 2)
    freezeSlots.withUnsafeMutableBufferPointer { buffer in
      var controller = JobFreezeController(storage: buffer)
      let added = controller.addThread(10, to: 1, in: table)
      let entered = controller.enterKernel(10, in: table)
      let frozen = controller.freeze(1, in: &table)
      #expect(added)
      #expect(entered)
      #expect(frozen)

      var installed = false
      let failedInstall = controller.returnToUser(10, in: table) { thread in
        #expect(thread == 10)
        return false
      }
      #expect(failedInstall == .stopNotificationFailed)
      #expect(controller.location(of: 10) == .stoppedAtUserReturn)
      #expect(!installed)
      let failedRetry = controller.notifyUserReturnStop(10) { _ in false }
      let retry = controller.notifyUserReturnStop(10) { thread in
        installed = thread == 10
        return true
      }
      #expect(!failedRetry)
      #expect(retry)

      var releaseCalls = 0
      let failedThaw = controller.thaw(1, in: &table) { thread in
        #expect(thread == 10)
        releaseCalls += 1
        return false
      }
      #expect(failedThaw == .pending(released: 0, unreleased: 1))
      #expect(controller.location(of: 10) == .stoppedAtUserReturn)
      let released = controller.thaw(1, in: &table) { thread in
        #expect(thread == 10)
        releaseCalls += 1
        return true
      }
      #expect(released == .complete(released: 1))
      #expect(releaseCalls == 2)
      #expect(controller.location(of: 10) == .outsideKernel)
      #expect(installed)
    }
  }
}

@Test func killOnCloseIsReportedOnlyWhenTheLastJobHandleCloses() throws {
  try withJobTable { table in
    let created = table.createRoot(id: 1, policy: policy(kill: true))
    let duplicated = table.duplicateHandle(to: 1)
    let firstClose = table.closeHandle(to: 1)
    let lastClose = table.closeHandle(to: 1)
    let closedAgain = table.closeHandle(to: 1)
    #expect(created)
    #expect(duplicated)
    #expect(firstClose == .open)
    #expect(lastClose == .killProcesses)
    #expect(closedAgain == nil)
  }
  try withJobTable { table in
    let created = table.createRoot(id: 1, policy: policy(kill: false))
    let close = table.closeHandle(to: 1)
    #expect(created)
    #expect(close == .closedWithoutKill)
  }
}

@Test func killOnCloseTerminalizesSubtreeInTheSameCloseEdge() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy(kill: false))
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy(kill: true))
    let grandchildCreated = table.createJob(parent: 2, id: 3, policy: policy(kill: true))
    let processAdded = table.addProcess(to: 3, initialFootprint: 1)
    let duplicated = table.duplicateHandle(to: 2)

    var condemnedDuringOpenClose: [UInt64] = []
    let openClose = table.closeHandle(to: 2) { condemnedDuringOpenClose.append($0) }
    let stillRunnable = !table.isTerminal(2) && !table.isTerminal(3)
    var condemned: [UInt64] = []
    let lastClose = table.closeHandle(to: 2) { condemned.append($0) }
    let terminalChild = table.isTerminal(2)
    let terminalGrandchild = table.isTerminal(3)
    let admissionAfterClose = table.addProcess(to: 3, initialFootprint: 1)
    let threadAfterClose = table.canCreateThread(in: 3, existingThreadsInProcess: 0)
    let pendingBeforeTeardown = table.pendingDeadJobCount

    let removed = table.removeProcess(from: 3, finalFootprint: 1)
    var published: [UInt64] = []
    let drain = table.drainDeadJobPublications(maximum: 8) { published.append($0) }

    #expect(rootCreated && childCreated && grandchildCreated && processAdded && duplicated)
    #expect(openClose == .open && condemnedDuringOpenClose.isEmpty && stillRunnable)
    #expect(lastClose == .killProcesses && condemned == [2, 3])
    #expect(terminalChild && terminalGrandchild && !admissionAfterClose && !threadAfterClose)
    #expect(pendingBeforeTeardown == 0)
    #expect(removed && drain.published == 2 && !drain.remaining && published == [3, 2])
  }
}

@Test func jobKillCondemnsSubtreeTerminallyAndBlocksNewAdmission() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let grandchildCreated = table.createJob(parent: 2, id: 3, policy: policy())
    let siblingCreated = table.createJob(parent: 1, id: 4, policy: policy())

    var condemned: [UInt64] = []
    let first = table.kill(2) { condemned.append($0) }
    let firstSweep = condemned
    let claimant = table.terminalAncestor(of: 3)
    let repeated = table.kill(2) { condemned.append($0) }
    let latent = table.kill(3) { condemned.append($0) }
    let terminalChild = table.isTerminal(2)
    let terminalGrandchild = table.isTerminal(3)
    let terminalSibling = table.isTerminal(4)

    let terminalJobCreated = table.createJob(parent: 2, id: 5, policy: policy())
    let terminalProcessAdded = table.addProcess(to: 3, initialFootprint: 1)
    let terminalThreadAllowed = table.canCreateThread(in: 3, existingThreadsInProcess: 0)
    let terminalHandleAllowed = table.canInstallHandle(in: 3, existingHandlesInProcess: 0)
    let terminalRealtimeReserved = table.reserveRealtime(in: 3, request: 1)
    let terminalHandleDuplicated = table.duplicateHandle(to: 3)
    let liveJobCreated = table.createJob(parent: 4, id: 6, policy: policy())
    let liveProcessAdded = table.addProcess(to: 4, initialFootprint: 1)
    let liveThreadAllowed = table.canCreateThread(in: 4, existingThreadsInProcess: 0)
    let liveHandleAllowed = table.canInstallHandle(in: 4, existingHandlesInProcess: 0)

    #expect(rootCreated && childCreated && grandchildCreated && siblingCreated)
    #expect(first == .changed && firstSweep == [2, 3] && repeated == .unchanged && latent == .latent)
    #expect(condemned == [2, 3] && terminalChild && terminalGrandchild && !terminalSibling && claimant == 2)
    #expect(!terminalJobCreated && !terminalProcessAdded && !terminalThreadAllowed && !terminalHandleAllowed && !terminalRealtimeReserved && !terminalHandleDuplicated)
    #expect(liveJobCreated && liveProcessAdded && liveThreadAllowed && liveHandleAllowed)
  }
}

@Test func terminalJobDeathFollowsFinalProcessInNearestFirstOrder() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let grandchildCreated = table.createJob(parent: 2, id: 3, policy: policy())
    let emptyChildCreated = table.createJob(parent: 2, id: 4, policy: policy())
    let processAdded = table.addProcess(to: 3, initialFootprint: 0)
    let killed = table.kill(2)
    let pendingAfterKill = table.pendingDeadJobCount

    var initiallyDead: [UInt64] = []
    let initialDrain = table.drainDeadJobPublications(maximum: 8) { initiallyDead.append($0) }
    let processRemoved = table.removeProcess(from: 3, finalFootprint: 0)
    let pendingAfterRemoval = table.pendingDeadJobCount
    var dead: [UInt64] = []
    let drain = table.drainDeadJobPublications(maximum: 1) { dead.append($0) }
    let rest = table.drainDeadJobPublications(maximum: 8) { dead.append($0) }
    let pendingAfterDrain = table.pendingDeadJobCount
    var repeated: [UInt64] = []
    let repeatedDrain = table.drainDeadJobPublications(maximum: 8) { repeated.append($0) }

    #expect(rootCreated && childCreated && grandchildCreated && emptyChildCreated && processAdded)
    #expect(killed == .changed && pendingAfterKill == 1)
    #expect(initialDrain.published == 1 && !initialDrain.remaining && initiallyDead == [4])
    #expect(processRemoved && pendingAfterRemoval == 2)
    #expect(drain.published == 1 && drain.remaining && rest.published == 1 && !rest.remaining)
    #expect(dead == [3, 2] && pendingAfterDrain == 0 && repeatedDrain.published == 0 && repeated.isEmpty)
  }
}

@Test func unpublishedDeadJobCannotBeRemovedOrRecycled() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let killed = table.kill(2)
    let pendingAfterKill = table.pendingDeadJobCount
    let closed = table.closeHandle(to: 2)
    let removalBeforePublication = table.removeJob(2)

    var published: [UInt64] = []
    let drain = table.drainDeadJobPublications(maximum: 1) { published.append($0) }
    let removalAfterPublication = table.removeJob(2)
    let oldJobContained = table.contains(2)
    let replacementCreated = table.createJob(parent: 1, id: 3, policy: policy())
    let replacementContained = table.contains(3)

    #expect(rootCreated && childCreated && killed == .changed && pendingAfterKill == 1)
    #expect(closed == .closedWithoutKill && !removalBeforePublication)
    #expect(drain.published == 1 && published == [2])
    #expect(removalAfterPublication && !oldJobContained && replacementCreated && replacementContained)
  }
}

@Test func terminalJobGateStopsUserReturnPermanently() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    var freezeStorage = [JobFreezeSlot](repeating: JobFreezeSlot(), count: 2)
    freezeStorage.withUnsafeMutableBufferPointer { buffer in
      var controller = JobFreezeController(storage: buffer)
      let added = controller.addThread(10, to: 2, in: table)
      let entered = controller.enterKernel(10, in: table)
      let killed = table.kill(2)

      var installed = false
      let returned = controller.returnToUser(10, in: table) { thread in
        installed = thread == 10
        return true
      }
      let stoppedLocation = controller.location(of: 10)
      let thaw = controller.thaw(2, in: &table, releaseStop: { _ in true })
      let locationAfterThaw = controller.location(of: 10)
      let notification = controller.notifyUserReturnStop(10, installStop: { _ in true })

      #expect(rootCreated && childCreated && added && entered && killed == .changed)
      #expect(returned == .stoppedByTermination && installed && stoppedLocation == .stoppedAtTerminalUserReturn)
      // Terminal stops are not in the thaw release index. Even a retry of the
      // job's thaw control cannot turn this permanent safe point back into a
      // runnable thread.
      #expect(thaw == nil && locationAfterThaw == .stoppedAtTerminalUserReturn && notification)
    }
  }
}

@Test func emptyLeafJobRemovalUnlinksIndexesAndReusesSlots() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let grandchildCreated = table.createJob(parent: 2, id: 3, policy: policy())
    #expect(rootCreated)
    #expect(childCreated)
    #expect(grandchildCreated)

    // A child, charged process or outstanding handle is live ownership and
    // keeps the job record resident.
    let removeParentWithChild = table.removeJob(2)
    let processAdded = table.addProcess(to: 3, initialFootprint: 10)
    let removeChargedJob = table.removeJob(3)
    let processRemoved = table.removeProcess(from: 3, finalFootprint: 10)
    let removeOpenJob = table.removeJob(3)
    #expect(!removeParentWithChild)
    #expect(processAdded)
    #expect(!removeChargedJob)
    #expect(processRemoved)
    #expect(!removeOpenJob)

    let closeGrandchild = table.closeHandle(to: 3)
    let grandchildRemoved = table.removeJob(3)
    let grandchildContains = table.contains(3)
    var subtree: [UInt64] = []
    let subtreeWalked = table.forEachJobInSubtree(2) { subtree.append($0) }
    #expect(closeGrandchild == .closedWithoutKill)
    #expect(grandchildRemoved)
    #expect(!grandchildContains)
    #expect(subtreeWalked)
    #expect(subtree == [2])

    // Reusing the freed slot must rebuild both the koid treap node and the
    // intrusive sibling links rather than inheriting either one.
    let replacementCreated = table.createJob(parent: 2, id: 4, policy: policy())
    let replacementContains = table.contains(4)
    let replacementDescendant = table.isDescendant(4, of: 2)
    let closeReplacement = table.closeHandle(to: 4)
    let replacementRemoved = table.removeJob(4)
    let closeChild = table.closeHandle(to: 2)
    let childRemoved = table.removeJob(2)
    #expect(replacementCreated)
    #expect(replacementContains)
    #expect(replacementDescendant)
    #expect(closeReplacement == .closedWithoutKill)
    #expect(replacementRemoved)
    #expect(closeChild == .closedWithoutKill)
    #expect(childRemoved)

    // The root is the permanent system job anchor, not a removable leaf.
    let rootRemoved = table.removeJob(1)
    #expect(!rootRemoved)
  }
}

@Test func exceptionRoutingFollowsThreadProcessJobCrashHandlerOrder() {
  var registers = [UInt64](repeating: 0, count: 31)
  let backtrace: [UInt64] = [0x100, 0x200]
  let ancestors: [UInt64] = [30, 40]
  registers[0] = 0xaaaa
  let emptyBacktrace: [UInt64] = []
  let acceptsEmptyBacktrace = registers.withUnsafeBufferPointer { regs in
    emptyBacktrace.withUnsafeBufferPointer { trace in
      ExceptionMessage(
        kind: .controlFlow, faultingAddress: 0, registers: regs, backtrace: trace) != nil
    }
  }
  #expect(acceptsEmptyBacktrace)
  let outcome = registers.withUnsafeBufferPointer { regs in
    backtrace.withUnsafeBufferPointer { trace in
      ancestors.withUnsafeBufferPointer { jobs in
        guard let message = ExceptionMessage(
          kind: .forwardEdgeIntegrity, faultingAddress: 0xdead,
          registers: regs, backtrace: trace)
        else { return ExceptionResolution.processTerminated(recordCrashReport: false) }
        #expect(message.runtimeCode == TIRRuntimeFault.forwardEdgeIntegrity)
        var delivered: [UInt64] = []
        let resolution = ExceptionRouter.route(
          message, threadChannel: 10, processChannel: 20,
          ancestorJobChannels: jobs, systemCrashHandler: 50
        ) { channel, _ in
          delivered.append(channel)
          return channel == 30 ? .terminateThread : .unavailable
        }
        #expect(delivered == [10, 20, 30])
        return resolution
      }
    }
  }
  #expect(outcome == .threadTerminated(channel: 30))

  let unhandled = registers.withUnsafeBufferPointer { regs in
    backtrace.withUnsafeBufferPointer { trace in
      guard let message = ExceptionMessage(
        kind: .tirTrap(code: 77), faultingAddress: 0, registers: regs, backtrace: trace)
      else { return false }
      let empty: [UInt64] = []
      return empty.withUnsafeBufferPointer { jobs in
        ExceptionRouter.route(
          message, threadChannel: nil, processChannel: 0,
          ancestorJobChannels: jobs, systemCrashHandler: nil
        ) { _, _ in .unavailable } == .processTerminated(recordCrashReport: true)
      }
    }
  }
  #expect(unhandled)
  #expect(SynchronousFaultKind.pointerAuthentication.runtimeCode == nil)
  #expect(SynchronousFaultKind.controlFlow.runtimeCode == nil)
  #expect(SynchronousFaultKind.shadowStack.runtimeCode == TIRRuntimeFault.returnAddressIntegrity)
  #expect(SynchronousFaultKind.tagCheck.runtimeCode == TIRRuntimeFault.tagCheck)
  #expect(SynchronousFaultKind.tirTrap(code: UInt16.max).runtimeCode == UInt32(UInt16.max))
}

@Test func shadowStackProofRequiresPrivateGuardedThreadStorage() {
  let proof = UserShadowStackProof(
    bytes: 16 * 1024, privateToThread: true, guardBelow: true, guardAbove: true)
  #expect(proof != nil)
  #expect(UserShadowStackProof(
    bytes: 16 * 1024, privateToThread: false, guardBelow: true, guardAbove: true) == nil)
  #expect(UserShadowStackProof(
    bytes: 16 * 1024, privateToThread: true, guardBelow: false, guardAbove: true) == nil)
  #expect(UserShadowStackProof(
    bytes: 16 * 1024, privateToThread: true, guardBelow: true, guardAbove: false) == nil)

  let thread = threadContract(.x64)
  #expect(thread.userShadowStack == proof)
  #expect(thread.shadowStackBytes == proof?.bytes)
}

@Test func exceptionRoutingCollectsJobChannelsBeforeRouting() throws {
  try withJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: policy())
    let childCreated = table.createJob(parent: 1, id: 2, policy: policy())
    let rootChannel = table.setExceptionChannel(of: 1, to: 10)
    let childChannel = table.setExceptionChannel(of: 2, to: 20)
    #expect(rootCreated)
    #expect(childCreated)
    #expect(rootChannel)
    #expect(childChannel)

    let registers = [UInt64](repeating: 0, count: 31)
    let backtrace: [UInt64] = [0x100]
    var scratch = [UInt64](repeating: 0, count: 4)
    var delivered: [UInt64] = []
    var chainCount = 0
    let resolution = registers.withUnsafeBufferPointer { regs in
      backtrace.withUnsafeBufferPointer { trace in
        scratch.withUnsafeMutableBufferPointer { ancestorStorage in
          guard let count = table.exceptionChannelChain(of: 2, into: ancestorStorage),
            let message = ExceptionMessage(
              kind: .breakpoint, faultingAddress: 0x2000, registers: regs, backtrace: trace)
          else { return ExceptionResolution.processTerminated(recordCrashReport: false) }
          chainCount = count
          let ancestors = UnsafeBufferPointer(start: ancestorStorage.baseAddress, count: count)
          return ExceptionRouter.route(
            message, threadChannel: nil, processChannel: 5,
            ancestorJobChannels: ancestors, systemCrashHandler: 99
          ) { channel, _ in
            delivered.append(channel)
            return channel == 10 ? .resumeThread : .unavailable
          }
        }
      }
    }
    #expect(chainCount == 2)
    #expect(delivered == [5, 20, 10])
    #expect(resolution == .threadResumed(channel: 10))

    var short = [UInt64](repeating: 0, count: 1)
    let truncatedCount = short.withUnsafeMutableBufferPointer { ancestors in
      table.exceptionChannelChain(of: 2, into: ancestors)
    }
    #expect(truncatedCount == nil)

    let unrouted = registers.withUnsafeBufferPointer { regs in
      backtrace.withUnsafeBufferPointer { trace in
        guard let message = ExceptionMessage(
          kind: .breakpoint, faultingAddress: 0x2000, registers: regs, backtrace: trace)
        else { return ExceptionResolution.threadTerminated(channel: 0) }
        return ExceptionRouter.route(
          message, threadChannel: nil, processChannel: nil,
          ancestorJobChannels: UnsafeBufferPointer(start: nil, count: 0),
          systemCrashHandler: 99
        ) { _, _ in .unavailable }
      }
    }
    #expect(unrouted == .processTerminated(recordCrashReport: true))
  }
}

@Test func terminationIsOnceOnlyAndRequiresManageForKill() {
  let resources = ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 4096, observersToNotify: 2, job: 9)!
  var process = ProcessTerminationContract(process: 7, initialThreads: 2)!
  let firstExit = process.threadExited(code: -42, resources: resources)
  #expect(firstExit == .stillLive)
  guard case .terminated(let effects) = process.threadExited(code: -42, resources: resources) else {
    Issue.record("last thread did not terminate process")
    return
  }
  #expect(effects.reason == .lastThreadExited)
  #expect(effects.exitCode == -42)
  #expect(effects.handlesClosed == 3)
  #expect(effects.memoryBytesReleased == 4096)
  #expect(effects.observersTerminated == 2)
  #expect(effects.jobAccountingUpdatedFor == 9)
  let repeatedExit = process.exit(code: 77, resources: resources)
  let repeatedThreadExit = process.threadExited(code: -42, resources: resources)
  #expect(repeatedExit == nil)
  #expect(repeatedThreadExit == .invalid)

  var killed = ProcessTerminationContract(process: 8, initialThreads: 1)!
  let unauthorizedKill = killed.kill(authorizedWithManage: false, resources: resources)
  let authorizedKill = killed.kill(authorizedWithManage: true, resources: resources)
  let repeatedJetsam = killed.jetsam(resources: resources)
  #expect(unauthorizedKill == nil)
  #expect(authorizedKill?.reason == .killedWithManage)
  #expect(authorizedKill?.exitCode == 0)
  #expect(repeatedJetsam == nil)
}

@Test func terminationClaimsCoverEveryCauseAndOnlyTheFirstWins() {
  let resources = ProcessResourceSummary(
    handlesToClose: 1, memoryBytesToRelease: 4096, observersToNotify: 1, job: 4)!
  var crashed = ProcessTerminationContract(process: 10, initialThreads: 1)!
  let crash = crashed.crash(code: 21, resources: resources)
  let crashThenExit = crashed.exit(code: 88, resources: resources)
  var jobKilled = ProcessTerminationContract(process: 11, initialThreads: 1)!
  let jobKill = jobKilled.jobKilled(resources: resources)
  let jobThenJetsam = jobKilled.jetsam(resources: resources)
  var jetsammed = ProcessTerminationContract(process: 12, initialThreads: 1)!
  let jetsam = jetsammed.jetsam(resources: resources)
  let jetsamThenJobKill = jetsammed.jobKilled(resources: resources)
  #expect(crash?.exitCode == 21)
  #expect(jobKill?.exitCode == 0)
  #expect(jetsam?.exitCode == 0)
  #expect([
    crash?.reason, crashThenExit?.reason,
    jobKill?.reason, jobThenJetsam?.reason,
    jetsam?.reason, jetsamThenJobKill?.reason,
  ] == [
    .crashed, nil,
    .jobKilled, nil,
    .jetsam, nil,
  ])
}

@Test func terminationCommitRunsInOrderAndResumesOnlyTheFailedStep() {
  let resources = ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 4096, observersToNotify: 2, job: 9)!
  var live = ProcessTerminationContract(process: 6, initialThreads: 1)!
  let noTermination = live.commitTermination(
    closeHandles: { _ in true }, releaseMemory: { _ in true },
    notifyObservers: { _ in true }, updateJobAccounting: { _ in true })
  #expect(noTermination == .notTerminated)

  var process = ProcessTerminationContract(process: 7, initialThreads: 1)!
  #expect(process.exit(code: 77, resources: resources) != nil)
  var events: [String] = []
  var memoryAttempts = 0
  func commit(_ process: inout ProcessTerminationContract) -> ProcessTerminationCommitResult {
    process.commitTermination(
      closeHandles: { count in
        events.append("handles:\(count)")
        return true
      },
      releaseMemory: { bytes in
        memoryAttempts += 1
        events.append("memory:\(bytes)")
        return memoryAttempts != 1
      },
      notifyObservers: { count in
        events.append("observers:\(count)")
        return true
      },
      updateJobAccounting: { job in
        events.append("job:\(job)")
        return true
      })
  }

  #expect(commit(&process) == .pending(.releaseMemory))
  #expect(events == ["handles:3", "memory:4096"])
  #expect(commit(&process) == .complete)
  #expect(events == [
    "handles:3", "memory:4096", "memory:4096", "observers:2", "job:9",
  ])
  #expect(commit(&process) == .complete)
  #expect(events == [
    "handles:3", "memory:4096", "memory:4096", "observers:2", "job:9",
  ])
}

@Test func syscallRangeKeepsArchitecturalWidthAndWholeInstructionBoundaries() {
  let low = SyscallRange(lowerBound: 0x1_0000, upperBound: 0x1_0100)!
  #expect(low.containsInstruction(at: 0x1_0000, width: 4))
  #expect(low.containsInstruction(at: 0x1_00fc, width: 4))
  #expect(!low.containsInstruction(at: 0x1_00fd, width: 4))
  #expect(!low.containsInstruction(at: 0xffff, width: 4))
  #expect(!low.containsInstruction(at: 0x1_0000, width: 8))

  // High half of the architecturally valid user range on every target. A
  // 32-bit representation would collapse this range to zero.
  let highBase = UInt64(1) << 46
  let high = SyscallRange(lowerBound: highBase, upperBound: highBase + 0x4000)!
  #expect(high.containsInstruction(at: highBase + 0x3ffc, width: 4))
  #expect(high.containsInstruction(at: highBase + 0x3ffe, width: 2))
  #expect(!high.containsInstruction(at: highBase + 0x3fff, width: 2))
  #expect(!high.containsInstruction(at: 0, width: 4))
  #expect(SyscallRange(lowerBound: 0, upperBound: 0x1000) == nil)
  #expect(SyscallRange(lowerBound: 0x1000, upperBound: 0x1000) == nil)
  #expect(SyscallRange(lowerBound: 0x1001, upperBound: 0x1000) == nil)
}

@Test func machineContextRestoreCarriesProcessAccessControlExactlyOncePerProcess() {
  func contract(
    process: UInt64, isa: TaskISA, range: SyscallRange? = nil
  ) -> ProcessLaunchContract {
    ProcessLaunchContract(
      isa: isa,
      identity: ProcessIdentity(
        application: 7, process: process, team: 9,
        signingSource: .tessera, developerMode: false, isMain: false),
      entitlements: 0x33, entitlementCeiling: 0xff,
      keys: keys(), memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
      shadowStackConfiguration: shadowConfig(isa),
      syscallRange: range ?? SyscallRange(lowerBound: 1, upperBound: 200)!,
      bootstrapChannel: 55, startupHandles: 2,
      launchResource: 77, addressSpace: 61, handleTable: 62,
      processHandle: 63, launcherChannel: 64)!
  }

  let process = contract(process: 108, isa: .aarch64)
  let thread = threadContract(.aarch64)
  var runtime = ThreadRuntimeState(
    isa: .aarch64, tcb: thread.tcb, availableUnits: .architecturallyPossible(for: .aarch64))!
  #expect(runtime.firstUse(.sve) == .trapOnceAndEnable)
  let restore = MachineContextRestoreContract(process: process, thread: thread, runtime: runtime)
  #expect(restore != nil)
  #expect(restore?.accessControl.process == 108)
  #expect(restore?.accessControl.keys == process.keys)
  #expect(restore?.accessControl.memoryTagging == process.memoryTagging)
  #expect(restore?.accessControl.vscale == process.vscale)
  #expect(restore?.accessControl.shadowStackConfiguration == process.shadowStackConfiguration)
  #expect(restore?.accessControl.syscallRange == process.syscallRange)
  #expect(restore?.userShadowStack == thread.userShadowStack)
  #expect(restore?.userShadowStackBytes == thread.shadowStackBytes)
  #expect(restore?.kernelShadowStackBytes == thread.kernelShadowStackBytes)
  #expect(restore?.threadPointer == thread.tcb)
  #expect(restore?.saveMask.baseFloatingPointAndVector == true)
  #expect(restore?.saveMask.sve == true)
  #expect(restore?.processInstall(after: nil) == .installProcessState)

  let secondThread = threadContract(.aarch64, entry: 0x21_0000, argument: 77)
  let secondRuntime = ThreadRuntimeState(
    isa: .aarch64, tcb: secondThread.tcb, availableUnits: .architecturallyPossible(for: .aarch64))!
  let sameProcess = MachineContextRestoreContract(
    process: process, thread: secondThread, runtime: secondRuntime)
  #expect(sameProcess?.processInstall(after: restore?.accessControl) == .retainProcessState)

  let otherProcess = contract(process: 109, isa: .aarch64)
  let other = MachineContextRestoreContract(
    process: otherProcess, thread: thread, runtime: runtime)
  #expect(other?.processInstall(after: restore?.accessControl) == .installProcessState)

  let inconsistent = contract(
    process: 108, isa: .aarch64, range: SyscallRange(lowerBound: 1, upperBound: 199)!)
  let inconsistentRestore = MachineContextRestoreContract(
    process: inconsistent, thread: thread, runtime: runtime)
  #expect(inconsistentRestore?.processInstall(after: restore?.accessControl) == nil)

  let x64Process = contract(process: 110, isa: .x64)
  #expect(MachineContextRestoreContract(process: x64Process, thread: thread, runtime: runtime) == nil)
  let wrongRuntime = ThreadRuntimeState(
    isa: .aarch64, tcb: thread.tcb + 64, availableUnits: .architecturallyPossible(for: .aarch64))!
  #expect(MachineContextRestoreContract(process: process, thread: thread, runtime: wrongRuntime) == nil)
}

@Test func lazyExtendedVectorStateIsPerThreadWhileBaseStateIsEager() {
  var thread = ThreadRuntimeState(
    isa: .aarch64, tcb: 0x4000, availableUnits: .architecturallyPossible(for: .aarch64))!
  #expect(thread.threadPointerValue() == 0x4000)
  #expect(thread.saveMaskForSwitch().baseFloatingPointAndVector)
  #expect(!thread.saveMaskForSwitch().sve)
  let firstSVE = thread.firstUse(.sve)
  let secondSVE = thread.firstUse(.sve)
  let sveMask = thread.saveMaskForSwitch().sve
  let unsupportedAMX = thread.firstUse(.amx)
  #expect(firstSVE == .trapOnceAndEnable)
  #expect(secondSVE == .alreadyEnabled)
  #expect(sveMask)
  #expect(unsupportedAMX == .unsupported)

  var x64 = ThreadRuntimeState(
    isa: .x64, tcb: 0x4000, availableUnits: .architecturallyPossible(for: .x64))!
  let firstAMX = x64.firstUse(.amx)
  let unsupportedSVE = x64.firstUse(.sve)
  #expect(firstAMX == .trapOnceAndEnableXFD)
  #expect(unsupportedSVE == .unsupported)
  #expect(x64.saveMaskForSwitch().baseFloatingPointAndVector)
}

@Test func extendedVectorUnitsRequireMachineEvidenceAndArchitecturalPossibility() {
  var withoutSVE = ThreadRuntimeState(isa: .aarch64, tcb: 0x4000, availableUnits: [.sme])!
  #expect(withoutSVE.firstUse(.sve) == .unsupported)
  #expect(!withoutSVE.saveMaskForSwitch().sve)
  #expect(withoutSVE.firstUse(.sme) == .trapOnceAndEnable)

  #expect(ThreadRuntimeState(isa: .aarch64, tcb: 0x4000, availableUnits: [.amx]) == nil)
  #expect(ThreadRuntimeState(isa: .x64, tcb: 0x4000, availableUnits: [.sve]) == nil)
  #expect(ThreadRuntimeState(isa: .rv64, tcb: 0x4000, availableUnits: [.amx]) == nil)
  #expect(ThreadRuntimeState(
    isa: .aarch64, tcb: 0x4000, availableUnits: ExtendedVectorUnits(rawValue: 1 << 7)) == nil)
}
