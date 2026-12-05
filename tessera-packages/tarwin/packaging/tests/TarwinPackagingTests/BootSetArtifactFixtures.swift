import TarbootSet
import TarwinImage
import TarwinImageLink
import TarwinUpdate

// Native-image boot-set fixtures for packaging validation. The static link
// shape is the minimal position-independent ELF inventory the image linker
// consumes: code, read-only data, relocated data, writable data, zero-fill
// and the dynamic-loader relocation records.
struct PackagingStaticLink {
  struct Relocation {
    var offset: UInt64
    var type: UInt32
    var symbol: UInt32 = 0
    var addend: UInt64
  }

  var architecture: KernelImageArchitecture
  var kind: UInt16 = 3
  var codeBytes = 256
  var code: [UInt8]? = nil
  var readOnlyBytes = 128
  var relocatedSlots = 64
  var dataSlots = 16
  var zeroFillBytes: UInt64 = 20000
  var relocations: [Relocation]? = nil
  var entryOffset: UInt64 = 16
  var codeFlags: UInt64 = 6

  var page: UInt64 { architecture.pageBytes }
  var relativeType: UInt32 {
    switch architecture {
    case .aarch64: return 1027
    case .x64: return 8
    case .rv64: return 3
    }
  }
  var codeAt: UInt64 { page }
  var readOnlyAt: UInt64 { 2 * page }
  var relocatedAt: UInt64 { 3 * page }
  var dataAt: UInt64 { (relocatedAt + UInt64(relocatedSlots * 8) + 2 * page - 1) / page * page }
  var zeroFillAt: UInt64 { dataAt + UInt64(dataSlots * 8) }
  var dynamicAt: UInt64 { (zeroFillAt + zeroFillBytes + 2 * page) / page * page }

  var effectiveRelocations: [Relocation] {
    if let relocations { return relocations }
    var out: [Relocation] = []
    for slot in stride(from: 0, to: relocatedSlots, by: 2) {
      out.append(
        .init(
          offset: relocatedAt + UInt64(slot * 8), type: relativeType,
          addend: codeAt + UInt64(slot % codeBytes)))
    }
    for slot in 0..<dataSlots {
      out.append(
        .init(offset: dataAt + UInt64(slot * 8), type: relativeType, addend: readOnlyAt + 8))
    }
    return out
  }

  func bytes() -> [UInt8] {
    func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
      (0..<MemoryLayout<T>.size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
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
      ".text", type: 1, flags: codeFlags, address: codeAt,
      content: code ?? (0..<codeBytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
    add(
      ".rodata", type: 1, flags: 2, address: readOnlyAt,
      content: (0..<readOnlyBytes).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 5) })
    add(
      ".data.rel.ro", type: 1, flags: 3, address: relocatedAt,
      content: [UInt8](repeating: 0xee, count: relocatedSlots * 8))
    add(
      ".data", type: 1, flags: 3, address: dataAt,
      content: [UInt8](repeating: 0x11, count: dataSlots * 8))
    add(".bss", type: 8, flags: 3, address: zeroFillAt, content: [], size: zeroFillBytes)
    var table: [UInt8] = []
    for relocation in effectiveRelocations {
      table += le(relocation.offset)
      table += le(UInt64(relocation.symbol) << 32 | UInt64(relocation.type))
      table += le(relocation.addend)
    }
    add(".rela.dyn", type: 4, flags: 2, address: dynamicAt, content: table, entrySize: 24)
    add(
      ".dynamic", type: 6, flags: 3, address: dynamicAt + page * 2,
      content: [UInt8](repeating: 0, count: 32), entrySize: 16)
    add(".comment", type: 1, flags: 0x30, address: 0, content: Array("linker".utf8))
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
    head += le(kind) + le(architecture.machine) + le(UInt32(1)) + le(codeAt + entryOffset)
    head += le(UInt64(0)) + le(tableOffset) + le(UInt32(0)) + le(UInt16(64)) + le(UInt16(56))
    head += le(UInt16(0)) + le(UInt16(64)) + le(UInt16(headers.count))
    head += le(UInt16(headers.count - 1))
    file.replaceSubrange(0..<64, with: head)
    return file
  }
}

enum PackagingBootSetFixtureError: Error {
  case invalid
}

let packagingBootDriverPath = "drivers/nvme"

func packagingBootSetImage(
  _ role: ImageRole, architecture: KernelImageArchitecture = .aarch64
) throws -> [UInt8] {
  var link = PackagingStaticLink(architecture: architecture)
  link.relocatedSlots = 64
  let train = KernelImageVersion(year: 26, month: 11, week: 1)
  guard var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: train, tirVersion: train, expiryTrain: train)
  else { throw PackagingBootSetFixtureError.invalid }
  metadata.role = role
  return try linkKernelImage(link.bytes(), architecture: architecture, metadata: metadata).bytes
}

func packagingDigestBytes(_ digest: Digest256) -> [UInt8] {
  (0..<32).map { digest.byte($0) }
}

/// One complete boot-set archive whose native members are real linked image
/// artifacts. `driver` may be replaced by a wrongly shaped image when a test
/// needs artifact validation to refuse it.
func packagingCompleteBootSet(
  slot: String, targetRoot: Digest256, driver: [UInt8]? = nil,
  architecture: KernelImageArchitecture = .aarch64
) throws -> [UInt8] {
  let configuration = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":7,\"slot\":\"\(slot)\"}".utf8)
  return try packCompleteBootSetArchive(
    [
      BootSetMember(
        path: "kernel", bytes: packagingBootSetImage(.kernel, architecture: architecture)),
      BootSetMember(path: "boot.json", bytes: configuration),
      BootSetMember(
        path: "tessera.init",
        bytes: packagingBootSetImage(.systemExecutable, architecture: architecture)),
      BootSetMember(
        path: "devicekit.manager",
        bytes: packagingBootSetImage(.systemExecutable, architecture: architecture)),
      BootSetMember(
        path: "LibTessera",
        bytes: packagingBootSetImage(.systemFramework, architecture: architecture)),
      BootSetMember(path: "system.trfs.root", bytes: packagingDigestBytes(targetRoot)),
      BootSetMember(
        path: packagingBootDriverPath,
        bytes: driver ?? packagingBootSetImage(.driver, architecture: architecture)),
    ], driverNames: [packagingBootDriverPath])
}
