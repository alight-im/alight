// The release side of the soft-reboot probe (tests/SoftRebootProbe): turns
// the static position-independent link of the probe's new kernel into a
// kernel image of train 26.11.2 with the kernel's linker, signs it, packs it
// into the slot B boot set of that train as `tarboot` reads one (Tarwin
// §6.3), signs the set and the train's manifest with the same development
// platform key, and writes what the probe's machine holds.
//
//   tarwin-probe-train <kernel link> <output directory>
//
// Written to the directory:
//   boot-b.tir, boot-b.sig     the boot set and its detached signature
//   train.ttrn, train.sig      the slot B manifest and its detached signature
//   root.der                   the root the installation enrolls
//   stranger.der               a root that signed nothing
//   revoked.trv                the running train's revocation list (empty)
//   instant.bin                the trusted instant, seconds, 8 bytes little-endian
//
// The key is derived from fixed bytes: it is the probe's, and no installation
// enrolls it.

import Foundation
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinImageLink
import TarwinTrainSigning
import TarwinUpdate
import TarwinUpdateAuthority

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data(("tarwin-probe-train: " + message + "\n").utf8))
  exit(status)
}

func sha256(_ bytes: [UInt8]) -> Digest256 { bytes.withUnsafeBytes { SHA256.hash($0) } }

let arguments = CommandLine.arguments
guard arguments.count == 3 else { stop(2, "usage: tarwin-probe-train <kernel link> <output directory>") }
guard let link = try? Data(contentsOf: URL(fileURLWithPath: arguments[1])), link.count >= 64 else {
  stop(1, "cannot read \(arguments[1])")
}
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)

let instant: Int64 = 1_800_000_000
let securityVersion: UInt64 = 7
func identity(_ tag: UInt8, _ name: String) -> TrainSigningIdentity {
  guard
    let made = TrainSigningIdentity(
      rootSeed: [UInt8](repeating: tag, count: 32),
      ed25519Seed: [UInt8](repeating: tag &+ 1, count: 32),
      mldsa65Seed: [UInt8](repeating: tag &+ 2, count: 32), rootName: name + " root",
      signerName: name + " train signer", serial: [0x29, 0x03], notBefore: instant - 86_400,
      notAfter: instant + 90 * 86_400)
  else { stop(1, "cannot derive the signing identity") }
  return made
}
let signer = identity(0x50, "Soft-reboot probe")
let stranger = identity(0x70, "Unenrolled")

// The kernel image: the link converted for the architecture its header
// names, built for and expiring with the train, and signed by the signer of
// the boot set (decision BO-052).
let architecture: KernelImageArchitecture
switch UInt16(link[18]) | UInt16(link[19]) << 8 {
case KernelImageArchitecture.aarch64.machine: architecture = .aarch64
case KernelImageArchitecture.x64.machine: architecture = .x64
case KernelImageArchitecture.rv64.machine: architecture = .rv64
default: stop(1, "\(arguments[1]) is not a kernel link for a Tarwin architecture")
}
let kernelTrain = KernelImageVersion(year: 26, month: 11, week: 2)
guard
  let metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: kernelTrain, tirVersion: kernelTrain, expiryTrain: kernelTrain)
else { stop(1, "no baseline target for the architecture") }
let kernel: [UInt8]
do {
  let linked = try linkKernelImage(Array(link), architecture: architecture, metadata: metadata)
  let prepared = try prepareImageSignature(
    linked.bytes, architecture: architecture, chain: signer.certificateChain)
  guard let values = signer.signatures(over: prepared.message) else {
    stop(1, "cannot sign the kernel image")
  }
  kernel = try completeImageSignature(prepared, ed25519: values.ed25519, mldsa65: values.mldsa65)
} catch { stop(1, "cannot make the kernel image: \(error)") }

// The boot set: every member `tarboot` requires of a release set, with the
// probe machine's boot-storage driver.
let systemRoot = sha256(Array("system image root of train 26.11.2".utf8))
var rootBytes = [UInt8](repeating: 0, count: 32)
rootBytes.withUnsafeMutableBytes { systemRoot.write(into: $0, at: 0) }
let configuration =
  "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":\(securityVersion),\"slot\":\"B\"}"
let archive: [UInt8]
do {
  archive = try packBootSetArchive([
    BootSetMember(path: "kernel", bytes: kernel),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "tessera.init", bytes: Array("probe init".utf8)),
    BootSetMember(path: "devicekit.manager", bytes: Array("probe manager".utf8)),
    BootSetMember(path: "LibTessera", bytes: Array("probe library".utf8)),
    BootSetMember(path: "system.trfs.root", bytes: rootBytes),
    BootSetMember(path: "drivers/virtio-blk", bytes: Array("probe driver".utf8)),
  ])
} catch { stop(1, "cannot pack the boot set: \(error)") }
guard let archiveSignature = signer.sign(bootSet: archive) else { stop(1, "cannot sign the boot set") }
guard let kernelDigest = archive.withUnsafeBytes({ kernelImageDigest(ofBootSet: $0) }) else {
  stop(1, "the packed boot set names no kernel")
}

// The manifest. The train's delta was applied when the train was installed,
// before the probe begins; a soft reboot does not read it, so the manifest
// only names one.
guard let old = TarwinTrainVersion(year: 26, month: 11, week: 1),
  let new = TarwinTrainVersion(year: 26, month: 11, week: 2),
  let window = TrainWindow(first: old).advanced(to: new),
  let manifest = TrainManifest(
    window: window, slot: .b, kernelChanged: true, firmwareChanged: false, tarbootChanged: false,
    securityVersion: securityVersion, bootSetSize: UInt64(archive.count),
    bootSetDigest: sha256(archive), bootSetSignatureSize: UInt64(archiveSignature.count),
    bootSetSignatureDigest: sha256(archiveSignature), kernelDigest: kernelDigest,
    systemCallTable: runningSystemCallTable,
    baseRoot: sha256(Array("system image root of train 26.11.1".utf8)), targetRoot: systemRoot,
    deltaSize: UInt64(systemDeltaHeaderBytes + systemSectorBytes),
    deltaDigest: sha256(Array("system image delta of train 26.11.2".utf8)))
else { stop(1, "cannot describe the train") }
var record = [UInt8](repeating: 0, count: trainManifestBytes)
guard record.withUnsafeMutableBytes({ manifest.encode(into: $0) }) else {
  stop(1, "cannot encode the manifest")
}
// The probe's train is not a release: the change log it is signed with
// records the two trains the probe invents.
var changes = "# Soft-reboot probe changes\n\n"
for train in [old, new] {
  changes += "## \(train.year).\(train.month).\(train.week)\n\n"
  for raw in 0..<UInt8(ChangeLogHeading.count) {
    changes += "\(ChangeLogHeading(rawValue: raw)!.name): none.\n\n"
  }
}
guard case .signed(let recordSignature) = signer.sign(manifest: record, changes: Array(changes.utf8))
else { stop(1, "cannot sign the manifest") }

// An empty revocation list of the running train.
var revoked = [UInt8](repeating: 0, count: 20)
revoked.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, old.year, old.month, old.week])

func write(_ name: String, _ bytes: [UInt8]) {
  do { try Data(bytes).write(to: output.appendingPathComponent(name)) } catch {
    stop(1, "cannot write \(name): \(error.localizedDescription)")
  }
}
write("boot-b.tir", archive)
write("boot-b.sig", archiveSignature)
write("train.ttrn", record)
write("train.sig", recordSignature)
write("root.der", signer.root)
write("stranger.der", stranger.root)
write("revoked.trv", revoked)
write("instant.bin", withUnsafeBytes(of: instant.littleEndian) { Array($0) })
