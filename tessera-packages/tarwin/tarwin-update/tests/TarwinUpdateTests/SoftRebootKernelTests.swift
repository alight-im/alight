import Tarboot
import TarwinBoot
import TarwinImage
import TarwinKernelImageFixture
import TarwinSecurity
import TarwinTrainSigning
import TarwinUpdate
import TarwinUpdateAuthority
import Testing

private let instant: Int64 = 1_800_000_000
private func identity(_ tag: UInt8) -> TrainSigningIdentity {
  TrainSigningIdentity(
    rootSeed: [UInt8](repeating: tag, count: 32),
    ed25519Seed: [UInt8](repeating: tag &+ 1, count: 32),
    mldsa65Seed: [UInt8](repeating: tag &+ 2, count: 32), rootName: "Kernel test root \(tag)",
    signerName: "Kernel test signer \(tag)", serial: [0x31, tag], notBefore: instant - 86400,
    notAfter: instant + 86400)!
}
private let release = identity(0x90)
private let user = identity(0xa0)
private var nextTrain: TarwinBoot.TarwinTrainVersion { train(26, 11, 2) }

private struct KernelRoots: EnrolledSigningRoots {
  func signerClass(ofRoot root: UnsafeRawBufferPointer) -> BootSignerClass? {
    if Array(root) == release.root { return .tesseraRelease }
    if Array(root) == user.root { return .userPlatform }
    return nil
  }
}

/// A machine's memory starting at `base`.
private final class Machine: SoftRebootPhysicalMemory {
  let base: UInt64
  let storage: UnsafeMutableRawBufferPointer
  init(base: UInt64 = 0x4000_0000, bytes: Int = 8 << 20) {
    self.base = base
    storage = .allocate(byteCount: bytes, alignment: 65536)
    storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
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

/// A soft reboot's step 2 on a machine of `architecture`: the boot set is
/// in reserved memory with its signature beside it.
private struct Loaded {
  let architecture: KernelImageArchitecture
  let machine = Machine()
  let layout: SoftRebootLayout
  let archive: [UInt8]
  let signature: [UInt8]
  var features: [UInt8]
  var trust = InstallationTrust.standard

  init(
    _ architecture: KernelImageArchitecture, kernel: [UInt8],
    setSigner: TrainSigningIdentity = release, reservedBytes: UInt64 = 6 << 20
  ) {
    self.architecture = architecture
    archive = bootSetArchive(kernel: kernel)
    signature = setSigner.sign(bootSet: archive)!
    layout = SoftRebootLayout(
      reserved: PhysicalExtent(base: machine.base + (1 << 20), length: reservedBytes),
      bootSetSize: UInt64(archive.count), mapEntries: 16, pageSize: imagePage(architecture.machine))!
    machine.bytes(layout.bootSet)!.copyBytes(from: archive)
    features = [UInt8](
      repeating: 0, count: baselineCPUFeatureSetByteCount(architecture.machine))
    let written = features.withUnsafeMutableBytes {
      writeBaselineCPUFeatureSet(architecture.machine, into: $0)
    }
    precondition(written == features.count)
  }

  var bootSet: UnsafeRawBufferPointer { UnsafeRawBufferPointer(machine.bytes(layout.bootSet)!) }

  /// Admit the kernel as the platform does: its notes against this machine
  /// and `train`, its signature against the installation's roots.
  func admit(
    train: TarwinBoot.TarwinTrainVersion = nextTrain, machine elf: UInt16? = nil
  ) -> SoftRebootKernelAdmission {
    let work = UnsafeMutableRawBufferPointer.allocate(
      byteCount: platformTrainAuthorityWorkBytes(signatureBytes: signature.count + 4096),
      alignment: 8)
    defer { work.deallocate() }
    let driver = Array("drivers/nvme".utf8)
    var list = [UInt8](repeating: 0, count: 20)
    list.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
    return driver.withUnsafeBytes { name in
      withUnsafePointer(to: name) { policy in
        list.withUnsafeBytes { revoked in
          signature.withUnsafeBytes { signature in
            features.withUnsafeBytes { features in
              let authority = PlatformTrainAuthority(
                roots: KernelRoots(), trust: trust, revocations: RevocationWireList(revoked)!,
                now: instant, securityFloor: 1,
                bootDrivers: UnsafeBufferPointer(start: policy, count: 1), work: work)!
              let objects = BootSetObjects(archive: bootSet, signature: signature)
              return admitSoftRebootKernel(
                bootSet: bootSet, train: train,
                processor: SoftRebootProcessor(
                  machine: elf ?? architecture.machine, trustedFeatures: features,
                  baselineSupported: true,
                  processVScale: bootVectorScale(machine: architecture.machine))
              ) { kernel, notes in
                authority.kernelImageAdmitted(kernel: kernel, notes: notes, bootSet: objects)
              }
            }
          }
        }
      }
    }
  }
}

private func refusal(_ admission: SoftRebootKernelAdmission) -> SoftRebootKernelRefusal? {
  if case .refused(let why) = admission { return why }
  return nil
}

private let architectures: [KernelImageArchitecture] = [.aarch64, .x64, .rv64]

@Suite struct SoftRebootKernelTests {
  /// The kernel a soft reboot installs is the one `tarboot` would have
  /// installed at the same bases, and it is entered inside its own code.
  @Test(arguments: architectures)
  func placedKernelIsWhatTarbootInstalls(_ architecture: KernelImageArchitecture) throws {
    let kernel = signedKernelImage(architecture, train: nextTrain, signer: release)
    let loaded = Loaded(architecture, kernel: kernel)
    guard case .admitted(let admitted) = loaded.admit() else {
      Issue.record("refused: \(String(describing: refusal(loaded.admit())))")
      return
    }
    let placed = try #require(
      placeSoftRebootKernel(
        admitted, bootSet: loaded.bootSet, layout: loaded.layout, memory: loaded.machine,
        physicalWord: 0x1234_5678_9abc_def1, virtualWord: 0x0fed_cba9_8765_4321))
    #expect(loaded.layout.kernelSpace.contains(placed.physical))
    #expect(placed.physical.base % admitted.alignment == 0)
    #expect(placed.entryOffset < placed.physical.length)
    let positions = try #require(KernelPositions(machine: architecture.machine))
    #expect(positions.region.contains(placed.virtualBase))
    #expect((placed.virtualBase - positions.region.lowerBound) % positions.spacing == 0)

    // Tarboot's installer, on the image file, at the same bases.
    var reference = [UInt8](repeating: 0, count: Int(placed.physical.length))
    let entry = kernel.withUnsafeBytes { file in
      reference.withUnsafeMutableBytes { memory in
        Tarboot.inspectELF(
          file, target: architecture.machine, addressLimit: UInt64(memory.count),
          finalized: false, requiresEntry: true, requiresLoaderRecords: true
        ).flatMap {
          Tarboot.installKernelImage(
            $0, file: file, memory: memory, virtualBase: placed.virtualBase,
            physicalBase: placed.physical.base)
        }
      }
    }
    #expect(entry == placed.entry)
    #expect(Array(loaded.machine.bytes(placed.physical)!) == reference)

    // The jump the trampoline makes lands on that entry (x64's also needs
    // the identity tables its own tests build).
    let isa: SoftRebootISA = architecture == .aarch64 ? .aarch64 : architecture == .x64 ? .x64 : .rv64
    if architecture != .x64 {
      let jump = try #require(
        SoftRebootJump(
          isa: isa, layout: loaded.layout, kernel: placed.physical,
          entryOffset: placed.entryOffset, processor: 0, rv64InterruptLastIdentity: 255))
      #expect(jump.entry == placed.entry)
    }

    // The entered kernel recognizes its own code, and not code that changed.
    let found = installedKernelCodeMatches(
      bootSet: loaded.bootSet, machine: architecture.machine, physical: placed.physical.base,
      memory: loaded.machine)
    #expect(found == placed.physical)
    let code = loaded.machine.bytes(placed.physical)!
    code[Int(placed.entryOffset)] ^= 0x40
    #expect(
      installedKernelCodeMatches(
        bootSet: loaded.bootSet, machine: architecture.machine, physical: placed.physical.base,
        memory: loaded.machine) == nil)
  }

  /// Fresh entropy gives a fresh physical and virtual base (§6.6, §7.6).
  @Test func placementFollowsTheEntropyWords() throws {
    let loaded = Loaded(.x64, kernel: signedKernelImage(.x64, train: nextTrain, signer: release))
    guard case .admitted(let admitted) = loaded.admit() else {
      Issue.record("refused")
      return
    }
    var physical = Set<UInt64>()
    var virtual = Set<UInt64>()
    for word in UInt64(0)..<8 {
      let placed = try #require(
        placeSoftRebootKernel(
          admitted, bootSet: loaded.bootSet, layout: loaded.layout, memory: loaded.machine,
          physicalWord: word &* 0x9e37_79b9_7f4a_7c15, virtualWord: word &* 0xbf58_476d_1ce4_e5b9))
      physical.insert(placed.physical.base)
      virtual.insert(placed.virtualBase)
    }
    #expect(physical.count > 1)
    #expect(virtual.count == 8)
  }

  @Test func kernelOfAnotherTrainIsRefused() {
    let kernel = signedKernelImage(.aarch64, train: train(26, 11, 1), signer: release)
    #expect(refusal(Loaded(.aarch64, kernel: kernel).admit()) == .train)
  }

  @Test func kernelOfAnotherArchitectureOrShapeIsRefused() {
    let kernel = signedKernelImage(.rv64, train: nextTrain, signer: release)
    #expect(refusal(Loaded(.rv64, kernel: kernel).admit(machine: ElfMachine.x64)) == .image)
    let flat = (0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    #expect(refusal(Loaded(.rv64, kernel: flat).admit()) == .image)
  }

  @Test func kernelNeedingAFeatureTheMachineLacksIsRefused() {
    var loaded = Loaded(.x64, kernel: signedKernelImage(.x64, train: nextTrain, signer: release))
    // A machine that reports no features at all.
    loaded.features = [0, 0]
    #expect(refusal(loaded.admit()) == .target)
  }

  /// Decision BO-052: the kernel carries its own signature, by a signer of
  /// the class that signed the boot set.
  @Test func kernelSignedByAnotherClassOrChangedAfterSigningIsRefused() {
    let byUser = signedKernelImage(.aarch64, train: nextTrain, signer: user)
    #expect(refusal(Loaded(.aarch64, kernel: byUser, setSigner: release).admit()) == .signature)
    // The same pair of signers agreeing is admitted on a standard installation.
    if case .refused(let why) = Loaded(.aarch64, kernel: byUser, setSigner: user).admit() {
      Issue.record("refused: \(why)")
    }
    // And not on one that boots only Tessera's trains.
    var certified = Loaded(.aarch64, kernel: byUser, setSigner: user)
    certified.trust = .certified
    #expect(refusal(certified.admit()) == .signature)

    var changed = signedKernelImage(.aarch64, train: nextTrain, signer: release)
    changed[Int(imagePage(ElfMachine.aarch64)) + 40] ^= 1
    #expect(refusal(Loaded(.aarch64, kernel: changed).admit()) == .signature)
  }

  @Test func placementRefusesAnotherCopyAndARangeTooSmall() throws {
    let kernel = signedKernelImage(.x64, train: nextTrain, signer: release)
    let loaded = Loaded(.x64, kernel: kernel)
    guard case .admitted(let admitted) = loaded.admit() else {
      Issue.record("refused")
      return
    }
    let other = Loaded(.x64, kernel: kernel)
    #expect(
      placeSoftRebootKernel(
        admitted, bootSet: other.bootSet, layout: other.layout, memory: other.machine,
        physicalWord: 1, virtualWord: 2) == nil)
    // Reserved memory that holds the boot set and less than the image.
    let small = Loaded(
      .x64, kernel: kernel,
      reservedBytes: (UInt64(loaded.archive.count) + 4095) / 4096 * 4096 + 5 * 4096)
    guard case .admitted(let again) = small.admit() else {
      Issue.record("refused")
      return
    }
    #expect(again.bytes > small.layout.kernelSpace.length)
    #expect(
      placeSoftRebootKernel(
        again, bootSet: small.bootSet, layout: small.layout, memory: small.machine,
        physicalWord: 1, virtualWord: 2) == nil)
  }
}
