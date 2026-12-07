import KCore
import Tarboot
import TarwinBoot
import TarwinLoader

import Testing

private func singleX64ProcessorHold() -> SecondaryProcessorHold {
  let admitted = [FirmwareProcessor.empty].withUnsafeBufferPointer { inventory in
    admitX64ApplicationProcessorHold(inventory: inventory, bootHardwareID: 0) { id in
      id == 0 ? .running : .notStarted
    }
  }
  guard let admitted else { preconditionFailure("single-processor x64 hold must admit") }
  return .x64(admitted)
}

private func singleAArch64ProcessorHold() -> SecondaryProcessorHold {
  let admitted = [FirmwareProcessor.empty].withUnsafeBufferPointer { inventory in
    admitAArch64SecondaryCPUHold(
      inventory: inventory, bootHardwareID: 0, packedPSCIVersion: 0x0001_0001) { id in
        id == 0 ? .on : .off
      }
  }
  guard let admitted else { preconditionFailure("single-processor aarch64 hold must admit") }
  return .aarch64(admitted)
}

private func singleRV64ProcessorHold() -> SecondaryProcessorHold {
  let admitted = [FirmwareProcessor.empty].withUnsafeBufferPointer { inventory in
    admitRV64SecondaryHartHold(inventory: inventory, bootHardwareID: 0) { id in
      id == 0 ? .started : .stopped
    }
  }
  guard let admitted else { preconditionFailure("single-processor rv64 hold must admit") }
  return .rv64(admitted)
}

private func realDigestInventoryArchive(extraMembers: [InventoryMember]) -> ArchiveBytes {
  var archive = inventoryArchive(extraMembers: extraMembers)
  var scratch = BootBlake3Scratch()
  for path in [
    "kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
    "system.trfs.root", "drivers/nvme", "drivers/ufs",
  ] {
    let name = ArchiveBytes(data: Array(path.utf8), size: UInt64(path.utf8.count))
    let member = findBootMember(archive, name: name)
    guard member.validArchive, member.found,
      let digest = bootBlake3(
        archive, offset: member.offset, length: member.size, scratch: &scratch)
    else { preconditionFailure("test inventory must be complete") }
    for index in 0..<32 { archive.set(member.digestAt + UInt64(index), value: digest[index]) }
  }
  return archive
}

private func preparationLE(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private struct PreparationFixture {
  var archive: ArchiveBytes
  var kernel: [UInt8]
  var nvme: [UInt8]
  var ufs: [UInt8]

  init(nativeMembers: [InventoryMember]? = nil) {
    kernel = kernelImageFixture()
    let drivers = validInventoryDrivers()
    nvme = drivers.nvme
    ufs = drivers.ufs
    archive = realDigestInventoryArchive(
      extraMembers: (nativeMembers ?? bootSetNativeImageMembers())
        + [InventoryMember(path: "kernel", payload: kernel)])
  }
}

private func withPreparedKernelResult(
  _ fixture: borrowing PreparationFixture,
  selection: ProtectedBootSelection = .slot(.a),
  securityFloor: UInt64? = 7,
  measurementSucceeds: Bool = true,
  admissionHook: ((ProtectedBootSetAdmission) -> Bool)? = nil,
  memoryCount: Int = 0x3000,
  virtualBase: UInt64 = 0xffff_8000_0000_0000,
  physicalBase: UInt64 = 0x4000_0000,
  trustedFeatureBytes: [UInt8] = kernelX64FeatureSet,
  processVScale: UInt8? = 2,
  nativeImageHook: ((BootSetMemberRole, UnsafeRawBufferPointer, Tarboot.ImageNotes) -> BootSignerClass?)? = nil,
  archiveSigner: BootSignerClass = .tesseraRelease,
  events: inout [String],
  memory: inout [UInt8],
  body: (KernelBootPreparation) -> Void
) {
  memory = [UInt8](repeating: 0xa5, count: memoryCount)
  fixture.archive.data.withUnsafeBytes { archiveBytes in
    fixture.kernel.withUnsafeBytes { kernelBytes in
      trustedFeatureBytes.withUnsafeBytes { trusted in
        memory.withUnsafeMutableBytes { memoryBytes in
          fixture.nvme.withUnsafeBytes { first in
            fixture.ufs.withUnsafeBytes { second in
              [first, second].withUnsafeBufferPointer { drivers in
                var configScratch = [UInt8](repeating: 0, count: 4096)
                configScratch.withUnsafeMutableBytes { scratch in
                  var digestScratch = BootBlake3Scratch()
                  let result = prepareMeasuredKernelBoot(
                    platform: admittedTestPlatform(),
                    selection: selection,
                    archive: archiveBytes,
                    securityFloor: securityFloor,
                    driverNames: drivers,
                    scratch: scratch,
                    digestScratch: &digestScratch,
                    allowedKernelOptions: { 0 },
                    flagBit: { _ in nil },
                    archiveSignature: { bytes in
                      events.append("signature")
                      let authenticated = bytes.count == fixture.archive.data.count
                        && bytes.baseAddress == archiveBytes.baseAddress
                      return authenticated ? archiveSigner : nil
                    },
                    measure: { bootSet, configuration in
                      events.append("measure")
                      return measurementSucceeds && bootSet.count == archiveBytes.count
                        && configuration.count > 0 && configuration[0] == 123
                    },
                    machine: Tarboot.ElfMachine.x64,
                    currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
                    architectureBaselineSupported: true,
                    trustedFeatures: trusted,
                    processVScale: processVScale,
                    developerMode: false,
                    nativeImageAdmission: { role, file, notes in
                      if let nativeImageHook { return nativeImageHook(role, file, notes) }
                      return .tesseraRelease
                    },
                    kernelAdmission: { file, notes in
                      events.append("kernel")
                      return file.count == kernelBytes.count && notes.signature != nil
                    },
                    afterAdmission: { admission in
                      if let admissionHook {
                        events.append("floor")
                        return admissionHook(admission)
                      }
                      return true
                    },
                    reserveKernel: { geometry in
                      events.append("reserve")
                      guard geometry.bytes == 0x3000, geometry.alignment == 0x1000 else {
                        return nil
                      }
                      return KernelReservation(
                        memory: memoryBytes, virtualBase: virtualBase,
                        physicalBase: physicalBase)
                    })
                  body(result)
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func measuredKernelPreparationFixesProofOrderingAndInstalls() {
  let fixture = PreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var installed: InstalledMeasuredKernel?
  withPreparedKernelResult(
    fixture, events: &events, memory: &memory,
    body: { result in
      guard case .prepared(let kernel) = result else {
        Issue.record("expected prepared measured kernel")
        return
      }
      installed = kernel
    })

  #expect(events == ["signature", "measure", "reserve", "kernel"])
  #expect(installed?.entryPhysical == 0x4000_0002)
  #expect(installed?.virtualBase == 0xffff_8000_0000_0000)
  #expect(installed?.physicalBase == 0x4000_0000)
  #expect(Array(memory[0..<4]) == [1, 2, 3, 4])
  #expect(Array(memory[0x2000..<0x2008]) == preparationLE(0xffff_8000_0000_0010))
  #expect(memory[0x2010...].allSatisfy { $0 == 0 })
}

@Test func measuredKernelPreparationAdvancesConfirmedFloorBeforeMeasurement() {
  let fixture = PreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var sawNormalA = false
  withPreparedKernelResult(
    fixture,
    admissionHook: { admission in
      if case .normal(.a, _) = admission { sawNormalA = true }
      return true
    },
    events: &events,
    memory: &memory,
    body: { result in
      guard case .prepared = result else {
        Issue.record("expected preparation after a discharged floor")
        return
      }
    })
  #expect(sawNormalA)
  #expect(events == ["signature", "floor", "measure", "reserve", "kernel"])

  for outcome: ConfirmedBootFloorAdvance in [
    .floorAtConfirmedVersion, .notConfirmed, .inadmissible,
  ] {
    #expect(confirmedBootFloorAdvancePermitsBoot(outcome))
  }
  for outcome: ConfirmedBootFloorAdvance in [.slotStateUnavailable, .advanceFailed] {
    #expect(!confirmedBootFloorAdvancePermitsBoot(outcome))
  }

  events = []
  var refused = false
  withPreparedKernelResult(
    fixture,
    admissionHook: { _ in false },
    events: &events,
    memory: &memory,
    body: { result in
      if case .securityFloorAdvanceFailed = result { refused = true }
    })
  #expect(refused)
  #expect(events == ["signature", "floor"])
  #expect(memory.allSatisfy { $0 == 0xa5 })
}

@Test func measuredKernelPreparationRefusesBeforeSideEffects() {
  let fixture = PreparationFixture()

  var tampered = fixture.archive
  let kernelName = ArchiveBytes(data: Array("kernel".utf8), size: 6)
  let kernel = findBootMember(tampered, name: kernelName)
  tampered.set(kernel.offset, value: tampered.byteAt(kernel.offset) ^ 1)
  var events: [String] = []
  var memory: [UInt8] = []
  var tamperedRefusal = false
  let tamperedFixture = PreparationFixture()
  var tamperedCopy = tamperedFixture
  tamperedCopy.archive = tampered
  withPreparedKernelResult(
    tamperedCopy, events: &events, memory: &memory,
    body: { result in
      if case .authenticationRefused(.digestInvalid(.kernel)) = result { tamperedRefusal = true }
    })
  #expect(tamperedRefusal)
  #expect(events == ["signature"])
  #expect(memory.allSatisfy { $0 == 0xa5 })

  events = []
  var measurementRefused = false
  withPreparedKernelResult(
    fixture, measurementSucceeds: false, events: &events, memory: &memory,
    body: { result in
      if case .measurementFailed = result { measurementRefused = true }
    })
  #expect(measurementRefused)
  #expect(events == ["signature", "measure"])
  #expect(memory.allSatisfy { $0 == 0xa5 })

  events = []
  var reservationRefused = false
  withPreparedKernelResult(
    fixture, memoryCount: 0x4000, events: &events, memory: &memory,
    body: { result in
      if case .kernelReservationUnavailable = result { reservationRefused = true }
    })
  #expect(reservationRefused)
  #expect(events == ["signature", "measure", "reserve"])
  #expect(memory.allSatisfy { $0 == 0xa5 })

  events = []
  var installationRefused = false
  withPreparedKernelResult(
    fixture, virtualBase: 0xffff_8000_0000_0001, events: &events, memory: &memory,
    body: { result in
      if case .kernelInstallationRefused(.staging(.invalidKernelPlacement)) = result {
        installationRefused = true
      }
    })
  #expect(installationRefused)
  #expect(events == ["signature", "measure", "reserve", "kernel"])
  #expect(memory.allSatisfy { $0 == 0xa5 })
}

@Test func measuredKernelPreparationRefusesNonNativeEarlyImagesBeforeMeasurement() {
  let cases: [(members: [InventoryMember], refusal: BootSetNativeImageRefusal)] = [
    (
      bootSetNativeImageMembers(initProcess: [1, 2, 3]),
      .structuralInspection(.initProcess, .malformedSnapshot)
    ),
    (
      bootSetNativeImageMembers(deviceKitManager: kernelImageFixture(profile: [2, 0])),
      .wrongProfile(.deviceKitManager, actual: 2)
    ),
    (
      bootSetNativeImageMembers(libTessera: kernelImageFixture(profile: [1, 1])),
      .wrongEntryPointShape(.libTessera, requiresEntry: false)
    ),
    (
      bootSetNativeImageMembers(driverImage: kernelImageFixture(profile: [2, 0])),
      .wrongKind(.bootDriver(0), actual: 0)
    ),
  ]

  for scenario in cases {
    let fixture = PreparationFixture(nativeMembers: scenario.members)
    var events: [String] = []
    var memory: [UInt8] = []
    var refusal: BootSetNativeImageRefusal?
    withPreparedKernelResult(fixture, events: &events, memory: &memory) { result in
      if case .nativeImageRefused(let exact) = result { refusal = exact }
    }
    #expect(refusal == scenario.refusal)
    #expect(refusal?.role == scenario.refusal.role)
    #expect(events == ["signature"])
    #expect(memory.allSatisfy { $0 == 0xa5 })
  }

  var missingFeatureSet = kernelX64FeatureSet
  missingFeatureSet[0] -= 1
  missingFeatureSet.removeLast(7)  // two length bytes plus the final `xsave` name
  let featureFixture = PreparationFixture()
  var featureEvents: [String] = []
  var featureMemory: [UInt8] = []
  var featureRefusal: BootSetNativeImageRefusal?
  withPreparedKernelResult(
    featureFixture, trustedFeatureBytes: missingFeatureSet,
    events: &featureEvents, memory: &featureMemory
  ) { result in
    if case .nativeImageRefused(let exact) = result { featureRefusal = exact }
  }
  #expect(featureRefusal == .unsupportedCPUFeature(.initProcess))
  #expect(featureEvents == ["signature"])
  #expect(featureMemory.allSatisfy { $0 == 0xa5 })

  var vectorEvents: [String] = []
  var vectorMemory: [UInt8] = []
  var vectorRefusal: BootSetNativeImageRefusal?
  withPreparedKernelResult(
    featureFixture, processVScale: 1,
    events: &vectorEvents, memory: &vectorMemory
  ) { result in
    if case .nativeImageRefused(let exact) = result { vectorRefusal = exact }
  }
  #expect(vectorRefusal == .incompatibleProcessVScale(.initProcess))
  #expect(vectorEvents == ["signature"])
  #expect(vectorMemory.allSatisfy { $0 == 0xa5 })
}


@Test func measuredKernelPreparationRefusesMalformedInitializersBeforeMeasurement() {
  var initImage = imageWithValidInitializerSection()
  initImage[0x4600] ^= 1  // the initializer section no longer starts with TINI
  let fixture = PreparationFixture(
    nativeMembers: bootSetNativeImageMembers(initProcess: initImage))
  var events: [String] = []
  var memory: [UInt8] = []
  var roles: [BootSetMemberRole] = []
  var refusal: BootSetNativeImageRefusal?
  withPreparedKernelResult(
    fixture,
    nativeImageHook: { role, _, _ in
      roles.append(role)
      return .tesseraRelease
    },
    events: &events,
    memory: &memory
  ) { result in
    if case .nativeImageRefused(let exact) = result { refusal = exact }
  }

  #expect(refusal == .invalidInitializers(.initProcess, .malformedHeader))
  #expect(refusal?.role == .initProcess)
  #expect(roles == [])
  #expect(events == ["signature"])
  #expect(memory.allSatisfy { $0 == 0xa5 })
}

@Test func measuredKernelPreparationAuthenticatesEarlyImagesInRoleOrderBeforeMeasurement() {
  let fixture = PreparationFixture()
  var roles: [BootSetMemberRole] = []
  var events: [String] = []
  var memory: [UInt8] = []
  var refusal: BootSetNativeImageRefusal?
  withPreparedKernelResult(
    fixture,
    nativeImageHook: { role, _, notes in
      roles.append(role)
      return notes.signature != nil && role != .deviceKitManager ? .tesseraRelease : nil
    },
    events: &events,
    memory: &memory
  ) { result in
    if case .nativeImageRefused(let exact) = result { refusal = exact }
  }

  #expect(roles == [.initProcess, .deviceKitManager])
  #expect(refusal == .embeddedSignatureRefused(.deviceKitManager))
  #expect(events == ["signature"])
  #expect(memory.allSatisfy { $0 == 0xa5 })
}

@Test func earlyBootNativeImageSignerMatrixFollowsInstallationAndProfile() {
  #expect(bootEarlyNativeImageSignerAdmission(
    profile: 1, signerClass: .tesseraRelease,
    standardInstallation: false, developerMode: false))
  #expect(bootEarlyNativeImageSignerAdmission(
    profile: 1, signerClass: .userPlatform,
    standardInstallation: true, developerMode: false))
  #expect(!bootEarlyNativeImageSignerAdmission(
    profile: 1, signerClass: .userPlatform,
    standardInstallation: false, developerMode: false))
  #expect(!bootEarlyNativeImageSignerAdmission(
    profile: 2, signerClass: .userPlatform,
    standardInstallation: true, developerMode: false))
  #expect(!bootEarlyNativeImageSignerAdmission(
    profile: 1, signerClass: .developer,
    standardInstallation: true, developerMode: false))
  #expect(bootEarlyNativeImageSignerAdmission(
    profile: 1, signerClass: .developer,
    standardInstallation: false, developerMode: true))
  // Device-key admission requires finalization evidence, while the early
  // boot boundary admits only unfinalized images.
  #expect(!bootEarlyNativeImageSignerAdmission(
    profile: 1, signerClass: .device,
    standardInstallation: true, developerMode: true))
}

@Test func earlyBootSignerMatrixMatchesLoaderMatrixForUnfinalizedImages() {
  let pairs: [(BootSignerClass, TarwinLoader.LoaderSignerClass)] = [
    (.tesseraRelease, .tesseraRelease), (.device, .device),
    (.developer, .developer), (.userPlatform, .userPlatform),
  ]
  for (bootSigner, loaderSigner) in pairs {
    for profile in [UInt8(1), 2] {
      for standard in [false, true] {
        for developer in [false, true] {
          let expected = TarwinLoader.nativeImageSignerAdmission(
            profile: profile, validatedFinalization: false, signerClass: loaderSigner,
            context: TarwinLoader.LoaderSignerContext(
              installationKind: standard ? .standard : .certified,
              deviceKeyIsThisDevice: true, developerMode: developer))
          #expect(bootEarlyNativeImageSignerAdmission(
            profile: profile, signerClass: bootSigner,
            standardInstallation: standard, developerMode: developer) == expected)
        }
      }
    }
  }
}

@Test func measuredKernelPreparationAppliesSignerMatrixBeforeMeasurement() {
  let fixture = PreparationFixture()
  var roles: [BootSetMemberRole] = []
  var events: [String] = []
  var memory: [UInt8] = []
  var refusal: BootSetNativeImageRefusal?
  withPreparedKernelResult(
    fixture,
    nativeImageHook: { role, _, _ in
      roles.append(role)
      return .userPlatform
    },
    archiveSigner: .userPlatform,
    events: &events,
    memory: &memory
  ) { result in
    if case .nativeImageRefused(let exact) = result { refusal = exact }
  }

  // The user platform key may sign system-profile members of its own
  // standard installation, but section 25.3 does not let it sign drivers.
  // The first driver is therefore the exact pre-measurement refusal.
  #expect(roles == [.initProcess, .deviceKitManager, .libTessera, .bootDriver(0)])
  #expect(refusal == .embeddedSignatureRefused(.bootDriver(0)))
  #expect(events == ["signature"])
  #expect(memory.allSatisfy { $0 == 0xa5 })
}

@Test func measuredKernelPreparationAdmitsEarlyImageTrainBeforeCPUEvidence() {
  var newerInit = kernelImageFixture(profile: [1, 0])
  // The fixture's fourth note starts at 0x3064; its nine-byte payload starts
  // twenty bytes later. Build it for a train after the booted one.
  newerInit[0x3078] = 27
  newerInit[0x3079] = 1
  newerInit[0x307a] = 1
  let fixture = PreparationFixture(
    nativeMembers: bootSetNativeImageMembers(initProcess: newerInit))
  var events: [String] = []
  var memory: [UInt8] = []
  var roles: [BootSetMemberRole] = []
  var refusal: BootSetNativeImageRefusal?
  withPreparedKernelResult(
    fixture,
    trustedFeatureBytes: [],
    nativeImageHook: { role, _, _ in
      roles.append(role)
      return .tesseraRelease
    },
    events: &events,
    memory: &memory
  ) { result in
    if case .nativeImageRefused(let exact) = result { refusal = exact }
  }

  // Train refusal precedes CPU-feature evidence: malformed trusted bytes and
  // the signature boundary are never evaluated for the newer image.
  #expect(refusal == .builtForAnotherTrain(.initProcess))
  #expect(roles == [])
  #expect(events == ["signature"])
  #expect(memory.allSatisfy { $0 == 0xa5 })
}

private func handoffTestRegion(_ base: UInt64, _ length: UInt64, type: UInt32 = 2, attrs: UInt64 = 8)
  -> FirmwareRegion
{
  FirmwareRegion(base: base, length: length, type: type, attributes: attrs)
}

@Test func measuredKernelHandoffPublishesProofBoundTBIBAndMap() {
  let fixture = PreparationFixture()
  let page: UInt64 = 4096
  let kernelBase = 4 * page
  let archiveLength = (UInt64(fixture.archive.data.count) + page - 1) & ~(page - 1)
  var events: [String] = []
  var memory: [UInt8] = []
  var handoffPublished = false

  withPreparedKernelResult(
    fixture, physicalBase: kernelBase, events: &events, memory: &memory,
    body: { result in
      var initial = emptyBootInfo()
      initial.year = 26
      initial.month = 11
      initial.week = 1
      initial.rsdp = page
      initial.uefiTable = 7 * page
      initial.entropy0 = 0x746f6f62
      initial.logAddress = 48 * page
      initial.logSize = 64
      initial.security = 2

      var handoff = [UInt8](repeating: 0xaa, count: 8192)
      handoff.withUnsafeMutableBytes { handoffMemory in
        let regions = [handoffTestRegion(page, 64 * page)]
        regions.withUnsafeBufferPointer { regionBuffer in
          guard
            let published = publishMeasuredKernelHandoffAfterFirmwareExit(
              preparation: result,
              processorHold: singleX64ProcessorHold(),
              initialBootInfo: initial,
              regions: regionBuffer,
              handoffMemory: handoffMemory,
              handoffPhysicalBase: 2 * page,
              archive: KernelPhysicalAllocation(base: 8 * page, length: archiveLength),
              kernel: KernelPhysicalAllocation(base: kernelBase, length: 0x3000))
          else { return }
          handoffPublished = true

          #expect(published.tbibPhysical == 2 * page)
          #expect(published.entryPhysical == kernelBase + 2)
          #expect(published.bootInfo.kernelVirtual == 0xffff_8000_0000_0000)
          #expect(published.bootInfo.kernelPhysical == kernelBase)
          #expect(published.bootInfo.bootSet == 8 * page)
          #expect(published.bootInfo.bootSetSize == UInt64(fixture.archive.data.count))
          #expect(published.bootInfo.slot == 0)
          #expect(published.bootInfo.mapAddress == 3 * page)
          #expect(published.memoryMapCount == Int(published.bootInfo.mapCount))

          let block = UnsafeRawBufferPointer(rebasing: handoffMemory[..<4096])
          let map = UnsafeRawBufferPointer(rebasing: handoffMemory[4096..<8192])
          [TarwinTrainVersion.current].withUnsafeBufferPointer { history in
            guard
              let decoded = TarwinBoot.readHandoff(
                block: block, at: 2 * page, map: map, at: 3 * page,
                currentTrain: .current, trainHistory: history)
            else {
              Issue.record("published handoff must read back")
              return
            }
            #expect(decoded.bootSet == published.bootInfo.bootSet)
            #expect(decoded.bootSetSize == published.bootInfo.bootSetSize)
            #expect(decoded.kernelVirtual == published.bootInfo.kernelVirtual)
            #expect(decoded.kernelPhysical == published.bootInfo.kernelPhysical)
            #expect(decoded.mapCount == published.bootInfo.mapCount)
          }
        }
      }
    })

  if !handoffPublished {
    // `events` is passed inout for the preparation call, so its final value can
    // be read only after that access has ended.
    Issue.record("expected measured handoff publication; events=\(events)")
  }
  #expect(events == ["signature", "measure", "reserve", "kernel"])
}

@Test func measuredKernelHandoffRefusesBeforeChangingOutput() {
  let fixture = PreparationFixture()
  let page: UInt64 = 4096
  let kernelBase = 4 * page
  let archiveLength = (UInt64(fixture.archive.data.count) + page - 1) & ~(page - 1)
  var events: [String] = []
  var memory: [UInt8] = []

  withPreparedKernelResult(
    fixture, physicalBase: kernelBase, events: &events, memory: &memory,
    body: { result in
      var initial = emptyBootInfo()
      initial.year = 26
      initial.month = 11
      initial.week = 1
      initial.rsdp = page
      initial.uefiTable = 7 * page
      initial.entropy0 = 0x746f6f62
      initial.logAddress = 48 * page
      initial.logSize = 64
      let handoffArchiveLength = archiveLength

      func attempt(
        kernel: KernelPhysicalAllocation,
        archive: KernelPhysicalAllocation = KernelPhysicalAllocation(base: 8 * page, length: handoffArchiveLength),
        handoffBase: UInt64 = 2 * page,
        handoffBytes: Int = 8192,
        regions: [FirmwareRegion]? = nil,
        preparation: KernelBootPreparation? = nil,
        processorHold: SecondaryProcessorHold? = nil
      ) -> (published: Bool, bytes: [UInt8]) {
        var handoff = [UInt8](repeating: 0xaa, count: handoffBytes)
        let published = handoff.withUnsafeMutableBytes { handoffMemory in
          let mapRegions = regions ?? [handoffTestRegion(page, 64 * page)]
          return mapRegions.withUnsafeBufferPointer { regionBuffer in
            publishMeasuredKernelHandoffAfterFirmwareExit(
              preparation: preparation ?? result,
              processorHold: processorHold ?? singleX64ProcessorHold(),
              initialBootInfo: initial,
              regions: regionBuffer,
              handoffMemory: handoffMemory,
              handoffPhysicalBase: handoffBase,
              archive: archive,
              kernel: kernel) != nil
          }
        }
        return (published, handoff)
      }

      let exact = KernelPhysicalAllocation(base: kernelBase, length: 0x3000)
      for bad in [
        KernelPhysicalAllocation(base: kernelBase + page, length: 0x3000),
        KernelPhysicalAllocation(base: kernelBase, length: 0x2000),
        KernelPhysicalAllocation(base: kernelBase, length: 0x4000),
      ] {
        let attemptResult = attempt(kernel: bad)
        #expect(!attemptResult.published)
        #expect(attemptResult.bytes.allSatisfy { $0 == 0xaa })
      }

      for wrongArchitecture in [singleAArch64ProcessorHold(), singleRV64ProcessorHold()] {
        let wrongProof = attempt(kernel: exact, processorHold: wrongArchitecture)
        #expect(!wrongProof.published)
        #expect(wrongProof.bytes.allSatisfy { $0 == 0xaa })
      }

      let overlapping = attempt(
        kernel: exact,
        archive: KernelPhysicalAllocation(base: 2 * page, length: page))
      #expect(!overlapping.published && overlapping.bytes.allSatisfy { $0 == 0xaa })

      let outsideMap = attempt(
        kernel: exact,
        regions: [handoffTestRegion(page, 7 * page)])
      #expect(!outsideMap.published && outsideMap.bytes.allSatisfy { $0 == 0xaa })

      let short = attempt(kernel: exact, handoffBytes: 4096)
      #expect(!short.published && short.bytes.allSatisfy { $0 == 0xaa })

      let originalRSDP = initial.rsdp
      initial.rsdp = 0
      let noACPI = attempt(kernel: exact)
      #expect(!noACPI.published && noACPI.bytes.allSatisfy { $0 == 0xaa })
      initial.rsdp = originalRSDP
      initial.uefiTable = 0
      let noUEFITable = attempt(kernel: exact)
      #expect(!noUEFITable.published && noUEFITable.bytes.allSatisfy { $0 == 0xaa })
      initial.uefiTable = 7 * page
      initial.entropy0 = 0x746f6f62
      initial.logAddress = 48 * page
      initial.logSize = 64

      initial.entropy0 = 0
      initial.entropy1 = 0
      initial.entropy2 = 0
      initial.entropy3 = 0
      initial.entropy4 = 0
      initial.entropy5 = 0
      initial.entropy6 = 0
      initial.entropy7 = 0
      let noSeed = attempt(kernel: exact)
      #expect(!noSeed.published && noSeed.bytes.allSatisfy { $0 == 0xaa })
      initial.entropy0 = 0x746f6f62
      initial.logSize = 0
      let noEventLog = attempt(kernel: exact)
      #expect(!noEventLog.published && noEventLog.bytes.allSatisfy { $0 == 0xaa })
      initial.logSize = 64
      initial.logAddress = 0
      let unownedEventLog = attempt(kernel: exact)
      #expect(!unownedEventLog.published && unownedEventLog.bytes.allSatisfy { $0 == 0xaa })
      initial.logAddress = 48 * page

      let unmeasured = attempt(kernel: exact, preparation: .measurementFailed)
      #expect(!unmeasured.published && unmeasured.bytes.allSatisfy { $0 == 0xaa })
    })
}

private struct TransferPhysicalMemory: ByteSource {
  var bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func put64(_ offset: UInt64, _ value: UInt64) {
    for i in 0..<8 { bytes[Int(offset) + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
  }
}

private func transferIdentityMemory() -> TransferPhysicalMemory {
  var memory = TransferPhysicalMemory(bytes: [UInt8](repeating: 0, count: 0x10000))
  memory.put64(0x1000, 0x2000 | 3)
  memory.put64(0x2000, 0x3000 | 3)
  memory.put64(0x3000, 0x4000 | 3)
  for i in 0..<16 { memory.put64(0x4000 + UInt64(i * 8), UInt64(i * 0x1000) | 3) }
  return memory
}

@Test func measuredKernelTransferRequiresLiveEntryProofBeforeControlTransfer() {
  let fixture = PreparationFixture()
  let page: UInt64 = 4096
  let kernelBase = 4 * page
  let archiveLength = (UInt64(fixture.archive.data.count) + page - 1) & ~(page - 1)
  var events: [String] = []
  var memory: [UInt8] = []
  var handoffPublished = false

  withPreparedKernelResult(
    fixture, physicalBase: kernelBase, events: &events, memory: &memory,
    body: { result in
      var initial = emptyBootInfo()
      initial.year = 26
      initial.month = 11
      initial.week = 1
      initial.rsdp = page
      initial.uefiTable = 7 * page
      initial.entropy0 = 0x746f6f62
      initial.logAddress = 48 * page
      initial.logSize = 64
      var handoffBytes = [UInt8](repeating: 0, count: 8192)
      handoffBytes.withUnsafeMutableBytes { handoffMemory in
        [handoffTestRegion(page, 64 * page)].withUnsafeBufferPointer { regions in
          guard let published = publishMeasuredKernelHandoffAfterFirmwareExit(
            preparation: result,
            processorHold: singleX64ProcessorHold(),
            initialBootInfo: initial,
            regions: regions,
            handoffMemory: handoffMemory,
            handoffPhysicalBase: 2 * page,
            archive: KernelPhysicalAllocation(base: 8 * page, length: archiveLength),
            kernel: KernelPhysicalAllocation(base: kernelBase, length: 0x3000))
          else { return }
          handoffPublished = true

          let physical = transferIdentityMemory()
          func evidence(rdi: UInt64, globalPaging: Bool = false) -> X64KernelEntryEvidence {
            X64KernelEntryEvidence(
              cr0: 1 | (1 << 31), cr3: 0x1000, cr4: globalPaging ? (UInt64(1) << 7) : 0,
              efer: (1 << 8) | (1 << 10), rflags: 2,
              rdi: rdi, tbibPhysical: 2 * page, codeSegmentIs64Bit: true)
          }
          var transferred: (entry: UInt64, tbib: UInt64)?
          let transferredResult = transferX64MeasuredKernel(
            handoff: published, processorHold: singleX64ProcessorHold(), evidence: evidence(rdi: 2 * page), physicalMemory: physical
          ) { entry, tbib in
            transferred = (entry, tbib)
            return true
          }
          #expect(transferredResult == .transferEntered)
          #expect(transferred?.entry == kernelBase + 2 && transferred?.tbib == 2 * page)

          transferred = nil
          #expect(transferX64MeasuredKernel(
            handoff: published, processorHold: singleX64ProcessorHold(), evidence: evidence(rdi: 3 * page), physicalMemory: physical
          ) { _, _ in true } == .refused)
          #expect(transferred == nil)
          #expect(transferX64MeasuredKernel(
            handoff: published, processorHold: singleX64ProcessorHold(),
            evidence: evidence(rdi: 2 * page, globalPaging: true), physicalMemory: physical
          ) { _, _ in true } == .refused)
          #expect(transferX64MeasuredKernel(
            handoff: published, processorHold: singleX64ProcessorHold(), evidence: evidence(rdi: 2 * page), physicalMemory: physical
          ) { _, _ in false } == .transferFailed)
          var cacheQueried = false
          #expect(transferAArch64MeasuredKernel(
            handoff: published,
            processorHold: singleX64ProcessorHold(),
            evidence: AArch64KernelEntryEvidence(
              currentEL: 8, sctlrEL2: 0, daif: 0xc0, x0: 2 * page, tbibPhysical: 2 * page),
            cacheCleanToPointOfCoherency: { _ in cacheQueried = true; return true }
          ) { _, _ in true } == .refused)
          #expect(!cacheQueried)
        }
      }
    })
  if !handoffPublished {
    Issue.record("expected measured handoff publication; events=\(events)")
  }
}

// Decision BO-081: the panic record region on a UEFI machine.
@Test func measuredKernelHandoffNamesThePanicRecordRegionAndThePreviousRecord() {
  let fixture = PreparationFixture()
  let page: UInt64 = 4096
  let kernelBase = 4 * page
  let archiveLength = (UInt64(fixture.archive.data.count) + page - 1) & ~(page - 1)
  let regionBase = 8 * page + archiveLength + page
  let region = KernelPhysicalAllocation(base: regionBase, length: 4 * page)
  let memoryEnd = regionBase + 16 * page
  var events: [String] = []
  var memory: [UInt8] = []

  withPreparedKernelResult(
    fixture, physicalBase: kernelBase, events: &events, memory: &memory,
    body: { result in
      func publish(
        stated: UInt64, region: KernelPhysicalAllocation?,
        regions: [FirmwareRegion]? = nil
      ) -> (kinds: [(UInt64, UInt64)], stated: UInt64)? {
        var initial = emptyBootInfo()
        initial.year = 26
        initial.month = 11
        initial.week = 1
        initial.rsdp = page
        initial.uefiTable = 7 * page
        initial.entropy0 = 0x746f6f62
        // Keep the log outside the archive, kernel, handoff and panic-record
        // objects named by this fixture; ownership overlap is refusal evidence.
        initial.logAddress = memoryEnd - page
        initial.logSize = 64
        initial.security = 2
        initial.panicRecord = stated
        var handoff = [UInt8](repeating: 0xaa, count: 8192)
        return handoff.withUnsafeMutableBytes { handoffMemory in
          (regions ?? [handoffTestRegion(page, memoryEnd - page)]).withUnsafeBufferPointer {
            regionBuffer -> (kinds: [(UInt64, UInt64)], stated: UInt64)? in
            guard
              publishMeasuredKernelHandoffAfterFirmwareExit(
                preparation: result,
                processorHold: singleX64ProcessorHold(),
                initialBootInfo: initial,
                regions: regionBuffer,
                handoffMemory: handoffMemory,
                handoffPhysicalBase: 2 * page,
                archive: KernelPhysicalAllocation(base: 8 * page, length: archiveLength),
                kernel: KernelPhysicalAllocation(base: kernelBase, length: 0x3000),
                panicRecord: region) != nil
            else {
              #expect(handoffMemory.allSatisfy { $0 == 0xaa })
              return nil
            }
            let block = UnsafeRawBufferPointer(rebasing: handoffMemory[..<4096])
            let map = UnsafeRawBufferPointer(rebasing: handoffMemory[4096..<8192])
            return [TarwinTrainVersion.current].withUnsafeBufferPointer { history in
              // The kernel's reader accepts the block, and the map it walks
              // holds the region as its own extent.
              guard
                let decoded = TarwinBoot.readHandoff(
                  block: block, at: 2 * page, map: map, at: 3 * page,
                  currentTrain: .current, trainHistory: history)
              else { return nil }
              var found: [(UInt64, UInt64)] = []
              for index in 0..<Int(decoded.mapCount) {
                let at = index * 32
                if map.loadUnaligned(fromByteOffset: at + 16, as: UInt32.self) == 9 {
                  found.append(
                    (
                      map.loadUnaligned(fromByteOffset: at, as: UInt64.self),
                      map.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)
                    ))
                }
              }
              return (found, decoded.panicRecord)
            }
          }
        }
      }

      // A region with a record: the map names the region, offset 208 the
      // record.
      let withRecord = publish(stated: region.base, region: region)
      #expect(withRecord?.kinds.count == 1)
      #expect(withRecord?.kinds.first?.0 == region.base)
      #expect(withRecord?.kinds.first?.1 == region.length)
      #expect(withRecord?.stated == region.base)
      // A region without one.
      let empty = publish(stated: 0, region: region)
      #expect(empty?.kinds.count == 1)
      #expect(empty?.stated == 0)
      // No region: nothing of that type, nothing stated.
      let none = publish(stated: 0, region: nil)
      #expect(none != nil)
      #expect(none?.kinds.isEmpty == true)

      // A record stated without its region, or somewhere else, a region
      // over the kernel, and a region firmware does not hold as loader
      // memory are refused with nothing written.
      #expect(publish(stated: region.base, region: nil) == nil)
      #expect(publish(stated: region.base + page, region: region) == nil)
      #expect(
        publish(stated: 0, region: KernelPhysicalAllocation(base: kernelBase, length: page))
          == nil)
      #expect(
        publish(
          stated: 0, region: region,
          regions: [
            handoffTestRegion(page, regionBase - page),
            handoffTestRegion(regionBase, 4 * page, type: 7),
            handoffTestRegion(regionBase + 4 * page, 12 * page),
          ]) == nil)
    })
}

@Test func uefiPanicRecordRegionIsRememberedOrPlacedInTheLargestFreeExtent() {
  let mib: UInt64 = 1 << 20
  // Only an exact non-volatile plus boot-services, page-aligned address is
  // a remembered region: UEFI's attribute bits are NON_VOLATILE=1,
  // BOOTSERVICE_ACCESS=2 and RUNTIME_ACCESS=4.
  let remembered = rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: 64 * mib)
  #expect(remembered == 64 * mib)
  #expect(
    rememberedPanicRecordBase(
      status: 0x8000_0000_0000_000e, attributes: 3, size: 8, value: 64 * mib) == nil)
  // Runtime-reachable: an operating system could have rewritten it. Without
  // the non-volatile bit the address does not survive the reset at all.
  #expect(rememberedPanicRecordBase(status: 0, attributes: 7, size: 8, value: 64 * mib) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 6, size: 8, value: 64 * mib) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 2, size: 8, value: 64 * mib) == nil)
  // Runtime access without boot-services access is not a variable firmware
  // can even expose to the boot loader.
  #expect(rememberedPanicRecordBase(status: 0, attributes: 4, size: 8, value: 64 * mib) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 3, size: 4, value: 64 * mib) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: 64 * mib + 1) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: 0) == nil)
  // Fresh placement never uses the first MiB, so a variable naming it cannot
  // be the address of a region a previous boot of this tarboot handed over.
  #expect(rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: 4096) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: mib - 4096) == nil)
  #expect(rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: mib) == mib)
  #expect(
    rememberedPanicRecordBase(status: 0, attributes: 3, size: 8, value: UInt64.max - 4095) == nil)

  func place(_ regions: [FirmwareRegion]) -> UInt64? {
    regions.withUnsafeBufferPointer { freshPanicRecordBase($0) }
  }
  let free: UInt32 = 7
  // The largest free extent of ordinary RAM wins, wherever it lies, and the
  // region starts at its bottom; loader, persistent and too-small extents
  // are never chosen.
  let chosen = place([
    handoffTestRegion(0, mib / 2, type: free),
    handoffTestRegion(2 * mib, 8 * mib, type: free),
    handoffTestRegion(16 * mib, 64 * mib, type: 2),
    handoffTestRegion(128 * mib, 32 * mib, type: free),
    handoffTestRegion(256 * mib, 512 * mib, type: free, attrs: 0x8008),
    handoffTestRegion(1024 * mib, 16 * mib, type: free),
  ])
  #expect(chosen == 128 * mib)
  // The first MiB is never used, even inside the largest extent.
  #expect(place([handoffTestRegion(0, 64 * mib, type: free)]) == mib)
  // What it returns always holds the whole region inside one free extent.
  #expect(place([handoffTestRegion(0, 2 * mib - 4096, type: free)]) == nil)
  #expect(place([handoffTestRegion(4 * mib, mib, type: free)]) == 4 * mib)
  #expect(place([handoffTestRegion(4 * mib, mib - 4096, type: free)]) == nil)
  #expect(place([]) == nil)
}

@Test func freshPanicRecordPlacementScalesWithTheFirmwareMap() {
  // A firmware map of a large machine: thousands of descriptors.
  var regions: [FirmwareRegion] = []
  for index in 0..<16384 {
    regions.append(
      handoffTestRegion(
        UInt64(index) << 24, UInt64(1 + index % 7) << 20, type: index % 3 == 0 ? 7 : 2))
  }
  let clock = ContinuousClock()
  var found: UInt64?
  let elapsed = clock.measure {
    for _ in 0..<64 { found = regions.withUnsafeBufferPointer { freshPanicRecordBase($0) } }
  }
  #expect(found != nil)
  #expect(elapsed < .seconds(2))
}
