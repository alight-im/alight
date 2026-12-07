// The loader and code-signing suite of Tarwin.md section 34.1, run on the
// machine: the kernel's own TarwinLoader and TarwinSecurity modules,
// compiled freestanding as Embedded Swift without allocation, admit a
// signed native image, refuse every altered form of it, verify and refuse
// executable pages at page-in, and apply both relocation kinds of section
// 7.3.  Each line written is evidence of one outcome that was observed; a
// case whose outcome differs writes `FAIL` and fails the run.
import TarwinLoader
import TarwinSecurity

/// The guest's own machine, the sorted feature names trusted for it (its
/// baseline closure plus one optional dispatch feature), one baseline name
/// for the CPU to lack, the fixed vector scale of a process of that baseline,
/// and the two machines it is not.
#if arch(arm64)
let ownMachine = ElfMachine.aarch64
let ownFeatures: StaticString =
  "bti crc dotprod fcma flagm flagm2 fp16 fpac frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
let dispatchFeature: StaticString = "fpac"
let lackedFeature: StaticString = "pauth"
let ownVScale: UInt8? = 1
let otherMachines = (ElfMachine.x64, ElfMachine.rv64)
#elseif arch(x86_64)
let ownMachine = ElfMachine.x64
let ownFeatures: StaticString =
  "aes avx avx2 avx512f bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave"
let dispatchFeature: StaticString = "avx512f"
let lackedFeature: StaticString = "shstk"
let ownVScale: UInt8? = 2
let otherMachines = (ElfMachine.aarch64, ElfMachine.rv64)
#else
let ownMachine = ElfMachine.rv64
let ownFeatures: StaticString =
  "supm v zawrs zba zbb zbs zcb zcmop zfa zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvfhmin zvkned zvkt"
let dispatchFeature: StaticString = "zvkned"
let lackedFeature: StaticString = "zicfilp"
let ownVScale: UInt8? = nil
let otherMachines = (ElfMachine.aarch64, ElfMachine.x64)
#endif

@_extern(c, "probe_write")
func write(_ text: UnsafePointer<UInt8>)

@_extern(c, "probe_instructions")
func instructions() -> UInt64

#if arch(arm64)
/// PACIA with the IA key Boot-aarch64.S installed.
@_extern(c, "probe_sign")
func signPointer(_ target: UInt64, _ modifier: UInt64) -> UInt64

/// AUTIA with the same key.
@_extern(c, "probe_authenticate")
func authenticatePointer(_ signed: UInt64, _ modifier: UInt64) -> UInt64

struct ProcessKeySigner: StoragePointerSigner {
  var signatures = 0
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    signatures += 1
    return signPointer(target, modifier)
  }
}
#endif

/// Trusted CPU observations for the probe image's one feature byte. The
/// provider recognizes exactly the optional dispatch feature and uses one for
/// present, zero for absent; any other name or unavailable observation is a
/// binding refusal, never an image-supplied value.
struct ProbeFeatureProvider: CPUFeatureByteProvider {
  var featurePresent = false
  var refuse = false
  var values = 0

  /// Observe the same trusted feature snapshot dispatch selection receives.
  /// Malformed input merely leaves the feature absent here; the dispatch
  /// validator independently refuses that malformed snapshot before feature
  /// bytes are reached.
  mutating func observe(_ trusted: UnsafeRawBufferPointer) {
    featurePresent = false
    guard trusted.count >= 2 else { return }
    let count = Int(trusted[0]) | Int(trusted[1]) << 8
    var at = 2
    for _ in 0..<count {
      guard at + 2 <= trusted.count else { return }
      let length = Int(trusted[at]) | Int(trusted[at + 1]) << 8
      at += 2
      guard length <= trusted.count - at else { return }
      if length == dispatchFeature.utf8CodeUnitCount {
        var same = true
        for index in 0..<length where trusted[at + index] != dispatchFeature.utf8Start[index] {
          same = false
        }
        featurePresent = featurePresent || same
      }
      at += length
    }
  }

  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? {
    guard !refuse, name.count == dispatchFeature.utf8CodeUnitCount else { return nil }
    for index in 0..<name.count where name[index] != dispatchFeature.utf8Start[index] {
      return nil
    }
    values += 1
    return featurePresent ? 1 : 0
  }
}

/// Bump storage over the harness's zeroed arena.  Nothing is returned to it.
struct Arena {
  var next: UnsafeMutableRawPointer
  var remaining: Int

  mutating func bytes(_ count: Int) -> UnsafeMutableRawBufferPointer? {
    let size = (count + 63) & ~63
    guard count >= 0, size <= remaining else { return nil }
    let start = next
    next += size
    remaining -= size
    return UnsafeMutableRawBufferPointer(start: start, count: count)
  }

  mutating func values<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T>? {
    guard count >= 0, count <= Int.max / MemoryLayout<T>.stride,
      let raw = bytes(count * MemoryLayout<T>.stride)
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: raw.baseAddress?.bindMemory(to: T.self, capacity: count), count: count)
  }
}

/// One output line under construction.
struct Line {
  let storage: UnsafeMutablePointer<UInt8>
  var length = 0

  init(_ storage: UnsafeMutablePointer<UInt8>) { self.storage = storage }

  mutating func text(_ value: StaticString) {
    for index in 0..<value.utf8CodeUnitCount where length < 250 {
      storage[length] = value.utf8Start[index]
      length += 1
    }
  }

  mutating func tab() {
    storage[length] = 0x09
    length += 1
  }

  mutating func number(_ value: UInt64) {
    var digits = 1
    var scale: UInt64 = 10
    while value >= scale, digits < 19 {
      scale *= 10
      digits += 1
    }
    var rest = value
    for index in 0..<digits {
      storage[length + digits - 1 - index] = 0x30 + UInt8(rest % 10)
      rest /= 10
    }
    length += digits
  }

  mutating func emit() {
    storage[length] = 0x0A
    storage[length + 1] = 0
    write(storage)
    length = 0
  }
}

func put(_ value: UInt64, _ width: Int, into buffer: UnsafeMutableRawBufferPointer, at: Int) {
  for byte in 0..<width {
    buffer[at + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
  }
}

func word(_ buffer: UnsafeRawBufferPointer, _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for byte in 0..<width { value |= UInt64(buffer[at + byte]) << UInt64(byte * 8) }
  return value
}

func copy(_ source: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer) {
  for index in 0..<source.count { destination[index] = source[index] }
}

/// Whether the template's memory extent has its relocated file-backed bytes
/// followed by zero BSS. Bytes past that extent are not the template's and
/// are deliberately outside this check.
func initializedTLSBlockMatches(
  _ template: ImageTLSTemplate, file: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard template.memoryBytes <= UInt64(memory.count),
    template.fileRange.upperBound <= file.count
  else { return false }
  for index in 0..<template.fileRange.count
  where memory[index] != file[template.fileRange.lowerBound + index] {
    return false
  }
  for index in template.fileRange.count..<Int(template.memoryBytes) where memory[index] != 0 {
    return false
  }
  return true
}

/// The trusted CPU feature set in the loader's wire form: a count, then each
/// name with its length.  `names` is space-separated and sorted; `without`
/// leaves one name out.
func featureSet(
  _ names: StaticString, without: StaticString?, into buffer: UnsafeMutableRawBufferPointer
) -> Int {
  var used = 2
  var count: UInt64 = 0
  var start = 0
  let total = names.utf8CodeUnitCount
  while start < total {
    var end = start
    while end < total, names.utf8Start[end] != 0x20 { end += 1 }
    var omitted = false
    if let without, without.utf8CodeUnitCount == end - start {
      omitted = true
      for index in 0..<(end - start) where without.utf8Start[index] != names.utf8Start[start + index] {
        omitted = false
      }
    }
    if !omitted {
      put(UInt64(end - start), 2, into: buffer, at: used)
      used += 2
      for index in start..<end {
        buffer[used] = names.utf8Start[index]
        used += 1
      }
      count += 1
    }
    start = end + 1
  }
  put(count, 2, into: buffer, at: 0)
  return used
}

/// A revocation list in its wire form naming at most one build identifier.
func revocationList(
  revoking identifier: UnsafeRawBufferPointer?, into buffer: UnsafeMutableRawBufferPointer
) -> Int {
  buffer[0] = 0x54
  buffer[1] = 0x52
  buffer[2] = 0x56
  buffer[3] = 0x31
  buffer[4] = 26
  buffer[5] = 11
  buffer[6] = 1
  buffer[7] = 0
  put(identifier == nil ? 0 : 1, 4, into: buffer, at: 8)
  put(0, 8, into: buffer, at: 12)
  guard let identifier else { return 20 }
  for index in 0..<identifier.count { buffer[20 + index] = identifier[index] }
  return 20 + identifier.count
}

/// Everything one admission needs besides the image under judgement.
struct AdmissionBench {
  let scratch: UnsafeMutableBufferPointer<BlakeCv>
  let workspace: NativeImageAuthenticationWorkspace
  let entitlements: UnsafeRawBufferPointer
  let features: UnsafeRawBufferPointer
  let noRevocations: UnsafeRawBufferPointer
  let root: UnsafeRawBufferPointer

  /// Complete execution admission of `image`, the way process start runs it.
  /// The trust store is the pinned root: a chain is anchored only when its
  /// root certificate is byte-for-byte the pinned one.
  func admit(
    _ image: UnsafeRawBufferPointer, machine: UInt16 = ownMachine,
    features: UnsafeRawBufferPointer? = nil, revocations: UnsafeRawBufferPointer? = nil,
    root: UnsafeRawBufferPointer? = nil,
    year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1, at: Int64 = 1_795_243_200,
    signer: LoaderSignerClass = .tesseraRelease, requiresEntry: Bool = true
  ) -> LoaderAdmissionRefusal? {
    guard let train = LoaderTrainVersion(year: year, month: month, week: week),
      let list = RevocationWireList(revocations ?? noRevocations)
    else { return .invalid }
    let pinned = root ?? self.root
    let admission = nativeImageExecutionAdmission(
      image, machine: machine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: requiresEntry,
      architectureBaselineSupported: true, trustedFeatures: features ?? self.features,
      processVScale: ownVScale, authorizedEntitlements: entitlements, currentTrain: train,
      revocations: list, at: at,
      signerContext: LoaderSignerContext(
        installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false),
      finalizationEvidence: nil, scratch: scratch, authenticationWorkspace: workspace
    ) { presented in
      guard presented.count == pinned.count, !presented.isEmpty else { return nil }
      for index in 0..<presented.count where presented[index] != pinned[index] { return nil }
      return signer
    }
    switch admission {
    case .admitted: return nil
    case .refused(let cause): return cause
    }
  }
}

/// The eight-table TLD1 directory of IMAGE-WIRE.md holding one RELR anchor
/// and bitmap and two authenticated records.  Returns its byte count.
func relocationDirectory(
  into section: UnsafeMutableRawBufferPointer, anchor: UInt64, bitmap: UInt64,
  firstSlot: UInt64, firstTag: UInt32, secondSlot: UInt64, secondTag: UInt32
) -> Int {
  let total = 144 + 16 + 24 + 4
  put(0x3144_4c54, 4, into: section, at: 0)
  put(1, 2, into: section, at: 4)
  put(8, 2, into: section, at: 6)
  put(UInt64(total), 4, into: section, at: 8)
  put(0, 4, into: section, at: 12)
  var start = 144
  for table in 0..<8 {
    var length = 0
    var count = 0
    switch table {
    case 0:
      length = 16
      count = 2
    case 1:
      length = 24
      count = 2
    case 6:
      length = 4
      count = 1
    default: break
    }
    put(UInt64(start), 4, into: section, at: 16 + table * 16)
    put(UInt64(length), 4, into: section, at: 20 + table * 16)
    put(UInt64(count), 4, into: section, at: 24 + table * 16)
    put(0, 4, into: section, at: 28 + table * 16)
    start += length
  }
  put(anchor, 8, into: section, at: 144)
  put(bitmap, 8, into: section, at: 152)
  put(firstSlot, 8, into: section, at: 160)
  put(UInt64(firstTag), 4, into: section, at: 168)
  put(secondSlot, 8, into: section, at: 172)
  put(UInt64(secondTag), 4, into: section, at: 180)
  put(0, 4, into: section, at: 184)
  return total
}

struct Probe {
  var line: Line
  var failures = 0

  /// Record one case: its row when the observed outcome is the specified
  /// one, a failure otherwise.
  mutating func record(_ suite: StaticString, _ name: StaticString, _ outcome: StaticString, _ held: Bool) {
    if held {
      line.text(suite)
      line.tab()
      line.text(name)
      line.tab()
      line.text(outcome)
    } else {
      failures += 1
      line.text("FAIL ")
      line.text(suite)
      line.text(" ")
      line.text(name)
    }
    line.emit()
  }

  mutating func cost(_ name: StaticString, _ value: UInt64) {
    line.text("loader-cost")
    line.tab()
    line.text(name)
    line.tab()
    line.number(value)
    line.emit()
  }
}

func probeBytesEqual(_ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer) -> Bool {
  guard left.count == right.count else { return false }
  for index in 0..<left.count where left[index] != right[index] { return false }
  return true
}

/// The page-rounded reservation span of an image, read from its authenticated
/// program headers with the same rule the process map uses.
func probeReservationBytes(
  of image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16
) -> UInt64? {
  let page = imagePage(machine)
  guard page != 0 else { return nil }
  return imageReservationRequirement(image, file: file, machine: machine)?.bytes
}

/// Fill the exact one-byte-per-reservation-page protection input the entry
/// gate consumes. The probe does not install memory; this is the final-plan
/// evidence for the gate itself, with ELF R/W/X translated to the loader's
/// independent page bits and holes left inaccessible.
func probeEntryProtectionPlan(
  image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  reservationBytes: UInt64, output: UnsafeMutableRawBufferPointer
) -> Bool {
  let page = imagePage(machine)
  guard page != 0, reservationBytes % page == 0,
    reservationBytes / page <= UInt64(Int.max),
    output.count == Int(reservationBytes / page)
  else { return false }
  for index in 0..<output.count { output[index] = 0 }
  var header = image.programHeaders.lowerBound
  while header + 56 <= image.programHeaders.upperBound {
    if word(file, header, 4) == 1 {
      let memoryBytes = word(file, header + 40, 8)
      if memoryBytes != 0 {
        let virtualAddress = word(file, header + 16, 8)
        let flags = word(file, header + 4, 4)
        var protection = ImagePageProtection.present.rawValue
        if flags & 4 != 0 { protection |= ImagePageProtection.read.rawValue }
        if flags & 2 != 0 { protection |= ImagePageProtection.write.rawValue }
        if flags & 1 != 0 { protection |= ImagePageProtection.execute.rawValue }
        let first = virtualAddress / page
        let last = (virtualAddress + memoryBytes - 1) / page
        guard last < UInt64(output.count) else { return false }
        for index in Int(first)...Int(last) { output[index] = protection }
      }
    }
    header += 56
  }
  return true
}

/// The probe process's kernel side: opening the signed ProbeLib framework,
/// admitting it against the pinned root, supplying import-address storage,
/// and making the registrations a real process image set consumes. The
/// installer records install/remove/close events so the guest can prove
/// dependency order and exact newest-first rollback ownership.
struct ProbeClosureInstaller: ProcessImageInstaller {
  typealias Image = Int

  let bench: AdmissionBench
  let executableFile: UnsafeRawBufferPointer
  let executableInspected: InspectedImage
  let executableSpan: UInt64
  let libraryFile: UnsafeRawBufferPointer
  let libraryInspected: InspectedImage
  let libraryRecords: ProcessImageRecords
  let libraryExports: ImageExportIndex
  let librarySpan: UInt64
  let machine: UInt16
  let exceptionScratch: UnsafeMutableRawBufferPointer
  let importWords: UnsafeMutableBufferPointer<UInt64>
  let events: UnsafeMutableBufferPointer<Int>
  let occupied: UnsafeMutableBufferPointer<Range<UInt64>>
  var libraryAvailable = true
  var eventCount = 0
  var occupiedCount = 0
  var executableImport: UInt64 = 0
  var executableBase: UInt64 = 0
  var libraryBase: UInt64 = 0
  var finished = false

  mutating func event(_ value: Int) {
    guard eventCount < events.count else { return }
    events[eventCount] = value
    eventCount += 1
  }

  mutating func open(module: UnsafeRawBufferPointer) -> ProcessImageOpen<Int> {
    guard libraryAvailable, probeBytesEqual(module, libraryRecords.name) else { return .missing }
    if let refusal = bench.admit(libraryFile, requiresEntry: false) {
      return .refused(refusal)
    }
    return .opened(1, libraryRecords)
  }

  mutating func importAddresses(of image: Int) -> UnsafeMutableBufferPointer<UInt64>? {
    image == 0
      ? importWords
      : UnsafeMutableBufferPointer(start: nil, count: 0)
  }

  mutating func install(_ image: Int, imports: UnsafeBufferPointer<UInt64>)
    -> ProcessImageInstalled?
  {
    let file = image == 0 ? executableFile : libraryFile
    let inspected = image == 0 ? executableInspected : libraryInspected
    let span = image == 0 ? executableSpan : librarySpan
    guard span != 0, span % imagePage(machine) == 0 else { return nil }
    let alreadyOccupied = UnsafeBufferPointer(start: occupied.baseAddress, count: occupiedCount)
    guard
      let space = ImagePlacementSpace(
        machine: machine, span: span, alignment: imagePage(machine), occupied: alreadyOccupied),
      let placement = space.reservation(randomWord: UInt64.max &- UInt64(image)),
      occupiedCount < occupied.count,
      let tables = inspectImageExceptionTables(
        inspected, file: file, machine: machine, scratch: exceptionScratch),
      let initializers = inspectImageInitializers(
        inspected, file: file, machine: machine, context: .processMainThread),
      let records = inspected.loaderRecords,
      let directory = inspectLoaderRecords(
        UnsafeRawBufferPointer(rebasing: file[records]), addressLimit: span)
    else { return nil }
    let section = UnsafeRawBufferPointer(rebasing: file[records])
    let gpu = directory[.gpu]
    guard gpu.count == 1, gpu.bytes.count == 4, gpu.bytes.upperBound <= section.count,
      word(section, gpu.bytes.lowerBound, 4) == 0
    else { return nil }

    occupied[occupiedCount] = placement.range
    occupiedCount += 1
    var systemCallRange: Range<UInt64>?
    if image == 0 {
      guard imports.count == 1 else { return nil }
      executableImport = imports[0]
      executableBase = placement.range.lowerBound
    } else {
      guard imports.count == 0, span <= UInt64(Int.max),
        let range = libTesseraSystemCallRange(
          inspected, file: file, machine: machine, imageBase: placement.range.lowerBound,
          reservationBytes: Int(span))
      else { return nil }
      libraryBase = placement.range.lowerBound
      systemCallRange = range
    }
    event(1 + image)
    return ProcessImageInstalled(
      placement: placement, exports: image == 1 ? libraryExports : nil,
      registration: ImageLoadRegistration(
        exceptionTables: tables, initializers: initializers, systemCallRange: systemCallRange,
        gpuEntryCount: 0))
  }

  mutating func finishLoad(context: ImageInitializerContext) -> Bool {
    finished = context == .processMainThread
    return finished
  }

  mutating func remove(_ image: Int) { event(11 + image) }
  mutating func close(_ image: Int) { event(21 + image) }
}

@_cdecl("probe_main")
public func probeMain(
  _ imageStart: UnsafeRawPointer, _ imageBytes: Int,
  _ arenaStart: UnsafeMutableRawPointer, _ arenaBytes: Int,
  _ rootStart: UnsafeRawPointer, _ rootBytes: Int,
  _ libraryStart: UnsafeRawPointer, _ libraryBytes: Int,
  _ closureImageStart: UnsafeRawPointer, _ closureImageBytes: Int,
  _ closureRootStart: UnsafeRawPointer, _ closureRootBytes: Int
) -> Int {
  var arena = Arena(next: arenaStart, remaining: arenaBytes)
  let pristine = UnsafeRawBufferPointer(start: imageStart, count: imageBytes)
  let root = UnsafeRawBufferPointer(start: rootStart, count: rootBytes)
  let library = UnsafeRawBufferPointer(start: libraryStart, count: libraryBytes)
  let closureFile = UnsafeRawBufferPointer(start: closureImageStart, count: closureImageBytes)
  let closureRoot = UnsafeRawBufferPointer(start: closureRootStart, count: closureRootBytes)
  guard let lineStorage = arena.values(UInt8.self, 256)?.baseAddress else { return 1 }
  var probe = Probe(line: Line(lineStorage))

  // Structure and sizes come from the pristine image, as on a device where
  // the evidence predates any tampering.
  guard
    let inspected = inspectELF(
      pristine, target: ownMachine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: true),
    let closureInspected = inspectELF(
      closureFile, target: ownMachine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: true),
    let sizes = nativeImageAuthenticationBufferSizes(pristine, image: inspected),
    let closureSizes = nativeImageAuthenticationBufferSizes(closureFile, image: closureInspected),
    let pristineScratchCount = signingInspectionScratchCount(
      pristine, machine: ownMachine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: true),
    let closureScratchCount = signingInspectionScratchCount(
      closureFile, machine: ownMachine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: true),
    let entitlementRange = inspected.notes.entitlements,
    let identifierRange = inspected.notes.buildID,
    let signatureRange = inspected.notes.signature,
    let trainRange = inspected.notes.train,
    let scratch = arena.values(BlakeCv.self, max(pristineScratchCount, closureScratchCount)),
    let message = arena.bytes(max(sizes.signingMessageBytes, closureSizes.signingMessageBytes)),
    let identityScratch = arena.values(BlakeCv.self, 54),
    let edCertificate = arena.bytes(max(sizes.ed25519LeafCertificateBytes, closureSizes.ed25519LeafCertificateBytes)),
    let mlCertificate = arena.bytes(max(sizes.mldsa65LeafCertificateBytes, closureSizes.mldsa65LeafCertificateBytes)),
    let rootCertificate = arena.bytes(max(sizes.rootCertificateBytes, closureSizes.rootCertificateBytes)),
    let edSubject = arena.bytes(max(sizes.ed25519LeafSubjectBytes, closureSizes.ed25519LeafSubjectBytes)),
    let mlSubject = arena.bytes(max(sizes.mldsa65LeafSubjectBytes, closureSizes.mldsa65LeafSubjectBytes)),
    let chainWorkA = arena.bytes(max(sizes.chainWorkBytes, closureSizes.chainWorkBytes)),
    let chainWorkB = arena.bytes(max(sizes.chainWorkBytes, closureSizes.chainWorkBytes)),
    let mldsaWork = arena.values(Int32.self, 2048),
    let features = arena.bytes(512), let reducedFeatures = arena.bytes(512),
    let fallbackFeatures = arena.bytes(512),
    let noRevocations = arena.bytes(64), let revoking = arena.bytes(64),
    let otherRoot = arena.bytes(rootBytes),
    let policy = arena.bytes(entitlementRange.count),
    let altered = arena.bytes(imageBytes)
  else {
    probe.record("loader-setup", "fixture", "usable", false)
    return 1
  }
  let featureBytes = featureSet(ownFeatures, without: nil, into: features)
  let reducedBytes = featureSet(ownFeatures, without: lackedFeature, into: reducedFeatures)
  let fallbackBytes = featureSet(ownFeatures, without: dispatchFeature, into: fallbackFeatures)
  let emptyListBytes = revocationList(revoking: nil, into: noRevocations)
  let revokingBytes = revocationList(
    revoking: UnsafeRawBufferPointer(rebasing: pristine[identifierRange]), into: revoking)
  // The signer's entitlement policy is evidence held outside the image.
  copy(UnsafeRawBufferPointer(rebasing: pristine[entitlementRange]), into: policy)
  copy(root, into: otherRoot)
  otherRoot[rootBytes - 1] ^= 1

  let bench = AdmissionBench(
    scratch: scratch,
    workspace: NativeImageAuthenticationWorkspace(
      signingMessage: message, identityScratch: identityScratch,
      ed25519LeafCertificate: edCertificate, mldsa65LeafCertificate: mlCertificate,
      rootCertificate: rootCertificate, ed25519LeafSubject: edSubject,
      mldsa65LeafSubject: mlSubject, chainWorkA: chainWorkA, chainWorkB: chainWorkB,
      mldsaWork: mldsaWork),
    entitlements: UnsafeRawBufferPointer(policy),
    features: UnsafeRawBufferPointer(rebasing: features[0..<featureBytes]),
    noRevocations: UnsafeRawBufferPointer(rebasing: noRevocations[0..<emptyListBytes]),
    root: root)
  // The closure fixture is independently signed by the probe identity. On
  // aarch64 that is deliberately a second admission beside the independent W1
  // image, so dependency resolution never weakens the independent-signer case.
  let closureBench = AdmissionBench(
    scratch: scratch,
    workspace: NativeImageAuthenticationWorkspace(
      signingMessage: message, identityScratch: identityScratch,
      ed25519LeafCertificate: edCertificate, mldsa65LeafCertificate: mlCertificate,
      rootCertificate: rootCertificate, ed25519LeafSubject: edSubject,
      mldsa65LeafSubject: mlSubject, chainWorkA: chainWorkA, chainWorkB: chainWorkB,
      mldsaWork: mldsaWork),
    entitlements: UnsafeRawBufferPointer(policy),
    features: UnsafeRawBufferPointer(rebasing: features[0..<featureBytes]),
    noRevocations: UnsafeRawBufferPointer(rebasing: noRevocations[0..<emptyListBytes]),
    root: closureRoot)

  // The executable segment: the first loadable program header with exactly
  // read and execute rights.
  var executableHeader = -1
  var header = inspected.programHeaders.lowerBound
  while header + 56 <= inspected.programHeaders.upperBound {
    if word(pristine, header, 4) == 1, word(pristine, header + 4, 4) == 5 {
      executableHeader = header
      break
    }
    header += 56
  }
  guard executableHeader >= 0 else {
    probe.record("loader-setup", "executable-segment", "present", false)
    return 1
  }
  let codeOffset = Int(word(pristine, executableHeader + 8, 8))
  let chainBytes = Int(word(pristine, signatureRange.lowerBound + 4, 4))

  // --- Image integrity (section 7.2 step 1). -------------------------------
  var started = instructions()
  let admitted = bench.admit(pristine)
  let admissionCost = instructions() &- started
  probe.record("loader-image", "signed-image", "admitted", admitted == nil)

  func alteredImage(flipping offset: Int) -> UnsafeRawBufferPointer {
    copy(pristine, into: altered)
    altered[offset] ^= 1
    return UnsafeRawBufferPointer(altered)
  }
  started = instructions()
  let tamperedCode = bench.admit(alteredImage(flipping: codeOffset))
  let refusalCost = instructions() &- started
  probe.record(
    "loader-image", "tampered-executable-segment", "refused-signature-invalid",
    tamperedCode == .signatureInvalid)
  probe.record(
    "loader-image", "tampered-entry-instruction", "refused-signature-invalid",
    bench.admit(alteredImage(flipping: codeOffset + Int(inspected.entry - word(pristine, executableHeader + 16, 8))))
      == .signatureInvalid)
  probe.record(
    "loader-image", "tampered-ed25519-signature", "refused-signature-invalid",
    bench.admit(alteredImage(flipping: signatureRange.lowerBound + 8 + chainBytes))
      == .signatureInvalid)
  probe.record(
    "loader-image", "tampered-mldsa65-signature", "refused-signature-invalid",
    bench.admit(alteredImage(flipping: signatureRange.upperBound - 1)) == .signatureInvalid)
  let forgedTrain = bench.admit(alteredImage(flipping: trainRange.lowerBound + 6))
  probe.record(
    "loader-image", "edited-train-note", "refused-never-by-train-cause",
    forgedTrain == .signatureInvalid || forgedTrain == .invalid)
  probe.record(
    "loader-image", "unpinned-root", "refused-signature-invalid",
    bench.admit(pristine, root: UnsafeRawBufferPointer(otherRoot)) == .signatureInvalid)
  probe.record(
    "loader-image", "signer-class-not-accepted", "refused-signature-invalid",
    bench.admit(pristine, signer: .userPlatform) == .signatureInvalid)

  // --- Expiry and revocation. ----------------------------------------------
  probe.record(
    "loader-expiry", "expired-delivery-unit", "refused-delivery-unit-expired",
    bench.admit(pristine, year: 40, month: 1, week: 1) == .deliveryUnitExpired)
  probe.record(
    "loader-expiry", "expired-certificate", "refused-signature-invalid",
    bench.admit(pristine, at: 1_895_356_800) == .signatureInvalid)
  probe.record(
    "loader-expiry", "revoked-build-identifier", "refused-signature-invalid",
    bench.admit(
      pristine, revocations: UnsafeRawBufferPointer(rebasing: revoking[0..<revokingBytes]))
      == .signatureInvalid)

  // --- Train and target. ---------------------------------------------------
  probe.record(
    "loader-target", "built-for-later-train", "refused-built-for-another-train",
    bench.admit(pristine, year: 26, month: 10, week: 1) == .builtForAnotherTrain)
  probe.record(
    "loader-target", "missing-cpu-feature", "refused-unsupported-cpu-feature",
    bench.admit(
      pristine, features: UnsafeRawBufferPointer(rebasing: reducedFeatures[0..<reducedBytes]))
      == .unsupportedCPUFeature)
  // The image is of this machine; a kernel of either other machine refuses
  // the same bytes.
  probe.record(
    "loader-target", "other-architecture-first", "refused-invalid",
    bench.admit(pristine, machine: otherMachines.0) == .invalid)
  probe.record(
    "loader-target", "other-architecture-second", "refused-invalid",
    bench.admit(pristine, machine: otherMachines.1) == .invalid)
  // A signature failure outranks every later cause.
  probe.record(
    "loader-target", "tampered-and-expired", "refused-signature-invalid",
    bench.admit(alteredImage(flipping: codeOffset), year: 40, month: 1, week: 1)
      == .signatureInvalid)

  // --- Page integrity at page-in (section 7.2 step 3, TW-007). --------------
  var pageCost: UInt64 = 0
  if let capacity = NativePageIndex.capacity(fileBytes: imageBytes),
    let nodes = arena.values(BlakeCv.self, capacity),
    let index = NativePageIndex(file: pristine, image: inspected, storage: nodes),
    let segment = NativeExecutableSegment(
      file: pristine, image: inspected, programHeader: executableHeader, index: index),
    let frame = arena.values(UInt8.self, Int(segment.pageSize)),
    let proof = arena.bytes(16384),
    let proofBytes = segment.witnesses(
      pageRVA: segment.rva, nodes: UnsafeBufferPointer(nodes), into: proof)
  {
    let page = Int(segment.pageSize)
    let witnesses = UnsafeBufferPointer(
      start: proof.baseAddress?.assumingMemoryBound(to: UInt8.self), count: proofBytes)
    func fill() { for index in 0..<page { frame[index] = pristine[codeOffset + index] } }
    var state = NativeCodeFaultState()
    fill()
    started = instructions()
    let first = state.prepare(
      segment: segment, pageRVA: segment.rva, frame: frame, witnesses: witnesses)
    pageCost = instructions() &- started
    var tailZero = true
    for index in Int(segment.fileBytes)..<page where frame[index] != 0 { tailZero = false }
    probe.record(
      "loader-page", "signed-page", "verified-tail-zeroed", first == .prepared && tailZero)
    fill()
    probe.record(
      "loader-page", "signed-page-again", "verified",
      state.prepare(segment: segment, pageRVA: segment.rva, frame: frame, witnesses: witnesses)
        == .prepared)
    // A page past the executable file extent is not code of this image.
    probe.record(
      "loader-page", "page-outside-segment", "refused",
      segment.fileOffset(pageRVA: segment.rva + segment.pageSize) == nil)
    var other = NativeCodeFaultState()
    fill()
    frame[page - 1] ^= 0x80
    probe.record(
      "loader-page", "tampered-padding-after-load", "code-signature-invalid",
      other.prepare(segment: segment, pageRVA: segment.rva, frame: frame, witnesses: witnesses)
        == .invalidated(.codeSignatureInvalid))
    fill()
    frame[0] ^= 1
    probe.record(
      "loader-page", "tampered-page-after-load", "code-signature-invalid",
      state.prepare(segment: segment, pageRVA: segment.rva, frame: frame, witnesses: witnesses)
        == .invalidated(.codeSignatureInvalid))
    fill()
    probe.record(
      "loader-page", "pristine-page-after-invalidation", "image-stays-invalid",
      state.prepare(segment: segment, pageRVA: segment.rva, frame: frame, witnesses: witnesses)
        == .alreadyInvalid && state.invalid)
  } else {
    probe.record("loader-page", "page-index", "built", false)
  }

  // --- Binding the signed image's own records (section 7.2 step 3). --------
  // On x64 and rv64 the admitted fixture carries a writable data segment
  // with RELR, authenticated and function-import slots. AArch64's independent
  // W1 image carries its one eager LibTessera function import. Stage exactly
  // the authenticated bytes, validate the signed write set and apply the
  // machine's complete binding composition.
  var signedImageBindings = false
  var initialTLSBlockInitialized = false
  var initializersSealedInOrder = false
  var reservationBytes: UInt64 = 0
  let probePage = imagePage(ownMachine)
  header = inspected.programHeaders.lowerBound
  while header + 56 <= inspected.programHeaders.upperBound {
    if word(pristine, header, 4) == 1 {
      let end = word(pristine, header + 16, 8) + word(pristine, header + 40, 8)
      let rounded = end + ((probePage - end % probePage) % probePage)
      if rounded > reservationBytes { reservationBytes = rounded }
    }
    header += 56
  }
  if let loaderRecordBytes = inspected.loaderRecords,
    reservationBytes != 0, reservationBytes <= UInt64(Int.max)
  {
    let signedSection = UnsafeRawBufferPointer(rebasing: pristine[loaderRecordBytes])
    if let signedDirectory = inspectLoaderRecords(signedSection, addressLimit: reservationBytes),
      let writeCount = loaderWriteSetEntryCount(
        signedDirectory, section: signedSection, imageSize: reservationBytes),
      let writeScratch = arena.values(LoaderWriteDestination.self, writeCount),
      let signedMemory = arena.bytes(Int(reservationBytes)),
      let rollbackBytes = plainImageBindingRollbackByteCount(
        inspected, file: pristine, memoryBytes: reservationBytes),
      rollbackBytes <= UInt64(Int.max),
      let rollback = arena.bytes(Int(rollbackBytes)),
      let importResolution = arena.values(UInt64.self, 1),
      let runtimeResolution = arena.values(ResolvedRuntimeBinding.self, 1),
      let dispatchScratch = arena.bytes(plainDispatchScratchByteCount(signedDirectory)),
      let featureScratch = arena.bytes(featureByteScratchCount(signedDirectory)),
      let initialTLSBlock = arena.bytes(64)
    {
      importResolution[0] = 0x0000_007f_0000_0000
      runtimeResolution[0] = ResolvedRuntimeBinding(
        identifier: 0x0050, address: 0x0000_005d_0000_0000)
      var provider = ProbeFeatureProvider()
      let signedImageBase: UInt64 = 0x0000_0040_0000_0000
      let emptyImport = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let trustedFeatureSet = UnsafeRawBufferPointer(rebasing: features[0..<featureBytes])
      let fallbackFeatureSet = UnsafeRawBufferPointer(rebasing: fallbackFeatures[0..<fallbackBytes])
      let staged = installImageSegments(inspected, file: pristine, memory: signedMemory)
      let writeSet = validateLoaderWriteSet(
        signedDirectory, section: signedSection, imageSize: reservationBytes,
        scratch: writeScratch)
      let boundMemory = UnsafeRawBufferPointer(signedMemory)
      // The same signed image is also the process's first TLS carrier. Derive
      // its block offset through the loader's own initial-layout reservation
      // rather than inventing the architecture's signed TP-relative value.
      var tlsBlockOffset: Int64 = 0
      var tlsReady = false
      var tlsTemplate: ImageTLSTemplate?
      if var layout = StaticTLSLayout(machine: ownMachine, threadPointerAlignment: 64),
        let tlsReservation = reserveInitialImageTLS(inspected, file: pristine, layout: &layout)
      {
        tlsBlockOffset = tlsReservation.blockOffset
        tlsReady = tlsReservation.hasTemplate
        if case .template(let template) = tlsReservation.tls { tlsTemplate = template }
      }
      let tlsSymbol = UInt64(bitPattern: tlsBlockOffset) &+ 4
      #if arch(arm64)
      let emptyRuntime = UnsafeBufferPointer<ResolvedArmRuntimeBinding>(start: nil, count: 0)
      if signedDirectory[.imports].count == 1,
        let bindingScratchBytes = armImageBindingScratchByteCount(signedDirectory),
        let bindingScratch = arena.bytes(bindingScratchBytes)
      {
        var signer = ProcessKeySigner()
        // `signer` and `provider` pass inout rather than being captured: a
        // nested function's capture of an outer `var` boxes it on the heap,
        // and the freestanding probe allocates nothing.
        func bind(
          _ addresses: UnsafeBufferPointer<UInt64>,
          signer: inout ProcessKeySigner, provider: inout ProbeFeatureProvider
        ) -> Bool {
          unsafe applyArmImageBindings(
            inspected, directory: signedDirectory, file: pristine, section: signedSection,
            memory: signedMemory, imageBase: signedImageBase,
            importAddresses: addresses,
            runtimeBindings: emptyRuntime, trustedFeatures: trustedFeatureSet, tlsBlockOffset: 0,
            scratch: bindingScratch, rollback: rollback, signer: &signer, provider: &provider)
        }
        let importRecord = signedDirectory[.imports].bytes.lowerBound
        let slot = word(signedSection, importRecord, 8)
        let tag = word(signedSection, importRecord + 26, 4)
        let slotIndex = Int(slot)
        // A missing resolution refuses before the import write; the writable
        // file-backed bytes return to their signed image state.
        let rolledBack = staged && writeSet && !bind(emptyImport, signer: &signer, provider: &provider)
          && word(boundMemory, slotIndex, 8) == 0
        let restaged = rolledBack
          && installImageSegments(inspected, file: pristine, memory: signedMemory)
        let applied = restaged && bind(UnsafeBufferPointer(importResolution), signer: &signer, provider: &provider)
        let slotAddress = signedImageBase + slot
        let modifier = (slotAddress & 0x0000_ffff_ffff_ffff) | ((tag & 0xffff) << 48)
        let stored = word(boundMemory, slotIndex, 8)
        signedImageBindings = applied && signer.signatures == 1 && stored != importResolution[0]
          && authenticatePointer(stored, modifier) == importResolution[0]
      }
      #else
      let emptyRuntime = UnsafeBufferPointer<ResolvedRuntimeBinding>(start: nil, count: 0)
      let resolvedRuntime = UnsafeBufferPointer(runtimeResolution)
      // `provider` passes inout and the TLS inputs are copied immutable rather
      // than being captured: a nested function's capture of an outer `var`
      // boxes it on the heap, and the freestanding probe allocates nothing.
      let tlsReadyForBind = tlsReady
      let tlsBlockOffsetForBind = tlsBlockOffset
      func bind(
        _ addresses: UnsafeBufferPointer<UInt64>,
        _ runtimes: UnsafeBufferPointer<ResolvedRuntimeBinding>,
        _ cpuFeatures: UnsafeRawBufferPointer,
        _ refuseFeature: Bool,
        provider: inout ProbeFeatureProvider
      ) -> Bool {
        provider.observe(cpuFeatures)
        provider.refuse = refuseFeature
        provider.values = 0
        guard tlsReadyForBind else { return false }
        return applyPlainImageBindings(
          inspected, directory: signedDirectory, file: pristine, section: signedSection,
          memory: signedMemory, imageBase: signedImageBase, machine: ownMachine,
          importAddresses: addresses,
          runtimeBindings: runtimes, trustedFeatures: cpuFeatures, tlsBlockOffset: tlsBlockOffsetForBind,
          dispatchScratch: dispatchScratch, featureScratch: featureScratch,
          rollback: rollback, provider: &provider)
      }
      func signedBytesRemain() -> Bool {
        word(boundMemory, 0x8100, 8) == inspected.entry
          && word(boundMemory, 0x8108, 8) == inspected.entry + 4
          && word(boundMemory, 0x8200, 8) == inspected.entry + 0x10
          && word(boundMemory, 0x8208, 8) == inspected.entry + 0x20
          && word(boundMemory, 0x8010, 8) == 0
          && word(boundMemory, 0x8018, 8) == 0
          && word(boundMemory, 0x8020, 8) == 0
          && boundMemory[0x8028] == 0
          && word(boundMemory, 0x8030, 8) == 0
          && word(boundMemory, 0x8038, 8) == inspected.entry + 0x10
      }
      // A missing import resolution refuses after RELR and authenticated
      // writes; every writable file-backed byte returns to its signed state.
      let importRolledBack = staged && writeSet
        && !bind(emptyImport, resolvedRuntime, trustedFeatureSet, false, provider: &provider) && signedBytesRemain()
      let restagedForRuntime = importRolledBack
        && installImageSegments(inspected, file: pristine, memory: signedMemory)
      // With the import resolved but no runtime resolution, refusal happens
      // one table later and still rolls the import write back too.
      let runtimeRolledBack = restagedForRuntime
        && !bind(UnsafeBufferPointer(importResolution), emptyRuntime, trustedFeatureSet, false, provider: &provider)
        && signedBytesRemain()
      let restagedForFeature = runtimeRolledBack
        && installImageSegments(inspected, file: pristine, memory: signedMemory)
      // Feature observations are the last binding input. When they are
      // unavailable the refusal happens after relocation, import, runtime,
      // dispatch and TLS writes, and rollback still restores every one of them.
      let featureRolledBack = restagedForFeature
        && !bind(
          UnsafeBufferPointer(importResolution), resolvedRuntime, trustedFeatureSet, true,
          provider: &provider)
        && signedBytesRemain()
      let restagedForFallback = featureRolledBack
        && installImageSegments(inspected, file: pristine, memory: signedMemory)
      // Without the preferred candidate's feature the same signed image
      // selects its featureless default. That is a successful bind, not a
      // refusal: every dispatch record must carry that default.
      let fallbackSelected = restagedForFallback
        && bind(UnsafeBufferPointer(importResolution), resolvedRuntime, fallbackFeatureSet, false, provider: &provider)
        && provider.values == 1
        && word(boundMemory, 0x8020, 8) == signedImageBase + inspected.entry + 0x10
        && word(boundMemory, 0x8038, 8) == signedImageBase + inspected.entry + 0x10
        && boundMemory[0x8028] == 0
        && word(boundMemory, 0x8030, 8) == tlsSymbol
      let restaged = fallbackSelected
        && installImageSegments(inspected, file: pristine, memory: signedMemory)
      let applied = restaged
        && bind(UnsafeBufferPointer(importResolution), resolvedRuntime, trustedFeatureSet, false, provider: &provider)
      signedImageBindings = applied
        && word(boundMemory, 0x8100, 8) == signedImageBase + inspected.entry
        && word(boundMemory, 0x8108, 8) == signedImageBase + inspected.entry + 4
        && word(boundMemory, 0x8200, 8) == signedImageBase + inspected.entry + 0x10
        && word(boundMemory, 0x8208, 8) == signedImageBase + inspected.entry + 0x20
        && word(boundMemory, 0x8010, 8) == 0x0000_007f_0000_0000
        && word(boundMemory, 0x8018, 8) == 0x0000_005d_0000_0000
        && word(boundMemory, 0x8020, 8) == signedImageBase + inspected.entry + 0x30
        && word(boundMemory, 0x8038, 8) == signedImageBase + inspected.entry + 0x30
        && boundMemory[0x8028] == 1
        && word(boundMemory, 0x8030, 8) == tlsSymbol

      // Thread memory is initialized from the relocated image, not from the
      // signed file after load. The template's file-backed bytes are copied,
      // its BSS is zeroed and bytes outside its memory extent stay owned by
      // the thread allocator.
      if let template = tlsTemplate {
        for index in 0..<initialTLSBlock.count { initialTLSBlock[index] = 0xa5 }
        let initialCopied = initializeTLSBlockFromLoadedImage(
          template, image: inspected, file: pristine, relocatedImage: boundMemory,
          memory: initialTLSBlock)
        var initialTailPreserved = true
        if template.memoryBytes < UInt64(initialTLSBlock.count) {
          for index in Int(template.memoryBytes)..<initialTLSBlock.count
          where initialTLSBlock[index] != 0xa5 {
            initialTailPreserved = false
          }
        }
        initialTLSBlockInitialized = initialCopied
          && initializedTLSBlockMatches(template, file: pristine, memory: initialTLSBlock)
          && initialTailPreserved
      }
      #endif
    }
  }
  #if arch(arm64)
  probe.record(
    "loader-binding", "signed-image-records", "process-key-import-applied-refusal-rolled-back",
    signedImageBindings)
  #else
  probe.record(
    "loader-binding", "signed-image-records", "relr-authenticated-import-runtime-dispatch-tls-feature-applied",
    signedImageBindings)
  probe.record(
    "loader-tls", "initial-thread-block", "template-copied-bss-zeroed-tail-preserved",
    initialTLSBlockInitialized)

  // Native initializers are part of the same authenticated image. Their plan
  // emits nothing while the load is unsealed; after the one-way seal it emits
  // the signed canonical `(priority, function index)` order, not text order.
  if var plan = inspectImageInitializers(
    inspected, file: pristine, machine: ownMachine, context: .processMainThread)
  {
    let quietBeforeSeal = plan.next() == nil
    let sealed = plan.sealForExecution()
    let first = plan.next()
    let second = plan.next()
    let exhausted = plan.next() == nil && plan.complete
    if let first, let second {
      initializersSealedInOrder = plan.context == .processMainThread && plan.count == 2
        && quietBeforeSeal && sealed && !plan.sealForExecution()
        && first.imageOffset == inspected.entry + 0x30
        && first.typeTag == 0xd441_5060 && first.priority == 4 && first.functionIndex == 9
        && second.imageOffset == inspected.entry + 0x10
        && second.typeTag == 0xd441_5060 && second.priority == 4 && second.functionIndex == 11
        && exhausted
    }
  }
  probe.record(
    "loader-initializers", "signed-image-plan", "sealed-then-canonical-order",
    initializersSealedInOrder)
  #endif

  // --- A signed dependency closure and process-start handoff (7.2 steps 3
  // to 5). ProbeLib is a real signed framework image: the process loader
  // admits it when the executable's import names it, resolves the import
  // through its dynamic export index, installs the dependency first and gives
  // the main thread every initializer in closure load order. -------------
  var closureMissingRefused = false
  var closureHandoff = false
  var closureEntryGate = false
  var closureUnloadNewestFirst = false
  var closureLateTLS = false
  var closureLateTLSOverlap = false
  if libraryBytes != 0,
    let libraryInspected = inspectELF(
      library, target: ownMachine, addressLimit: UInt64.max, finalized: false,
      requiresEntry: false, requiresLoaderRecords: true),
    let executableRecordBytes = closureInspected.loaderRecords,
    let libraryRecordBytes = libraryInspected.loaderRecords,
    let executableSpan = probeReservationBytes(of: closureInspected, file: closureFile, machine: ownMachine),
    let librarySpan = probeReservationBytes(of: libraryInspected, file: library, machine: ownMachine)
  {
    let executableSection = UnsafeRawBufferPointer(rebasing: closureFile[executableRecordBytes])
    let librarySection = UnsafeRawBufferPointer(rebasing: library[libraryRecordBytes])
    if let executableDirectory = inspectLoaderRecords(executableSection, addressLimit: executableSpan),
      let libraryDirectory = inspectLoaderRecords(librarySection, addressLimit: librarySpan),
      let exportNeed = imageExportRequirement(libraryInspected, file: library),
      let exportRecords = arena.values(ImageExportRecord.self, exportNeed.exports),
      let exportNames = arena.bytes(exportNeed.nameBytes),
      let exportMetadata = arena.bytes(exportNeed.metadataBytes),
      let exportIndex = ImageExportIndex(
        libraryInspected, file: library, machine: ownMachine,
        storage: ImageExportStorage(
          records: exportRecords, names: exportNames, metadata: exportMetadata)),
      let moduleBytes = arena.bytes(8),
      let entries = arena.values(ProcessImageEntry<Int>?.self, 2),
      let frames = arena.values(ProcessImageFrame<Int>?.self, 2),
      let modules = arena.values(ImageModuleRecord.self, 2),
      let registrations = arena.values(ProcessImageRecord.self, 2),
      let importWords = arena.values(UInt64.self, 1),
      let events = arena.values(Int.self, 7),
      let occupied = arena.values(Range<UInt64>.self, 2),
      let exceptionScratch = arena.bytes(16),
      librarySpan <= UInt64(Int.max),
      executableSpan <= UInt64(Int.max),
      executableSpan % imagePage(ownMachine) == 0,
      let finalProtections = arena.bytes(Int(executableSpan / imagePage(ownMachine))),
      let libraryMemory = arena.bytes(Int(librarySpan)),
      let firstLateTLSBlock = arena.bytes(64),
      let secondLateTLSBlock = arena.bytes(64),
      let tlsDestinations = arena.values(UnsafeMutableRawBufferPointer.self, 2),
      let tlsOrder = arena.values(Int.self, 2)
    {
      let moduleName: StaticString = "ProbeLib"
      for index in 0..<moduleName.utf8CodeUnitCount {
        moduleBytes[index] = moduleName.utf8Start[index]
      }
      for index in 0..<modules.count { modules[index] = ImageModuleRecord() }
      for index in 0..<registrations.count { registrations[index] = ProcessImageRecord() }
      let executableRecords = ProcessImageRecords(
        directory: executableDirectory, section: executableSection,
        name: UnsafeRawBufferPointer(start: nil, count: 0))
      let libraryRecords = ProcessImageRecords(
        directory: libraryDirectory, section: librarySection,
        name: UnsafeRawBufferPointer(moduleBytes))
      var installer = ProbeClosureInstaller(
        bench: closureBench, executableFile: closureFile, executableInspected: closureInspected,
        executableSpan: executableSpan, libraryFile: library,
        libraryInspected: libraryInspected, libraryRecords: libraryRecords,
        libraryExports: exportIndex, librarySpan: librarySpan, machine: ownMachine,
        exceptionScratch: exceptionScratch, importWords: importWords, events: events,
        occupied: occupied)
      guard
        var process = ProcessImageSet<ProbeClosureInstaller>(
          entries: entries, frames: frames, modules: modules, registrations: registrations)
      else { return probe.failures + 1 }

      installer.libraryAvailable = false
      let missing = process.load(
        0, records: executableRecords, context: .processMainThread, installer: &installer)
      if case .refused(.moduleMissing) = missing {
        closureMissingRefused = process.count == 0 && installer.eventCount == 1
          && events[0] == 21 && !installer.finished
          && ProcessImageSetRefusal.moduleMissing.runtimeReport
            == LoaderRuntimeReport(family: .tir, number: 200)
      }

      installer.libraryAvailable = true
      let loaded = process.load(
        0, records: executableRecords, context: .processMainThread, installer: &installer)
      var loadedClosure = false
      if case .loaded(first: 0, count: 2) = loaded {
        loadedClosure = closureBench.admit(closureFile) == nil
          && process.count == 2 && installer.finished
          && installer.libraryBase != 0 && installer.executableBase != 0
          && installer.executableImport == installer.libraryBase + 0x4010
      }

      // The first-user-thread gate is part of the same loaded closure: while
      // even one main-thread initializer remains unemitted there is no entry,
      // however well-formed the executable and its protection evidence are.
      let protectionPlanReady = probeEntryProtectionPlan(
        image: closureInspected, file: closureFile, machine: ownMachine,
        reservationBytes: executableSpan, output: finalProtections)
      let finalProtectionInput = UnsafeBufferPointer(
        start: finalProtections.baseAddress?.assumingMemoryBound(to: UInt8.self),
        count: finalProtections.count)
      let earlyEntry = process.admitInitialProcessEntry(
        executable: 1, image: closureInspected, file: closureFile, machine: ownMachine,
        finalProtections: finalProtectionInput, bootstrapChannel: 0x51)
      let entryWaitsForInitializers = protectionPlanReady
        && earlyEntry == .refused(.initializersIncomplete)

      let firstStep = process.nextInitializer(on: .processMainThread)
      let secondStep = process.nextInitializer(on: .processMainThread)
      let thirdStep = process.nextInitializer(on: .processMainThread)
      let fourthStep = process.nextInitializer(on: .processMainThread)
      var firstRun: ProcessImageInitializer?
      var secondRun: ProcessImageInitializer?
      var thirdRun: ProcessImageInitializer?
      if case .run(let value) = firstStep { firstRun = value }
      if case .run(let value) = secondStep { secondRun = value }
      if case .run(let value) = thirdStep { thirdRun = value }
      if let firstRun, let secondRun, let thirdRun {
        closureHandoff = loadedClosure
          && firstRun.image == 0 && firstRun.address == installer.libraryBase + 0x4010
          && firstRun.typeTag == 0xd441_5060 && firstRun.priority == 3
          && secondRun.image == 1
          && secondRun.address == installer.executableBase + closureInspected.entry + 0x30
          && secondRun.typeTag == 0xd441_5060 && secondRun.priority == 4
          && thirdRun.image == 1
          && thirdRun.address == installer.executableBase + closureInspected.entry + 0x10
          && thirdRun.typeTag == 0xd441_5060 && thirdRun.priority == 4
          && fourthStep == .done
      }

      // After the signed initializer sequence is emitted the same gate opens
      // only for a present readable executable entry page. The admitted facts
      // are the exact thread-machine inputs: final PC, bootstrap-channel
      // argument, fixed startup type tag and LibTessera's system-call interval.
      let entryPage = Int(closureInspected.entry / imagePage(ownMachine))
      var entryProtectionRefused = false
      var entryFacts = false
      if protectionPlanReady, entryPage < finalProtections.count {
        let original = finalProtections[entryPage]
        finalProtections[entryPage] = original & ~ImagePageProtection.execute.rawValue
        let notExecutable = process.admitInitialProcessEntry(
          executable: 1, image: closureInspected, file: closureFile, machine: ownMachine,
          finalProtections: finalProtectionInput, bootstrapChannel: 0x51)
        finalProtections[entryPage] = original
        let admitted = process.admitInitialProcessEntry(
          executable: 1, image: closureInspected, file: closureFile, machine: ownMachine,
          finalProtections: finalProtectionInput, bootstrapChannel: 0x51)
        entryProtectionRefused = notExecutable == .refused(.entryNotExecutable)
        if case .admitted(let entry) = admitted {
          let expectedCalls = (installer.libraryBase + 0x4000)..<(installer.libraryBase + 0x4040)
          entryFacts = entry.pc == installer.executableBase + closureInspected.entry
            && entry.argument == 0x51
            && entry.typeTag == TarwinProcessEntry.typeTag
            && entry.systemCallRange == expectedCalls
            && process.tables.systemCallRange == expectedCalls
        }
      }
      closureEntryGate = loadedClosure && closureHandoff && entryWaitsForInitializers
        && entryProtectionRefused && entryFacts

      // The framework of this closure is a second signed image carrying its
      // own PT_TLS template, so the late-image TLS evidence needs no reused
      // template shape: reserve the executable's initial block, close the
      // initial layout's 64 KiB surplus, then reserve the framework's block
      // in that surplus as the image a load after process start would carry.
      // The two signed TP-relative offsets must be distinct; duplicating the
      // initial one would make every thread's two blocks alias. The relocated
      // framework bytes, not the file after load, initialize every existing
      // thread's block.
      if var tlsLayout = StaticTLSLayout(machine: ownMachine, threadPointerAlignment: 64),
        let initialReservation = reserveInitialImageTLS(
          closureInspected, file: closureFile, layout: &tlsLayout),
        tlsLayout.reserveSurplus(),
        case .reserved(let lateReservation) = lateImageTLSReservation(
          libraryInspected, file: library, layout: &tlsLayout),
        case .template(let lateTemplate) = lateReservation.tls
      {
        var templateIsDistinct = true
        if case .template(let initialTemplate) = initialReservation.tls {
          templateIsDistinct = initialTemplate != lateTemplate
        }
        let offsetDistance = lateReservation.blockOffset >= initialReservation.blockOffset
          ? UInt64(lateReservation.blockOffset - initialReservation.blockOffset)
          : UInt64(initialReservation.blockOffset - lateReservation.blockOffset)
        let lateSequence = templateIsDistinct
          && lateReservation.blockOffset != initialReservation.blockOffset
          && offsetDistance >= lateTemplate.memoryBytes
          && lateReservation.blockOffset % Int64(lateTemplate.alignment) == 0
        let libraryStaged = installImageSegments(libraryInspected, file: library, memory: libraryMemory)
        let libraryRelocated = UnsafeRawBufferPointer(libraryMemory)

        for index in 0..<firstLateTLSBlock.count { firstLateTLSBlock[index] = 0xa5 }
        for index in 0..<secondLateTLSBlock.count { secondLateTLSBlock[index] = 0xa5 }
        tlsDestinations[0] = firstLateTLSBlock
        tlsDestinations[1] = secondLateTLSBlock
        let lateInitialized = unsafe initializeLateTLSBlocks(
          lateTemplate, image: libraryInspected, file: library, relocatedImage: libraryRelocated,
          destinations: UnsafeBufferPointer(tlsDestinations), orderScratch: tlsOrder)
        var lateTailsPreserved = true
        if lateTemplate.memoryBytes < UInt64(firstLateTLSBlock.count) {
          for index in Int(lateTemplate.memoryBytes)..<firstLateTLSBlock.count
          where firstLateTLSBlock[index] != 0xa5 || secondLateTLSBlock[index] != 0xa5 {
            lateTailsPreserved = false
          }
        }
        closureLateTLS = lateSequence && libraryStaged && lateInitialized
          && initializedTLSBlockMatches(lateTemplate, file: library, memory: firstLateTLSBlock)
          && initializedTLSBlockMatches(lateTemplate, file: library, memory: secondLateTLSBlock)
          && lateTailsPreserved

        // Overlapping thread blocks are malformed input. Validation of every
        // destination precedes the first copy, so the refusal leaves even the
        // first block byte-for-byte unchanged.
        for index in 0..<firstLateTLSBlock.count { firstLateTLSBlock[index] = 0xa5 }
        for index in 0..<secondLateTLSBlock.count { secondLateTLSBlock[index] = 0xa5 }
        tlsDestinations[0] = firstLateTLSBlock
        tlsDestinations[1] = firstLateTLSBlock
        let overlapRejected = !(unsafe initializeLateTLSBlocks(
          lateTemplate, image: libraryInspected, file: library, relocatedImage: libraryRelocated,
          destinations: UnsafeBufferPointer(tlsDestinations), orderScratch: tlsOrder))
        var overlapLeftUnwritten = overlapRejected
        for index in 0..<firstLateTLSBlock.count
        where firstLateTLSBlock[index] != 0xa5 || secondLateTLSBlock[index] != 0xa5 {
          overlapLeftUnwritten = false
        }
        closureLateTLSOverlap = overlapLeftUnwritten
      }

      process.unloadAll(installer: &installer)
      closureUnloadNewestFirst = process.count == 0 && installer.eventCount == 7
        && events[1] == 2 && events[2] == 1
        && events[3] == 11 && events[4] == 21
        && events[5] == 12 && events[6] == 22
    }
  }
  probe.record(
    "loader-process", "missing-framework", "refused-module-missing-nothing-installed",
    closureMissingRefused)
  probe.record(
    "loader-process", "signed-dependency-closure",
    "dependency-first-export-resolved-main-thread-initializers-in-load-order",
    closureHandoff)
  probe.record(
    "loader-process", "first-user-entry",
    "initializers-and-executable-page-gate-exact-startup-facts",
    closureEntryGate)
  probe.record(
    "loader-process", "process-unload", "images-removed-and-closed-newest-first",
    closureUnloadNewestFirst)
  probe.record(
    "loader-tls", "late-framework-thread-blocks",
    "closure-framework-template-surplus-reserved-every-thread-initialized",
    closureLateTLS)
  probe.record(
    "loader-tls", "overlapping-late-framework-blocks", "refused-before-any-write",
    closureLateTLSOverlap)

  // --- Every relocation kind (section 7.3). --------------------------------
  let imageBase: UInt64 = 0x0000_0040_0000_0000
  let firstTag: UInt32 = 0xd441_5060
  let secondTag: UInt32 = 0xd8d1_d4c7
  var relative = false
  var relativeRefusal = false
  var authenticated = false
  var authenticatedRefusal = false
  if let section = arena.bytes(256), let memory = arena.bytes(4096),
    let signingScratch = arena.bytes(64)
  {
    // RELR: an anchor at 0x100, then a bitmap selecting the second and
    // fourth of the 63 slots after it.
    let sectionBytes = relocationDirectory(
      into: section, anchor: 0x100, bitmap: (0b1010 << 1) | 1,
      firstSlot: 0x200, firstTag: firstTag, secondSlot: 0x208, secondTag: secondTag)
    let records = UnsafeRawBufferPointer(rebasing: section[0..<sectionBytes])
    func stage() {
      for index in 0..<memory.count { memory[index] = 0 }
      for slot in stride(from: 0x100, to: 0x128, by: 8) {
        put(UInt64(0x1000 + slot), 8, into: memory, at: slot)
      }
      put(0x4010, 8, into: memory, at: 0x200)
      put(0x4010, 8, into: memory, at: 0x208)
    }
    func stored(_ slot: Int) -> UInt64 { word(UnsafeRawBufferPointer(memory), slot, 8) }
    if let directory = inspectLoaderRecords(records, addressLimit: UInt64.max),
      directory[.relative].count != 0, directory[.authenticated].count != 0
    {
      stage()
      started = instructions()
      let applied = applyRelativeRelocations(
        directory, section: records, memory: memory, imageBase: imageBase)
      probe.cost("relative-relocations-3-slots", instructions() &- started)
      relative = applied && stored(0x100) == imageBase + 0x1100
        && stored(0x110) == imageBase + 0x1110 && stored(0x120) == imageBase + 0x1120
        // Slots the bitmap does not select keep their words.
        && stored(0x108) == 0x1108 && stored(0x118) == 0x1118
        && stored(0x200) == 0x4010 && stored(0x208) == 0x4010
      // A slot whose rebased word would wrap refuses the image before any
      // write.
      stage()
      put(UInt64.max - 1, 8, into: memory, at: 0x120)
      relativeRefusal = !applyRelativeRelocations(
        directory, section: records, memory: memory, imageBase: imageBase)
        && stored(0x100) == 0x1100 && stored(0x110) == 0x1110

      stage()
      #if arch(arm64)
      // Storage form: each slot holds its target signed with the process IA
      // key under the slot's own address and type tag.
      var signer = ProcessKeySigner()
      started = instructions()
      let signed = unsafe applyArmAuthenticatedRelocations(
        directory, section: records, memory: memory, imageBase: imageBase,
        scratch: signingScratch, signer: &signer)
      probe.cost("authenticated-relocations-2-slots", instructions() &- started)
      let target = imageBase + 0x4010
      let firstModifier = (imageBase + 0x200) | UInt64(firstTag & 0xffff) << 48
      let secondModifier = (imageBase + 0x208) | UInt64(secondTag & 0xffff) << 48
      authenticated = signed && signer.signatures == 2
        && stored(0x200) != target && stored(0x208) != target
        // The same target at another address and tag is another word.
        && stored(0x200) != stored(0x208)
        && authenticatePointer(stored(0x200), firstModifier) == target
        && authenticatePointer(stored(0x208), secondModifier) == target
        && stored(0x100) == 0x1100
      // The plain path must refuse a nonempty table on aarch64: an unsigned
      // code pointer is never installed there.
      stage()
      authenticatedRefusal = !applyPlainAuthenticatedRelocations(
        directory, section: records, memory: memory, imageBase: imageBase,
        machine: ElfMachine.aarch64) && stored(0x200) == 0x4010
      #else
      #if arch(x86_64)
      let machine = ElfMachine.x64
      #else
      let machine = ElfMachine.rv64
      #endif
      _ = signingScratch
      started = instructions()
      let plain = applyPlainAuthenticatedRelocations(
        directory, section: records, memory: memory, imageBase: imageBase, machine: machine)
      probe.cost("authenticated-relocations-2-slots", instructions() &- started)
      authenticated = plain && stored(0x200) == imageBase + 0x4010
        && stored(0x208) == imageBase + 0x4010 && stored(0x100) == 0x1100
      #endif
      // A record whose type tag is not a function tag is refused: by the
      // directory inspection, and by the application if handed the bytes.
      let forbidden = relocationDirectory(
        into: section, anchor: 0x100, bitmap: (0b1010 << 1) | 1,
        firstSlot: 0x200, firstTag: firstTag, secondSlot: 0x208, secondTag: 0)
      let invalid = UnsafeRawBufferPointer(rebasing: section[0..<forbidden])
      stage()
      #if arch(arm64)
      var unused = ProcessKeySigner()
      let refusedUntagged = !(unsafe applyArmAuthenticatedRelocations(
        directory, section: invalid, memory: memory, imageBase: imageBase,
        scratch: signingScratch, signer: &unused)) && unused.signatures == 0
      authenticatedRefusal = authenticatedRefusal && refusedUntagged
        && inspectLoaderRecords(invalid, addressLimit: UInt64.max) == nil
        && stored(0x200) == 0x4010
      #else
      authenticatedRefusal = !applyPlainAuthenticatedRelocations(
        directory, section: invalid, memory: memory, imageBase: imageBase, machine: machine)
        && inspectLoaderRecords(invalid, addressLimit: UInt64.max) == nil
        && stored(0x200) == 0x4010
      #endif
    }
  }
  probe.record("loader-relocation-refusal", "relative", "overflowing-slot-refused-unwritten", relativeRefusal)
  probe.record(
    "loader-relocation-refusal", "authenticated-relative", "untagged-record-refused-unwritten",
    authenticatedRefusal)

  probe.cost("admission", admissionCost)
  probe.cost("refusal-tampered-executable-segment", refusalCost)
  probe.cost("page-in", pageCost)

  // The `loader.relocations` capture of the conformance catalog: one row
  // per kind, written only for an outcome observed above.
  if relative && authenticated {
    probe.line.text("tarwin-loader-relocation-coverage")
    probe.line.tab()
    probe.line.text("v1")
    probe.line.tab()
    probe.line.text("26.11.1")
    probe.line.emit()
    probe.record("loader-relocation", "relative", "nonempty-relr-decoded-image-base-added", true)
    #if arch(arm64)
    probe.record(
      "loader-relocation", "authenticated-relative",
      "nonempty-type-tag-validated-image-base-added-storage-signed", true)
    #else
    probe.record(
      "loader-relocation", "authenticated-relative",
      "nonempty-type-tag-validated-image-base-added", true)
    #endif
    probe.line.text("end")
    probe.line.tab()
    probe.line.text("tarwin-loader-relocation-coverage")
    probe.line.emit()
  } else {
    probe.record("loader-relocation", relative ? "authenticated-relative" : "relative", "", false)
  }
  return probe.failures
}
