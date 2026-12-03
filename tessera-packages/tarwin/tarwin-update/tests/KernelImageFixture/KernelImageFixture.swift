import Tarboot
import TarwinBoot
import TarwinImage
import TarwinImageLink
import TarwinTrainSigning

/// A static position-independent link shaped like the linker's output for a
/// kernel: code, read-only data, relocated read-only data, writable data,
/// zero-fill and the dynamic relocation table `linkKernelImage` consumes.
public func staticKernelLink(_ architecture: KernelImageArchitecture, codeBytes: Int = 4096) -> [UInt8] {
  func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    (0..<MemoryLayout<T>.size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
  }
  let page = imagePage(architecture.machine)
  let relative: UInt32 = architecture == .aarch64 ? 1027 : architecture == .x64 ? 8 : 3
  let slots = 64
  let codeAt = page
  let codePages = (UInt64(codeBytes) + page - 1) / page
  let readOnlyAt = codeAt + codePages * page
  let relocatedAt = readOnlyAt + page
  let dataAt = relocatedAt + 2 * page
  let zeroFillAt = dataAt + UInt64(slots * 8)
  let dynamicAt = (zeroFillAt + 20000 + 2 * page) / page * page
  var file = [UInt8](repeating: 0, count: 64)
  var names: [UInt8] = [0]
  var headers: [[UInt8]] = [[UInt8](repeating: 0, count: 64)]
  func add(
    _ name: String, type: UInt32, flags: UInt64, address: UInt64, content: [UInt8],
    size: UInt64? = nil, entrySize: UInt64 = 0
  ) {
    let nameAt = UInt32(names.count)
    names += Array(name.utf8) + [0]
    while file.count % 16 != 0 { file.append(0) }
    let offset = UInt64(file.count)
    file += content
    headers.append(
      le(nameAt) + le(type) + le(flags) + le(address) + le(offset)
        + le(size ?? UInt64(content.count)) + le(UInt32(0)) + le(UInt32(0)) + le(UInt64(8))
        + le(entrySize))
  }
  add(
    ".text", type: 1, flags: 6, address: codeAt,
    content: (0..<codeBytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
  add(
    ".rodata", type: 1, flags: 2, address: readOnlyAt,
    content: (0..<128).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 5) })
  add(
    ".data.rel.ro", type: 1, flags: 3, address: relocatedAt,
    content: [UInt8](repeating: 0xee, count: slots * 8))
  add(".data", type: 1, flags: 3, address: dataAt, content: [UInt8](repeating: 0x11, count: slots * 8))
  add(".bss", type: 8, flags: 3, address: zeroFillAt, content: [], size: 20000)
  var table: [UInt8] = []
  for slot in 0..<slots {
    table += le(relocatedAt + UInt64(slot * 8)) + le(UInt64(relative))
    table += le(codeAt + UInt64(slot * 8 % codeBytes))
    table += le(dataAt + UInt64(slot * 8)) + le(UInt64(relative)) + le(readOnlyAt + 8)
  }
  add(".rela.dyn", type: 4, flags: 2, address: dynamicAt, content: table, entrySize: 24)
  add(
    ".dynamic", type: 6, flags: 3, address: dynamicAt + page * 2,
    content: [UInt8](repeating: 0, count: 32), entrySize: 16)
  let namesAt = UInt32(names.count)
  names += Array(".shstrtab".utf8) + [0]
  while file.count % 16 != 0 { file.append(0) }
  let namesOffset = UInt64(file.count)
  file += names
  headers.append(
    le(namesAt) + le(UInt32(3)) + le(UInt64(0)) + le(UInt64(0)) + le(namesOffset)
      + le(UInt64(names.count)) + le(UInt32(0)) + le(UInt32(0)) + le(UInt64(1)) + le(UInt64(0)))
  while file.count % 8 != 0 { file.append(0) }
  let tableOffset = UInt64(file.count)
  for header in headers { file += header }
  var head: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  head += le(UInt16(3)) + le(architecture.machine) + le(UInt32(1)) + le(codeAt + 16)
  head += le(UInt64(0)) + le(tableOffset) + le(UInt32(0)) + le(UInt16(64)) + le(UInt16(56))
  head += le(UInt16(0)) + le(UInt16(64)) + le(UInt16(headers.count))
  head += le(UInt16(headers.count - 1))
  file.replaceSubrange(0..<64, with: head)
  return file
}

/// The kernel image a release of `train` builds for `architecture`: linked
/// by the kernel's linker and signed by `signer`.
public func signedKernelImage(
  _ architecture: KernelImageArchitecture, train: TarwinTrainVersion,
  signer: TrainSigningIdentity, codeBytes: Int = 4096
) -> [UInt8] {
  let version = KernelImageVersion(year: train.year, month: train.month, week: train.week)
  let metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: version, tirVersion: version, expiryTrain: version)!
  let linked = try! linkKernelImage(
    staticKernelLink(architecture, codeBytes: codeBytes), architecture: architecture,
    metadata: metadata)
  let prepared = try! prepareImageSignature(
    linked.bytes, architecture: architecture, chain: signer.certificateChain)
  let values = signer.signatures(over: prepared.message)!
  return try! completeImageSignature(prepared, ed25519: values.ed25519, mldsa65: values.mldsa65)
}
