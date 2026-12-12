import Foundation
import Tarboot
import TarwinBoot
import TarwinImage
import TarwinImageHost
import TarwinImageLink
import TarwinImageStage

// tarwin-image-stage <aarch64|x64|rv64> <kernel-image> <memory-image>
//     --load <address> --ram <start>:<bytes> [--seed <hex>] [--firmware-table <address>]
//     [--uefi-system-table <address>] [--device-tree <file>] [--boot-set <file>]
//     [--driver <archive-path>...]
//     [--signature <tsg1> --enrolled-root <class>=<der>...
//      --revocations <trv1> --at <unix-time>]
//     [--panic-record <bytes>] [--machine-entry] [--machine-reset <address>]
//     [--machine-clint <address>] [--debug-console]
//
// Stages a kernel image the way tarboot hands it off (Tarwin §6.6, §7.6) and
// writes the result as one flat memory image to be placed at `--load`:
//
//   +0          entry code: establishes the entry-state register that carries
//               the boot information block and jumps to the kernel entry
//   +1 page     the boot information block (TBIB)
//   +2 pages    the memory map: staging code, the kernel's placement and
//               firmware-table backing reserved, the block and map boot
//               information, the boot set as itself, other --ram usable
//   +3 pages    the boot set: empty without --boot-set, otherwise the exact
//               archive padded only by the zero tail of its last page
//   ...         with --boot-set: the measured boot's crypto-agile event log,
//               reserved whole-page backed
//   ...         with --device-tree: the device tree, as reserved backing
//   ...         x64 only: the exact identity tables of the entered extents
//   ...         the kernel, installed by tarboot's own loader at a physical
//               position and a virtual base both drawn from the seed
//
// On x64 the image starts with a Multiboot header and the entry code first
// takes the processor from 32-bit protected mode to long mode over those
// identity tables, which is the state §6.6 hands the kernel in. Only the
// handoff objects and the kernel extent translate: aligned 2 MiB blocks
// wholly inside one extent use large pages and edge blocks use small pages,
// so no hole or unrelated memory is rounded into the map.
//
// --device-tree (aarch64, rv64) hands the kernel that flattened device tree
// the way tarboot hands over the firmware's: canonicalized into overlay-capable
// backing when a boot set is present, with every authenticated dtoverlays/
// member merged in boot-set application order, named by the block and listed
// in the memory map as reserved backing.
// --firmware-table instead names an aligned machine-resident root outside the
// flat image (the RSDP on x64); its structural prefix receives page-rounded
// reserved backing carved out of usable memory. x64 also carries the fixed
// UEFI system-table root of BO-037: --uefi-system-table names a resident one,
// while a missing one uses the same zeroed stand-in page as a missing RSDP at
// a disjoint aligned offset. Without either form of firmware evidence the
// stand-in holds no table and is reserved as a bring-up compatibility
// artifact.
//
// --boot-set streams one TIRA archive into the sparse handoff image and
// publishes its exact byte count. The archive must verify as a complete
// section 6.3 boot set for the target under the installation's ordered
// --driver policy, and its kernel member must be exactly the kernel image
// being staged. Its admitted configuration supplies the TBIB slot, kernel
// options and debug-image bit, as tarboot's measured handoff does. The
// archive and that exact canonical
// configuration are recorded in PCR 8 then PCR 9 order in the handed-off TCG
// event log; --developer-mode adds the measured developer-mode statement and
// its security-state bit. With --signature the archive is not interpreted
// until its detached TSG1 proof authenticates against independently supplied
// enrolled roots, canonical revocations and a trusted Unix instant; the kernel
// member's embedded proof must authenticate to the same signer class, and
// every non-kernel native image's embedded proof authenticates during
// inventory verification. The tool enrolls nothing itself: without those
// independent policy inputs a boot set remains internal bring-up evidence
// rather than boot authority.
//
// --panic-record reserves that many bytes at the end of --ram as the memory
// map's panic-record extent (§28.4). The staged image does not cover it, so
// an emulator that reloads the image on reset leaves it as the kernel wrote it.
//
// --debug-console reserves a 640 by 480, format-0 framebuffer immediately
// before the panic-record extent, describes it in the block and sets the
// block's debug-image bit, as a signed debug boot set would (§6.6). With a
// real boot set the archive's configuration must carry that signed debug
// flag; the tool never manufactures debug evidence a release configuration
// refused. The memory map keeps the aperture reserved, never usable.
//
// --machine-entry (rv64) enters in M-mode with no supervisor firmware: the
// staging code is then the machine-mode stand-in of MachineFirmware.swift.
// Every hart of the machine enters it; hart 0 goes on to the kernel. With
// --machine-reset it answers the SBI system-reset call through a SiFive
// test finisher at that address: shutdown is its power-down command, while
// cold and warm reboot are its reset command. With --machine-clint it
// answers SBI HSM, IPI, RFENCE and TIME: the other harts wait,
// stopped, for the kernel's `hart_start`, while cross-hart operations use
// each target's `msip` in the CLINT at that address as M-mode delivery
// evidence and `set_timer` programs that hart's `mtimecmp` there. Timer
// expiry reaches M-mode, which retires the machine comparator event and
// raises the supervisor timer interrupt. A future replacement deadline
// clears the older supervisor pending bit exactly as SBI requires. HSM
// start and non-retentive resume addresses outside the staged RAM are
// invalid-address input. Every other SBI call is answered "not supported".
//
// It exists so that a linked kernel can be booted under an emulator without
// firmware. Everything the kernel validates is produced by the code tarboot
// uses: the image is inspected and relocated by Tarboot, the block is encoded
// by TarwinBoot. A signed image is admitted only after its own hybrid proof
// verifies against the leaf keys of the chain it carries; chain enrollment
// remains the platform boot chain's separate decision, exactly as it is on
// hardware. An unsigned image remains admissible for kernel bring-up because
// this tool is that bring-up's firmware stand-in, not a production verifier.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-stage: \(message)\n".utf8))
  exit(1)
}

func authenticationEvidenceMessage(
  _ rejection: BootSetArchiveAuthenticationEvidenceRejection
) -> String {
  switch rejection {
  case .unreadableFile(let path): return "cannot read \(path)"
  case .missingRevocations: return "--signature needs --revocations"
  case .invalidAuthenticationTime: return "--signature needs --at as a decimal trusted Unix time"
  case .noEnrolledRoots: return "--signature needs at least one --enrolled-root"
  case .malformedEnrolledRoot: return "--enrolled-root needs <class>=<der-file>"
  case .unknownEnrolledRootClass(let className): return "unknown enrolled-root class \(className)"
  }
}

func number(_ text: String) -> UInt64? {
  text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
}

func put64(_ value: UInt64, at offset: Int, into bytes: inout [UInt8]) {
  for byte in 0..<8 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
}

func put32(_ value: UInt32, at offset: Int, into bytes: inout [UInt8]) {
  for byte in 0..<4 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
}

func writeBytes(_ bytes: [UInt8], at offset: UInt64, to output: FileHandle) -> Bool {
  guard !bytes.isEmpty else { return true }
  do {
    try output.seek(toOffset: offset)
    try output.write(contentsOf: Data(bytes))
    return true
  } catch {
    return false
  }
}


var positional: [String] = []
var options: [String: String] = [:]
var driverNames: [String] = []
var enrolledRootArguments: [String] = []
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
  if argument.hasPrefix("--") {
    if argument == "--machine-entry" || argument == "--debug-console"
      || argument == "--developer-mode"
    {
      options[String(argument.dropFirst(2))] = ""
      continue
    }
    guard let value = arguments.next() else { fail("\(argument) needs a value") }
    if argument == "--driver" {
      driverNames.append(value)
    } else if argument == "--enrolled-root" {
      enrolledRootArguments.append(value)
    } else {
      options[String(argument.dropFirst(2))] = value
    }
  } else {
    positional.append(argument)
  }
}
guard positional.count == 3 else {
  fail(
    "usage: tarwin-image-stage <aarch64|x64|rv64> <kernel-image> <memory-image> --load <address> --ram <start>:<bytes> [--seed <hex>] [--firmware-table <address>] [--uefi-system-table <address>] [--device-tree <file>] [--boot-set <file> [--driver <archive-path>...] [--signature <tsg1> --enrolled-root <class>=<der>... --revocations <trv1> --at <unix-time>]] [--panic-record <bytes>] [--machine-entry] [--machine-reset <address>] [--machine-clint <address>] [--debug-console] [--developer-mode]"
  )
}
let architecture: KernelImageArchitecture
switch positional[0] {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: fail("unknown architecture \(positional[0])")
}
for key in options.keys where !["load", "ram", "seed", "firmware-table", "uefi-system-table", "device-tree", "boot-set", "signature", "revocations", "at", "machine-entry", "panic-record", "machine-reset", "machine-clint", "debug-console", "developer-mode"]
  .contains(key) {
  fail("unknown option --\(key)")
}
guard architecture == .rv64 || options["machine-entry"] == nil else {
  fail("--machine-entry is for rv64")
}
guard driverNames.isEmpty || options["boot-set"] != nil else {
  fail("--driver needs --boot-set")
}
guard options["signature"] == nil || options["boot-set"] != nil else {
  fail("--signature needs --boot-set")
}
guard options["boot-set"] != nil
  || (options["revocations"] == nil && options["at"] == nil && enrolledRootArguments.isEmpty)
else { fail("--enrolled-root, --revocations and --at need --boot-set --signature") }
let page = architecture.pageBytes
guard let load = options["load"].flatMap(number), load % page == 0, load != 0 else {
  fail("--load needs a page-aligned address")
}
let ramParts = (options["ram"] ?? "").split(separator: ":").map(String.init)
guard ramParts.count == 2, let ramStart = number(ramParts[0]), let ramBytes = number(ramParts[1]),
  ramBytes != 0, ramStart <= load, load - ramStart < ramBytes,
  ramStart <= UInt64.max - ramBytes
else { fail("--ram needs <start>:<bytes> containing --load") }
var panicBytes: UInt64 = 0
if let text = options["panic-record"] {
  guard let bytes = number(text), bytes != 0, bytes % page == 0, bytes < ramBytes else {
    fail("--panic-record needs a whole number of pages inside --ram")
  }
  panicBytes = bytes
}
// The debug console's framebuffer is a reserved aperture immediately before
// the panic-record extent. It is outside what the kernel and usable memory
// may occupy, exactly as a firmware framebuffer kept out of usable memory is.
let debugConsole = options["debug-console"] != nil
let framebufferWidth: UInt32 = 640
let framebufferHeight: UInt32 = 480
let framebufferStride: UInt32 = 640
let framebufferFormat: UInt32 = 0
let framebufferPixels = UInt64(framebufferStride) * UInt64(framebufferHeight) * 4
let framebufferBytes = debugConsole ? (framebufferPixels + page - 1) & ~(page - 1) : 0
// Compare in subtractive form: `--ram` and `--panic-record` are bounded
// input integers, not memory sizes small enough to make addition overflow
// impossible. A wrapped sum must never make an end-of-RAM reservation fit.
guard framebufferBytes < ramBytes - panicBytes else {
  fail("--debug-console and --panic-record do not fit inside --ram")
}
guard !debugConsole || (ramStart + ramBytes) % page == 0 else {
  fail("--debug-console needs a RAM extent ending on a page boundary")
}
let panicBase = ramStart + ramBytes - panicBytes
let framebufferBase = panicBase - framebufferBytes
// The end of what the kernel and usable memory may occupy.
let ramEnd = framebufferBase
var machineReset: UInt64?
if let text = options["machine-reset"] {
  guard architecture == .rv64, options["machine-entry"] != nil, let address = number(text),
    address != 0, address % 4096 == 0
  else { fail("--machine-reset needs rv64 --machine-entry and a page-aligned address") }
  machineReset = address
}
var machineClint: UInt64?
if let text = options["machine-clint"] {
  guard architecture == .rv64, options["machine-entry"] != nil, let address = number(text),
    address & 0xfff == 0
  else { fail("--machine-clint needs rv64 --machine-entry and a page-aligned address") }
  machineClint = address
}

// The 64-byte seed: given, or fresh from the host.
var seed = [UInt8](repeating: 0, count: 64)
if let text = options["seed"] {
  let digits = Array(text.utf8)
  guard digits.count == 128 else { fail("--seed needs 64 bytes of hexadecimal") }
  for index in 0..<64 {
    guard let byte = UInt8(String(decoding: digits[index * 2..<index * 2 + 2], as: UTF8.self), radix: 16)
    else { fail("--seed needs 64 bytes of hexadecimal") }
    seed[index] = byte
  }
} else {
  var generator = SystemRandomNumberGenerator()
  for index in 0..<64 { seed[index] = UInt8.random(in: 0...255, using: &generator) }
}
@MainActor func seedWord(_ index: Int) -> UInt64 {
  (0..<8).reduce(0) { $0 | UInt64(seed[index * 8 + $1]) << ($1 * 8) }
}

guard let file = FileManager.default.contents(atPath: positional[1]) else {
  fail("cannot read \(positional[1])")
}
let fileBytes = [UInt8](file)
let kernelGeometry: KernelImagePlacementGeometry
do {
  kernelGeometry = try verifyKernelImagePlacementGeometry(fileBytes, architecture: architecture)
} catch {
  fail("\(positional[1]) is not a verifiable kernel image: \(error)")
}

// Without an archive the historical staged boot set is one zero page. With
// --boot-set the archive is verified through a bounded file window against
// the exact kernel bytes and the installation's driver policy before anything
// is laid out: the handoff never pairs one kernel with another boot set's
// measurement or copies configuration a malformed native-image set could not
// authenticate. Admission retains member extents and proofs, never an
// archive-sized array.
var bootSetExactBytes = page
var verifiedBootSet: VerifiedStagedBootSet?
var bootSetSource: ArchiveFileByteSource?
if let path = options["boot-set"] {
  guard let source = ArchiveFileByteSource.open(path), source.byteCount() != 0 else {
    fail("cannot read \(path)")
  }
  bootSetSource = source
  var authenticatedSigner: BootSignerClass?
  var nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput?
  if let signaturePath = options["signature"] {
    let evidence: BootSetArchiveAuthenticationEvidence
    do {
      evidence = try loadBootSetArchiveAuthenticationEvidence(
        signaturePath: signaturePath, revocationsPath: options["revocations"],
        authenticationTimeText: options["at"], enrolledRootArguments: enrolledRootArguments)
    } catch let rejection {
      fail(authenticationEvidenceMessage(rejection))
    }
    let archiveSigner: BootSignerClass
    do {
      archiveSigner = try verifyBootSetDetachedSignature(
        archive: source, envelope: evidence.envelope,
        revocations: evidence.revocations, at: evidence.at,
        enrolledRoots: evidence.enrolledRoots)
    } catch let rejection {
      if source.failed { fail("cannot read \(path)") }
      fail("boot-set detached signature does not authenticate: \(rejection)")
    }
    guard !source.failed else { fail("cannot read \(path)") }
    let kernelSigner: BootSignerClass
    do {
      kernelSigner = try verifyBootKernelImageSignature(
        archive: source, architecture: architecture,
        revocations: evidence.revocations, at: evidence.at,
        enrolledRoots: evidence.enrolledRoots)
    } catch let rejection {
      if source.failed { fail("cannot read \(path)") }
      fail("kernel image signature does not authenticate: \(rejection)")
    }
    guard !source.failed else { fail("cannot read \(path)") }
    guard kernelSigner == archiveSigner else {
      fail("kernel image signer is not the boot-set signer")
    }
    authenticatedSigner = archiveSigner
    nonKernelImageAuthentication = BootSetNonKernelImageAuthenticationInput(
      revocations: evidence.revocations, at: evidence.at,
      enrolledRoots: evidence.enrolledRoots)
  } else {
    guard options["revocations"] == nil, options["at"] == nil, enrolledRootArguments.isEmpty
    else { fail("--enrolled-root, --revocations and --at need --signature") }
  }
  do {
    let admitted = try VerifiedStagedBootSet(
      archive: source, kernelImage: fileBytes, architecture: architecture,
      driverNames: driverNames, authenticatedSigner: authenticatedSigner,
      nonKernelImageAuthentication: nonKernelImageAuthentication)
    guard !source.failed else { fail("cannot read \(path)") }
    verifiedBootSet = admitted
    bootSetExactBytes = admitted.staged.archiveBytes
  } catch {
    fail("\(path) cannot be staged with this kernel: \(error)")
  }
}
if debugConsole, let verifiedBootSet,
  verifiedBootSet.verification.flags & debugImageBootFlag == 0
{
  fail("--debug-console needs the boot set's signed debug flag")
}

// A real boot set is a measured boot: its handoff carries the same TCG event
// log format and exact PCR 8/9 measurement order tarboot publishes. There is
// no TPM behind this firmware stand-in, so the log is the measurement
// evidence rather than proof of a live register. --developer-mode explicitly
// stages that protected platform state and adds its measured statement. The
// log's size is fixed before its digests are known, so layout does not need
// the measurements that the streamed copy later produces.
let developerMode = options["developer-mode"] != nil
guard !developerMode || verifiedBootSet != nil else {
  fail("--developer-mode needs --boot-set")
}
let bootEventLogBytes = verifiedBootSet == nil ? 0 : socBootEventLogBytes(developerMode: developerMode)

// Placement (§7.6). The draws come from a host generator, not from the seed
// handed to the kernel, exactly as tarboot's own draws are not derivable
// from the TBIB seed.
var placement = SystemRandomNumberGenerator()
let virtualWord = options["seed"] == nil ? placement.next() : seedWord(0) ^ seedWord(1)
let physicalWord = options["seed"] == nil ? placement.next() : seedWord(2) ^ seedWord(3)
// Physical placement rejects biased words and retries with fresh ones. The
// first retry stream word is the historical physical draw, so an accepted
// seeded placement is unchanged; a rejected one continues through SplitMix64
// keyed by that draw rather than folding the biased tail into low positions.
func splitMix64(_ state: UInt64) -> UInt64 {
  var z = state
  z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
  z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
  return z ^ (z >> 31)
}
var physicalWords = [physicalWord]
if options["seed"] == nil {
  for _ in 1..<8 { physicalWords.append(placement.next()) }
} else {
  var physicalState = physicalWord
  for _ in 1..<8 {
    physicalState &+= 0x9e37_79b9_7f4a_7c15
    physicalWords.append(splitMix64(physicalState))
  }
}

var deviceTree: [UInt8] = []
if let path = options["device-tree"] {
  guard architecture != .x64, options["firmware-table"] == nil else {
    fail("--device-tree is for aarch64 and rv64, without --firmware-table")
  }
  guard let contents = FileManager.default.contents(atPath: path), contents.count >= 40,
    contents.prefix(4).elementsEqual([0xd0, 0x0d, 0xfe, 0xed])
  else { fail("\(path) is not a flattened device tree") }
  // The tree's own size (its second header word); a file may be padded.
  let stated = contents.dropFirst(4).prefix(4).reduce(0) { $0 << 8 | Int($1) }
  guard stated >= 40, stated <= contents.count else {
    fail("\(path) is not a flattened device tree")
  }
  deviceTree = [UInt8](contents.prefix(stated))
}
// A boot set's overlays are authenticated members of the measured archive,
// not independent files. Once the archive has verified, merge exactly the
// overlay extents that verification proved, in inventory application order,
// through the same operation tarboot uses. The reserve backing keeps the
// production fixed growth room; only the merged tree's exact byte count is
// written as tree content.
var deviceTreeBackingBytes = UInt64(deviceTree.count)
if !deviceTree.isEmpty, let verifiedBootSet, let source = bootSetSource {
  do {
    let merged = try stageDeviceTreeWithBootSetOverlays(
      baseTree: deviceTree, archive: source,
      overlayExtents: verifiedBootSet.verification.deviceTreeOverlayExtents)
    guard !source.failed else { fail("cannot read \(options["boot-set"]!) while merging device-tree overlays") }
    deviceTree = merged.tree
    deviceTreeBackingBytes = UInt64(merged.storageBytes)
  } catch {
    fail("the boot set's device-tree overlays cannot be staged: \(error)")
  }
}
// A machine-resident root is ownership evidence the map must cover even
// though its bytes are outside the flat image. x64 names its RSDP through
// --firmware-table and the fixed UEFI system table through
// --uefi-system-table; the device-tree architectures use --firmware-table
// for a resident tree. When a required root is absent the historical zeroed
// stand-in remains a bring-up compatibility artifact and therefore needs its
// own reserved page. On x64 that one page holds the disjoint RSDP prefix at
// its base and the UEFI prefix at base + 64, so a missing pair still has the
// exact ownership shape the kernel validator proves.
var externalFirmwareTable: StagedFirmwareTableRoot?
if let text = options["firmware-table"] {
  let structuralBytes: UInt64 = architecture == .x64 ? 36 : 40
  let alignment: UInt64 = architecture == .x64 ? 16 : 8
  guard let address = number(text),
    let root = StagedFirmwareTableRoot(
      base: address, structuralBytes: structuralBytes, alignment: alignment)
  else { fail("--firmware-table needs a valid aligned physical address") }
  externalFirmwareTable = root
}
var externalUEFISystemTable: StagedFirmwareTableRoot?
if let text = options["uefi-system-table"] {
  guard architecture == .x64 else {
    fail("--uefi-system-table is for x64")
  }
  guard let address = number(text),
    let root = StagedFirmwareTableRoot(base: address, structuralBytes: 120, alignment: 8)
  else { fail("--uefi-system-table needs a valid 8-byte-aligned physical address") }
  externalUEFISystemTable = root
}
// A resident device tree is outside this tool's writable memory image, so
// overlays cannot be merged into it. Treat that combination as no producible
// handoff rather than silently booting the unmerged tree a real boot chain
// would refuse to publish. Copying staging with --device-tree remains the
// overlay-capable form.
if architecture != .x64, externalFirmwareTable != nil,
  let verifiedBootSet, !verifiedBootSet.verification.deviceTreeOverlayExtents.isEmpty
{
  fail("boot-set device-tree overlays need --device-tree, not a resident --firmware-table")
}
let needsFirmwareStandin = deviceTree.isEmpty
  && (architecture == .x64
    ? externalFirmwareTable == nil || externalUEFISystemTable == nil
    : externalFirmwareTable == nil)
guard
  let layout = StagedHandoffLayout(
    architecture: architecture, pageBytes: page, bootSetBytes: bootSetExactBytes,
    eventLogBytes: bootEventLogBytes, deviceTreeBytes: deviceTreeBackingBytes,
    dedicatedFirmwareStandin: needsFirmwareStandin),
  load <= UInt64.max - layout.bytes
else { fail("the staged handoff layout is not representable") }
let handoffPages = layout.pages
var externalFirmwareRoots: [StagedFirmwareTableRoot] = []
if let externalFirmwareTable { externalFirmwareRoots.append(externalFirmwareTable) }
if let externalUEFISystemTable { externalFirmwareRoots.append(externalUEFISystemTable) }
guard let firmwareBacking = stagedFirmwareBackingSpans(
  pageBytes: page, roots: externalFirmwareRoots)
else { fail("machine-resident firmware table roots overlap or overflow") }
var scratch = BootBlake3Scratch()
let staged: (memory: [UInt8], entry: UInt64, virtualBase: UInt64, physicalBase: UInt64) =
  fileBytes.withUnsafeBytes { raw in
    var inspected = Tarboot.inspectUnsignedELF(
      raw, target: architecture.machine, addressLimit: kernelImageByteLimit, finalized: false,
      requiresEntry: true, requiresLoaderRecords: true, scratch: &scratch)
    if inspected == nil, imageSignatureProofIsValid(fileBytes, architecture: architecture) {
      // A signed image is the artifact a real boot chain installs after
      // authentication. Its notes stay outside the loaded pages, so the same
      // installer produces the handoff bytes once the proof has been verified.
      inspected = Tarboot.inspectELF(
        raw, target: architecture.machine, addressLimit: kernelImageByteLimit,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true)
    }
    guard let inspected else {
      fail("\(positional[1]) is neither an unsigned kernel image nor a verifiably signed one")
    }
    // The measured geometry comes from the verified image boundary above:
    // the rounded zero-based PT_LOAD extent and strictest load alignment,
    // never the ELF file length.
    let imageBytes = kernelGeometry.bytes
    guard
      let virtualBase = kernelImagePosition(architecture, index: virtualWord & ((1 << 18) - 1))
    else { fail("no virtual position") }
    // Suitable memory: every position after the handoff pages aligned to
    // the strictest authenticated load alignment and leaving the whole
    // measured image inside the RAM extent.
    guard handoffPages <= (UInt64.max - load) / page else { fail("no aligned kernel position") }
    let first = load + handoffPages * page
    guard first <= ramEnd else { fail("--ram is too small") }
    guard
      let positionSet = StagedKernelPhysicalPositionSet(
        in: first..<ramEnd, geometry: kernelGeometry, excluding: firmwareBacking),
      positionSet.positions != 0
    else { fail("--ram is too small") }
    var physicalIndex: UInt64?
    for word in physicalWords {
      if case .index(let index) = chooseKernelUniformIndex(count: positionSet.positions, word: word) {
        physicalIndex = index
        break
      }
    }
    guard let physicalIndex else { fail("no unbiased physical placement draw") }
    guard let physicalBase = positionSet.base(rank: physicalIndex)
    else { fail("no aligned kernel position") }
    var memory = [UInt8](repeating: 0, count: Int(imageBytes))
    let entry = memory.withUnsafeMutableBytes { target in
      Tarboot.installKernelImage(
        inspected, file: raw, memory: target, virtualBase: virtualBase,
        physicalBase: physicalBase)
    }
    guard let entry else { fail("tarboot refuses the placement") }
    return (memory, entry, virtualBase, physicalBase)
  }

var info = emptyBootInfo()
let train = TarwinTrainVersion.current
info.year = train.year
info.month = train.month
info.week = train.week
info.mapAddress = load + 2 * page
// The memory map tarboot publishes (Appendix A.1): ascending, disjoint, with
// the kernel's placement, staging code and firmware-table backing reserved,
// the block and map as boot information and the whole pages holding the
// boot-set archive as boot-set memory. The archive's exact wire byte count is
// in the block; zero padding to its page end remains boot-set allocation,
// exactly as tarboot's page-backed allocation does.
let handoffEnd = load + handoffPages * page
let kernelEnd = staged.physicalBase + UInt64(staged.memory.count)
let bootSetBase = load + layout.bootSetOffset
guard
  let memoryMap = StagedHandoffMemoryMap(
    ramStart: ramStart, ramEnd: ramEnd, load: load, layout: layout,
    kernelBase: staged.physicalBase, kernelBytes: UInt64(staged.memory.count),
    pageBytes: page, framebufferBytes: framebufferBytes, panicBytes: panicBytes,
    externalFirmwareTable: externalFirmwareTable,
    externalUEFISystemTable: externalUEFISystemTable)
else { fail("the staged memory map is not representable as disjoint ownership") }
let map = memoryMap.entries
guard UInt64(map.count) * 32 <= page else { fail("the memory map does not fit its page") }
info.mapCount = UInt64(map.count)
info.bootSet = bootSetBase
info.bootSetSize = bootSetExactBytes
if bootEventLogBytes != 0 {
  info.logAddress = load + layout.eventLogOffset
  info.logSize = bootEventLogBytes
}
let zeroFirmwarePage = layout.firmwareStandinOffset.map { load + $0 } ?? 0
if architecture == .x64 {
  info.rsdp = externalFirmwareTable?.base ?? zeroFirmwarePage
  info.uefiTable =
    externalUEFISystemTable?.base ?? (zeroFirmwarePage == 0 ? 0 : zeroFirmwarePage + 64)
  // BO-037: the x64 emulator handoff is the UEFI handoff shape even when
  // its development stand-in bytes are zero. Never publish half the pair.
  guard info.rsdp != 0, info.uefiTable != 0 else {
    fail("the x64 handoff cannot publish only half of the RSDP/UEFI table pair")
  }
} else {
  info.deviceTree =
    deviceTree.isEmpty
    ? externalFirmwareTable?.base ?? zeroFirmwarePage
    : load + layout.deviceTreeOffset
}
info.entropy0 = seedWord(0)
info.entropy1 = seedWord(1)
info.entropy2 = seedWord(2)
info.entropy3 = seedWord(3)
info.entropy4 = seedWord(4)
info.entropy5 = seedWord(5)
info.entropy6 = seedWord(6)
info.entropy7 = seedWord(7)
info.kernelVirtual = staged.virtualBase
info.kernelPhysical = staged.physicalBase
if developerMode { info.security |= 4 }
if let verifiedBootSet {
  info = bootInfoForVerifiedStagedBootSet(info, bootSet: verifiedBootSet)
}
if debugConsole {
  info.framebuffer = framebufferBase
  info.width = framebufferWidth
  info.height = framebufferHeight
  info.stride = framebufferStride
  info.format = framebufferFormat
  // Bit 1 is the signed debug-image flag of the security state (BO-077).
  info.security |= 2
}
guard validBootInfo(info) else { fail("the boot information block is not valid") }

let memoryImageBytes = (staged.physicalBase - load) + UInt64(staged.memory.count)

// Serialize the fixed handoff pages independently of the output file. They
// are small and are re-admitted before any artifact exists; everything large
// behind them streams.
var blockPage = [UInt8](repeating: 0, count: Int(page))
for offset in 0..<4096 { blockPage[offset] = bootInfoByte(info, offset: UInt64(offset)) }
var mapPage = [UInt8](repeating: 0, count: Int(page))
for (index, entry) in map.enumerated() {
  put64(entry.base, at: index * 32, into: &mapPage)
  put64(entry.bytes, at: index * 32 + 8, into: &mapPage)
  put32(entry.kind, at: index * 32 + 16, into: &mapPage)
}

// Entry code. Data, not source: the handoff register and one jump.
let block = load + page
var entryPage = [UInt8](repeating: 0, count: Int(page))
var x64IdentityTableBytes: [UInt8]?
switch architecture {
case .rv64:
  // The supervisor's entry: a1 = the block, then one jump to the kernel
  // entry; a0 stays the hart identifier the environment supplied.
  func supervisorEntry(_ code: inout RvCode) {
    let here = UInt64(code.byteCount)
    // auipc a1, <page>; addi a1, a1, -here in signed-twelve-bit pieces;
    // auipc t0, hi; jalr x0, lo(t0). The machine-services stand-in is large
    // enough that `here` is outside one immediate's range.
    code.word(UInt32(page >> 12) << 12 | RvCode.a1 << 7 | 0x17)
    var remainingHere = Int(here)
    while remainingHere != 0 {
      let amount = min(remainingHere, 2048)
      code.addi(RvCode.a1, RvCode.a1, -Int32(amount))
      remainingHere -= amount
    }
    let displacement = Int64(bitPattern: staged.entry &- (load + UInt64(code.byteCount)))
    let high = UInt32(truncatingIfNeeded: (displacement + 0x800) >> 12) & 0xfffff
    let low = UInt32(truncatingIfNeeded: displacement) & 0xfff
    code.word(high << 12 | RvCode.t0 << 7 | 0x17)
    code.word(low << 20 | RvCode.t0 << 15 | 0x67)
  }
  let words: [UInt32]
  if options["machine-entry"] != nil {
    // Entered in M-mode with no supervisor firmware: MachineFirmware.swift.
    words = MachineFirmware(
      memoryStart: ramStart, memoryEnd: ramStart + ramBytes,
      reset: machineReset, clint: machineClint
    ).assemble(supervisorEntry: supervisorEntry)
  } else {
    var code = RvCode()
    supervisorEntry(&code)
    words = code.resolved()
  }
  for (index, word) in words.enumerated() { put32(word, at: index * 4, into: &entryPage) }
case .aarch64:
  // ldr x0, block; ldr x1, entry; br x1
  put32(0x5800_0080, at: 0, into: &entryPage)
  put32(0x5800_00a1, at: 4, into: &entryPage)
  put32(0xd61f_0020, at: 8, into: &entryPage)
  put64(block, at: 16, into: &entryPage)
  put64(staged.entry, at: 24, into: &entryPage)
case .x64:
  guard load + memoryImageBytes <= 1 << 32 else { fail("x64 staging needs --ram below 4 GiB") }
  let base = UInt32(load)
  // Multiboot header with explicit load addresses; the entry is 32-bit.
  put32(0x1bad_b002, at: 0, into: &entryPage)
  put32(0x0001_0000, at: 4, into: &entryPage)
  put32(0 &- 0x1bad_b002 &- 0x0001_0000, at: 8, into: &entryPage)
  put32(base, at: 12, into: &entryPage)
  put32(base, at: 16, into: &entryPage)
  put32(base + UInt32(memoryImageBytes), at: 20, into: &entryPage)
  put32(0, at: 24, into: &entryPage)
  put32(base + 0x40, at: 28, into: &entryPage)
  // Identity tables: only the handoff objects and the kernel extent
  // translate. Large pages cover aligned blocks wholly inside one extent;
  // edge blocks use small pages, so no rounded-out hole is mapped.
  guard let tableOffset = layout.architectureTableOffset else { fail("x64 staging has no table pages") }
  let tables = Int(tableOffset)
  guard let identityTables = StagedX64IdentityTables(
    tableBase: load + tableOffset,
    handoff: load..<handoffEnd, kernel: staged.physicalBase..<kernelEnd)
  else { fail("x64 staging cannot build an exact identity map") }
  x64IdentityTableBytes = identityTables.bytes
  // Flat 64-bit code and data descriptors and their pseudo-descriptor.
  put64(0x0020_9a00_0000_0000, at: 0x108, into: &entryPage)
  put64(0x0000_9200_0000_0000, at: 0x110, into: &entryPage)
  entryPage[0x118] = 0x17
  put32(base + 0x100, at: 0x11a, into: &entryPage)
  // 32-bit: cli; cr3 = tables; cr4 |= PAE and SSE; EFER |= LME; cr0 |= PG with
  // write protection and the coprocessor enabled, as firmware leaves it; lgdt; far jump.
  var code: [UInt8] = [0xfa, 0xb8]
  func append32(_ value: UInt32) { for byte in 0..<4 { code.append(UInt8(truncatingIfNeeded: value >> (byte * 8))) } }
  append32(base + UInt32(tables))
  code += [0x0f, 0x22, 0xd8]
  code += [0x0f, 0x20, 0xe0, 0x0d, 0x20, 0x06, 0x00, 0x00, 0x0f, 0x22, 0xe0]
  code += [0xb9, 0x80, 0x00, 0x00, 0xc0, 0x0f, 0x32, 0x0d, 0x00, 0x01, 0x00, 0x00, 0x0f, 0x30]
  code += [0x0f, 0x20, 0xc0, 0x83, 0xe0, 0xfb, 0x0d, 0x22, 0x00, 0x01, 0x80, 0x0f, 0x22, 0xc0]
  code += [0x0f, 0x01, 0x15]
  append32(base + 0x118)
  code.append(0xea)
  append32(base + 0x200)
  code += [0x08, 0x00]
  for (index, byte) in code.enumerated() { entryPage[0x40 + index] = byte }
  // 64-bit: movabs rdi, block; movabs rax, entry; jmp rax
  entryPage[0x200] = 0x48
  entryPage[0x201] = 0xbf
  put64(block, at: 0x202, into: &entryPage)
  entryPage[0x20a] = 0x48
  entryPage[0x20b] = 0xb8
  put64(staged.entry, at: 0x20c, into: &entryPage)
  entryPage[0x214] = 0xff
  entryPage[0x215] = 0xe0
}

// The writer is not the verifier. Re-admit the exact serialized block and
// memory map through tarboot's ownership proof before the artifact exists;
// a handoff whose ownership is malformed never leaves the staging tool.
let mapBytes = map.count * 32
let serializedMap = Array(mapPage[0..<mapBytes])
let admission: Result<BootInfo, HandoffAdmissionFailure> = blockPage.withUnsafeBytes {
  blockRaw in
  serializedMap.withUnsafeBytes { mapRaw in
    admitHandoffOwnership(
      block: blockRaw, at: block,
      map: mapRaw, at: load + 2 * page)
  }
}
switch admission {
case .success:
  break
case .failure(let failure):
  fail("the staged handoff does not admit: \(failure)")
}

// Write the flat image as a sparse file. Unwritten holes are exactly the zero
// padding and unused placement gap the previous resident image materialized;
// member bytes, measurements and the kernel stream through bounded or
// kernel-sized memory instead of one archive-sized staging array. Install the
// result only after every byte and measurement is complete.
let outputPath = positional[2]
let temporaryOutput = outputPath + ".stage." + UUID().uuidString
let fileManager = FileManager.default
guard fileManager.createFile(atPath: temporaryOutput, contents: nil),
  let output = FileHandle(forWritingAtPath: temporaryOutput)
else { fail("cannot write \(outputPath)") }
var outputInstalled = false
@MainActor func outputFailure(_ message: String) -> Never {
  try? output.close()
  if !outputInstalled { try? fileManager.removeItem(atPath: temporaryOutput) }
  fail(message)
}
guard writeBytes(entryPage, at: 0, to: output),
  writeBytes(blockPage, at: page, to: output),
  writeBytes(mapPage, at: 2 * page, to: output)
else { outputFailure("cannot write \(outputPath)") }

var bootEventLog: [UInt8] = []
if let verifiedBootSet, let bootSetPath = options["boot-set"] {
  let measurements: BootSetArchiveCopyMeasurements
  do {
    measurements = try copyBootSetArchiveFile(
      at: bootSetPath, byteCount: verifiedBootSet.staged.archiveBytes,
      configuration: verifiedBootSet.staged.configuration,
      expectedBLAKE3: verifiedBootSet.verification.archiveBLAKE3Digest,
      to: output, at: layout.bootSetOffset)
  } catch let rejection {
    switch rejection {
    case .unreadableArchive:
      outputFailure("cannot read \(bootSetPath) while staging it")
    case .unwritableOutput:
      outputFailure("cannot write \(outputPath)")
    case .archiveChanged:
      outputFailure("\(bootSetPath) changed while it was being staged")
    case .unmeasurable:
      outputFailure("the boot set's measurement cannot be produced")
    }
  }
  guard let log = stagedBootEventLog(
    archiveDigest: measurements.archiveSHA256,
    configurationDigest: measurements.configurationSHA256, developerMode: developerMode)
  else { outputFailure("the boot set's event log cannot be produced") }
  bootEventLog = log
}
guard writeBytes(bootEventLog, at: layout.eventLogOffset, to: output),
  writeBytes(deviceTree, at: layout.deviceTreeOffset, to: output)
else { outputFailure("cannot write \(outputPath)") }
if let tableBytes = x64IdentityTableBytes, let tableOffset = layout.architectureTableOffset {
  guard writeBytes(tableBytes, at: tableOffset, to: output) else {
    outputFailure("cannot write \(outputPath)")
  }
}
guard writeBytes(staged.memory, at: staged.physicalBase - load, to: output) else {
  outputFailure("cannot write \(outputPath)")
}
do {
  guard try output.seekToEnd() == memoryImageBytes else {
    outputFailure("the staged memory image is incomplete")
  }
  try output.close()
} catch {
  outputFailure("cannot write \(outputPath)")
}

let temporaryURL = URL(fileURLWithPath: temporaryOutput)
let destinationURL = URL(fileURLWithPath: outputPath)
do {
  if fileManager.fileExists(atPath: outputPath) {
    _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
  } else {
    try fileManager.moveItem(at: temporaryURL, to: destinationURL)
  }
  outputInstalled = true
} catch {
  try? fileManager.removeItem(atPath: temporaryOutput)
  fail("cannot write \(outputPath)")
}

func hex(_ value: UInt64) -> String { String(value, radix: 16) }
print("staged \(positional[0]): \(memoryImageBytes) bytes at \(hex(load))")
print("  block \(hex(block)) entry \(hex(staged.entry))")
if !bootEventLog.isEmpty { print("  event-log \(hex(info.logAddress)) bytes \(hex(info.logSize))") }
if panicBytes != 0 { print("  panic-record \(hex(panicBase)) bytes \(hex(panicBytes))") }
if debugConsole { print("  framebuffer \(hex(framebufferBase)) bytes \(hex(framebufferBytes))") }
print("  physical \(hex(staged.physicalBase)) virtual \(hex(staged.virtualBase)) bytes \(hex(UInt64(staged.memory.count)))")
