// probe-fixture MACHINE IMAGE ROOT LIBRARY
//
// Writes the signed image the loader execution probe judges on a guest of
// MACHINE (`aarch64`, `x64` or `rv64`), the signed ProbeLib framework that
// image imports and the root certificate that guest pins. Nothing is written
// unless the loader, run here on the host, admits both images under that root.
import Foundation
import TarwinLoader
import TarwinSecurity

func fail(_ text: String) -> Never {
  FileHandle.standardError.write(Data((text + "\n").utf8))
  exit(1)
}

/// Whether complete execution admission accepts `image` on `machine` with
/// `root` as the only trust anchor, at an instant inside the leaf's validity.
func admitted(_ image: [UInt8], machine: UInt16, root: [UInt8], requiresEntry: Bool) -> Bool {
  image.withUnsafeBytes { bytes in
    guard
      let inspected = inspectELF(
        bytes, target: machine, addressLimit: UInt64.max, finalized: false,
        requiresEntry: requiresEntry, requiresLoaderRecords: true),
      let sizes = nativeImageAuthenticationBufferSizes(bytes, image: inspected),
      let scratchCount = signingInspectionScratchCount(
        bytes, machine: machine, addressLimit: UInt64.max, finalized: false,
        requiresEntry: requiresEntry),
      let train = LoaderTrainVersion(year: 26, month: 11, week: 1)
    else { return false }
    func raw(_ count: Int) -> UnsafeMutableRawBufferPointer {
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(count, 1), alignment: 16)
      buffer.initializeMemory(as: UInt8.self, repeating: 0)
      return UnsafeMutableRawBufferPointer(rebasing: buffer[0..<count])
    }
    func values<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      raw(count * MemoryLayout<T>.stride).bindMemory(to: T.self)
    }
    let features = raw(baselineCPUFeatureSetByteCount(machine))
    // An empty revocation list of the train: its tag, the train, no
    // identifiers.
    let revocations = raw(20)
    revocations.copyBytes(from: [0x54, 0x52, 0x56, 0x31, 26, 11, 1, 0])
    let policy = raw(2)
    policy.copyBytes(from: Array("[]".utf8))
    guard writeBaselineCPUFeatureSet(machine, into: features) == features.count,
      let list = RevocationWireList(UnsafeRawBufferPointer(revocations))
    else { return false }
    let workspace = NativeImageAuthenticationWorkspace(
      signingMessage: raw(sizes.signingMessageBytes), identityScratch: values(BlakeCv.self, 54),
      ed25519LeafCertificate: raw(sizes.ed25519LeafCertificateBytes),
      mldsa65LeafCertificate: raw(sizes.mldsa65LeafCertificateBytes),
      rootCertificate: raw(sizes.rootCertificateBytes),
      ed25519LeafSubject: raw(sizes.ed25519LeafSubjectBytes),
      mldsa65LeafSubject: raw(sizes.mldsa65LeafSubjectBytes),
      chainWorkA: raw(sizes.chainWorkBytes), chainWorkB: raw(sizes.chainWorkBytes),
      mldsaWork: values(Int32.self, 2048))
    let admission = nativeImageExecutionAdmission(
      bytes, machine: machine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: requiresEntry,
      architectureBaselineSupported: true, trustedFeatures: UnsafeRawBufferPointer(features),
      processVScale: machine == ElfMachine.rv64 ? nil : (machine == ElfMachine.x64 ? 2 : 1),
      authorizedEntitlements: UnsafeRawBufferPointer(policy), currentTrain: train,
      revocations: list, at: 1_795_243_200,
      signerContext: LoaderSignerContext(
        installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false),
      finalizationEvidence: nil, scratch: values(BlakeCv.self, scratchCount),
      authenticationWorkspace: workspace
    ) { presented in
      presented.elementsEqual(root) ? .tesseraRelease : nil
    }
    if case .admitted = admission { return true }
    if case .refused(let cause) = admission {
      FileHandle.standardError.write(Data("refused: \(cause)\n".utf8))
    }
    return false
  }
}

let arguments = CommandLine.arguments
let machines = ["aarch64": ElfMachine.aarch64, "x64": ElfMachine.x64, "rv64": ElfMachine.rv64]
guard arguments.count == 5, let machine = machines[arguments[1]] else {
  fail("usage: probe-fixture aarch64|x64|rv64 IMAGE ROOT LIBRARY")
}
let identity = ProbeIdentity()
let root = identity.rootCertificate
guard let image = signedProbeImage(machine: machine, identity: identity) else {
  fail("the loader does not accept the layout of the \(arguments[1]) probe image")
}
guard let library = signedProbeLibrary(machine: machine, identity: identity) else {
  fail("the loader does not accept the layout of the \(arguments[1]) probe library")
}
guard admitted(image, machine: machine, root: root, requiresEntry: true) else {
  fail("the loader does not admit the \(arguments[1]) probe image")
}
guard admitted(library, machine: machine, root: root, requiresEntry: false) else {
  fail("the loader does not admit the \(arguments[1]) probe library")
}
guard FileManager.default.createFile(atPath: arguments[2], contents: Data(image)),
  FileManager.default.createFile(atPath: arguments[3], contents: Data(root)),
  FileManager.default.createFile(atPath: arguments[4], contents: Data(library))
else { fail("cannot write the fixture") }
