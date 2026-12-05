#if canImport(Darwin)
import Darwin
#endif
import Foundation
import TarwinLoader
import TarwinLoaderHosted
import TarwinMMHosted
import Testing

private enum Failure: Error { case untrusted, unexpectedRecord, map }

/// The `.tirinit` forms the fixture emits. `ordered` is two canonical
/// records naming real tagged entries; the others are each malformed in
/// exactly one way.
private enum InitializerFixture {
  case ordered, wrongOrder, tagMismatch, unaligned, missingPad
}

private func elf(
  train: UInt8, trapSites: [UInt32]? = nil, importsDependency: Bool = false,
  dispatchField: Bool = false, hasEntry: Bool = true,
  initializers: InitializerFixture? = nil
) -> Data {
  let page = Int(hostedPageSize)
  // The notes follow the last loaded file page (Tessera profile).
  let notes = 4 * page
  var file = Data(count: notes + 256)
  func put<T: FixedWidthInteger>(_ x: T, _ at: Int) {
    var word = x.littleEndian
    withUnsafeBytes(of: &word) { file.replaceSubrange(at..<(at + $0.count), with: $0) }
  }
  put(UInt32(0x464c_457f), 0)
  file[4...6] = Data([2, 1, 1])[...]
  put(UInt16(3), 16)
  put(UInt16(183), 18)
  put(UInt32(1), 20)
  put(UInt64(hasEntry ? page : 0), 24)
  put(UInt64(64), 32)
  put(UInt16(64), 52)
  put(UInt16(56), 54)
  put(UInt16(4), 56)
  func header(_ index: Int, _ type: UInt32, _ flags: UInt32, _ offset: Int,
    _ address: Int, _ bytes: Int, _ size: Int
  ) {
    let p = 64 + index * 56
    put(type, p)
    put(flags, p + 4)
    put(UInt64(offset), p + 8)
    put(UInt64(address), p + 16)
    put(UInt64(bytes), p + 32)
    put(UInt64(size), p + 40)
    put(UInt64(page), p + 48)
  }
  var note = notes
  for kind in 1...7 {
    let size = kind == 1 ? 32 : 1
    put(UInt32(8), note)
    put(UInt32(size), note + 4)
    put(UInt32(kind), note + 8)
    file[(note + 12)..<(note + 20)] = Data("Tessera\0".utf8)[...]
    if kind == 4 { file[note + 20] = train }
    note += 20 + ((size + 3) & ~3)
  }
  header(0, 1, 5, page, page, 8, 8)
  header(1, 1, 6, 2 * page, 2 * page, page + 16, 2 * page)
  header(2, 0x6474_e552, 4, 2 * page, 2 * page, 1, 1)
  header(3, 4, 0, notes, 0, note - notes, 0)
  put(UInt32(0x5280_0540), page)
  put(UInt32(0xd65f_03c0), page + 4)
  file[2 * page] = 12
  file[3 * page] = 13
  if let trapSites {
    let sections = file.count
    let names = sections + 3 * 64
    let sectionNames = Data("\0.shstrtab\0.tirtrap\0".utf8)
    let traps = names + sectionNames.count
    file.append(Data(count: 3 * 64))
    file.append(sectionNames)
    file.append(Data(count: 4 + trapSites.count * 8))
    put(UInt64(sections), 40)
    put(UInt16(64), 58)
    put(UInt16(3), 60)
    put(UInt16(1), 62)
    put(UInt32(1), sections + 64)
    put(UInt32(3), sections + 68)
    put(UInt64(names), sections + 88)
    put(UInt64(sectionNames.count), sections + 96)
    put(UInt32(11), sections + 128)
    put(UInt32(1), sections + 132)
    put(UInt64(traps), sections + 152)
    put(UInt64(4 + trapSites.count * 8), sections + 160)
    put(UInt32(trapSites.count), traps)
    for (index, site) in trapSites.enumerated() {
      put(site, traps + 4 + index * 8)
      if site == UInt32(page + 4) { put(UInt16(7), traps + 8 + index * 8) }
    }
    header(0, 1, 5, page, page, 16, 16)
    put(UInt32(0xd400_0001), page)
    put(UInt32(0xd420_00e0), page + 4)
    put(UInt32(0xd400_0001), page + 8)
    put(UInt32(0xd65f_03c0), page + 12)
  }
  if importsDependency || dispatchField {
    let sections = file.count
    let names = sections + 3 * 64
    let sectionNames = Data("\0.shstrtab\0.tirload\0".utf8)
    let records = names + sectionNames.count
    let headerBytes = dispatchField ? 160 : 144
    let item = records + headerBytes
    let itemSize = dispatchField ? 0 : 36
    let dispatchBytes = dispatchField ? 24 : 0
    let gpuBytes = dispatchField ? 4 : (importsDependency ? 4 : 0)
    let fieldBytes = dispatchField ? 16 : 0
    let total = headerBytes + itemSize + dispatchBytes + gpuBytes + fieldBytes
    file.append(Data(count: 3 * 64))
    file.append(sectionNames)
    file.append(Data(count: total))
    put(UInt64(sections), 40)
    put(UInt16(64), 58)
    put(UInt16(3), 60)
    put(UInt16(1), 62)
    put(UInt32(1), sections + 64)
    put(UInt32(3), sections + 68)
    put(UInt64(names), sections + 88)
    put(UInt64(sectionNames.count), sections + 96)
    put(UInt32(11), sections + 128)
    put(UInt32(1), sections + 132)
    put(UInt64(records), sections + 152)
    put(UInt64(total), sections + 160)
    put(UInt32(0x3144_4c54), records)
    put(UInt16(dispatchField ? 2 : 1), records + 4)
    put(UInt16(dispatchField ? 9 : 8), records + 6)
    put(UInt32(total), records + 8)
    if dispatchField {
      let dispatch = records + headerBytes
      let gpu = dispatch + dispatchBytes
      let field = gpu + gpuBytes
      var starts = [Int](repeating: dispatch, count: 9)
      starts[4] = dispatch
      starts[5] = gpu
      starts[6] = gpu
      starts[7] = field
      starts[8] = field
      for table in 0..<9 { put(UInt32(starts[table] - records), records + 16 + 16 * table) }
      put(UInt32(dispatchBytes), records + 16 + 4 * 16 + 4)
      put(UInt32(1), records + 16 + 4 * 16 + 8)
      put(UInt32(gpuBytes), records + 16 + 6 * 16 + 4)
      put(UInt32(1), records + 16 + 6 * 16 + 8)
      put(UInt32(fieldBytes), records + 16 + 8 * 16 + 4)
      put(UInt32(1), records + 16 + 8 * 16 + 8)
      put(UInt64(2 * page + 8), dispatch)
      put(UInt32(0x1234_5678), dispatch + 8)
      put(UInt16(1), dispatch + 12)
      put(UInt64(UInt64(page)), dispatch + 14)
      put(UInt16(0), dispatch + 22)
      put(UInt64(2 * page + 16), field)
      put(UInt64(2 * page + 8), field + 8)
      put(UInt64(UInt64(page)), 2 * page + 16)
    } else {
      for table in 0..<8 {
        put(UInt32(table <= 2 ? 144 : table <= 6 ? 144 + itemSize : total), records + 16 + 16 * table)
      }
      put(UInt32(itemSize), records + 52)
      put(UInt32(1), records + 56)
      put(UInt32(4), records + 116)
      put(UInt32(1), records + 120)
      put(UInt64(2 * page + 8), item)
      file[item + 10] = 1
      put(UInt32(0x1234_5678), item + 26)
      put(UInt16(1), item + 30)
      file[item + 32] = 65
      put(UInt16(1), item + 33)
      file[item + 35] = 66
    }
  }
  if let initializers {
    // Two tagged local entries in the executable segment. The first pad is
    // at page + 0x10 and the second at page + 0x20; each tag is the four
    // bytes before its entry, and each entry opens with `bti c`.
    header(0, 1, 5, page, page, 0x40, 0x40)
    let firstTag: UInt32 = 0xd441_5060
    let secondTag: UInt32 = 0xd8d1_d4c7
    for (offset, tag) in [(0x10, firstTag), (0x20, secondTag)] {
      if initializers != .missingPad || offset == 0x10 {
        put(tag, page + offset - 4)
        put(UInt32(0xd503_245f), page + offset)
      }
      put(UInt32(0xd65f_03c0), page + offset + 4)
    }
    // The records as the table claims them, in table order. `ordered` is
    // the canonical strictly ascending `(priority, function index)` order.
    let first = (rva: page + 0x10, tag: firstTag, priority: UInt16(3), index: UInt32(5))
    let second = (rva: page + 0x20, tag: secondTag, priority: UInt16(4), index: UInt32(9))
    var records: [(rva: Int, tag: UInt32, priority: UInt16, index: UInt32)]
    switch initializers {
    case .ordered, .missingPad: records = [first, second]
    case .wrongOrder: records = [second, first]
    case .tagMismatch: records = [(rva: first.rva, tag: firstTag &+ 1, priority: 3, index: 5), second]
    case .unaligned: records = [(rva: page + 0x18, tag: firstTag, priority: 3, index: 5), second]
    }
    let sections = file.count
    let names = sections + 3 * 64
    let sectionNames = Data("\0.shstrtab\0.tirinit\0".utf8)
    let table = names + sectionNames.count
    let tableBytes = 16 + records.count * 20
    file.append(Data(count: 3 * 64))
    file.append(sectionNames)
    file.append(Data(count: tableBytes))
    put(UInt64(sections), 40)
    put(UInt16(64), 58)
    put(UInt16(3), 60)
    put(UInt16(1), 62)
    put(UInt32(1), sections + 64)
    put(UInt32(3), sections + 68)
    put(UInt64(names), sections + 88)
    put(UInt64(sectionNames.count), sections + 96)
    put(UInt32(11), sections + 128)
    put(UInt32(1), sections + 132)
    put(UInt64(table), sections + 152)
    put(UInt64(tableBytes), sections + 160)
    file[table...(table + 3)] = Data([0x54, 0x49, 0x4e, 0x49])[...]
    put(UInt16(1), table + 4)
    put(UInt32(records.count), table + 8)
    for (ordinal, record) in records.enumerated() {
      let at = table + 16 + ordinal * 20
      put(UInt64(record.rva), at)
      put(record.tag, at + 8)
      put(record.priority, at + 12)
      put(record.index, at + 16)
    }
  }
  return file
}

private final class Task: HostedTaskMappings {
  var mapped = [HostedMapCommand]()
  var failAt: Int?
  func map(_ command: HostedMapCommand) throws {
    if mapped.count == failAt { throw Failure.map }
    mapped.append(command)
  }
  func unmap(address: UInt64, size: UInt64) throws {
    mapped.removeAll { $0.address == address }
  }
}

private let window: Range<UInt64> = (1 << 36)..<(1 << 37)

@Test func placementChoosesExecutableFromRemainingAlignedGap() throws {
  let page = hostedPageSize
  var random = SystemRandomNumberGenerator()
  let low = window.lowerBound
  let occupied = [low..<(low + page), (low + 4 * page)..<window.upperBound]
  let base = try HostedImagePlacement.choose(
    window: window, occupied: occupied, span: 2 * page, alignment: 2 * page, using: &random)
  #expect(base == low + 2 * page)
  #expect(throws: HostedImageError.noPlacement) {
    try HostedImagePlacement.choose(
      window: window, occupied: occupied, span: 4 * page, alignment: page, using: &random)
  }
}

@Test func loaderSharesExecutableAndSealsRelroButKeepsPrivateDataCopy() throws {
  #expect(throws: Failure.untrusted) {
    try HostedVerifiedImage.admit(elf(train: 1), requiresEntry: true) { _, _ in
      throw Failure.untrusted
    }
  }
  let image = try HostedVerifiedImage.admit(elf(train: 1), requiresEntry: true) { _, _ in }
  let newTrain = try HostedVerifiedImage.admit(elf(train: 2), requiresEntry: true) { _, _ in }
  let cache = HostedImageCache()
  func load(_ verified: HostedVerifiedImage, _ task: Task) throws -> HostedLoadedImage {
    let space = try HostedAddressSpace(window: window, task: task)
    let loader = HostedImageLoader(space: space, cache: cache)
    return try loader.load(verified, resolve: { _, _, _, _ in throw Failure.unexpectedRecord }) {
      code, _, _, _ in (code, Data(), [:])
    }
  }
  let one = Task(), two = Task(), third = Task()
  let first = try load(image, one)
  _ = try load(image, two)
  _ = try load(newTrain, third)
  #expect(first.entry == first.range.lowerBound + hostedPageSize)
  #expect(one.mapped.count == 3)
  #expect(one.mapped[0].entry === two.mapped[0].entry)
  #expect(one.mapped[0].entry !== third.mapped[0].entry)
  #expect(one.mapped[0].entry.protection == [.read, .execute])
  #expect(one.mapped[1].entry.protection == .read)
  #expect(one.mapped[2].copy)
  let executable = try one.mapped[0].entry.mapLocally(protection: [.read, .execute])
  #if arch(arm64)
  let function = unsafeBitCast(UInt(executable.address), to: (@convention(c) () -> UInt32).self)
  #expect(withExtendedLifetime(executable) { function() } == 42)
  #endif
  #if canImport(Darwin)
  #expect(mach_vm_protect(
    mach_task_self_, executable.address, executable.size, 0, VM_PROT_READ | VM_PROT_WRITE)
    == KERN_PROTECTION_FAILURE)
  #else
  withExtendedLifetime(executable) {}
  #endif
}

@Test func failedImageMapRollsBackTheInstalledPrefix() throws {
  let image = try HostedVerifiedImage.admit(elf(train: 1), requiresEntry: true) { _, _ in }
  let task = Task()
  task.failAt = 1
  let space = try HostedAddressSpace(window: window, task: task)
  let loader = HostedImageLoader(space: space, cache: HostedImageCache())
  #expect(throws: Failure.map) {
    try loader.load(image, resolve: { _, _, _, _ in throw Failure.unexpectedRecord }) {
      code, _, _, _ in (code, Data(), [:])
    }
  }
  #expect(space.occupiedRanges.isEmpty)
  #expect(task.mapped.isEmpty)
}

@Test func rejectsInvalidTrapMetadataAndUnenrolledVeneerClaims() throws {
  let page = UInt32(hostedPageSize)
  for sites in [[page, page], [page + 4, page], [page + 2], [page + 12], [page * 2]] {
    #expect(throws: HostedImageError.invalidImage) {
      try HostedVerifiedImage.admit(elf(train: 1, trapSites: sites), requiresEntry: true) { _, _ in }
    }
  }
  let image = try HostedVerifiedImage.admit(
    elf(train: 1, trapSites: [page]), requiresEntry: true
  ) { _, _ in }
  let task = Task()
  let space = try HostedAddressSpace(window: window, task: task)
  let loader = HostedImageLoader(space: space, cache: HostedImageCache())
  #expect(throws: HostedImageError.invalidTrapRewrite) {
    try loader.load(image, resolve: { _, _, _, _ in throw Failure.unexpectedRecord }) {
      code, rva, base, veneersAt in
      (code, Data(count: 4), [veneersAt: base + rva + 8])
    }
  }
  #expect(task.mapped.isEmpty)
}

@Test func placesDependenciesBeforeBindingAndSharesTheirSealedCodeAcrossTasks() throws {
  let page = hostedPageSize
  let app = try HostedVerifiedImage.admit(
    elf(train: 1, importsDependency: true), requiresEntry: true
  ) { _, _ in }
  let library = try HostedVerifiedImage.admit(
    elf(train: 1, hasEntry: false), requiresEntry: false
  ) { _, _ in }
  let cache = HostedImageCache()
  func load(_ task: Task) throws -> [HostedLoadedImage] {
    let space = try HostedAddressSpace(window: window, task: task)
    let loader = HostedImageLoader(space: space, cache: cache)
    let loaded = try loader.loadGroup([app, library], resolve: { index, bases, kind, _, count in
      #expect(index == 0)
      #expect(kind == .imports)
      #expect(count == 1)
      #expect(task.mapped.isEmpty)
      let destination = bases[1] + page
      return [HostedRelocation(rva: 2 * page + 8,
        bytes: withUnsafeBytes(of: destination.littleEndian) { Data($0) })]
    }, rewrite: { _, code, _, _, _ in (code, Data(), [:]) })
    #expect(!loaded[0].range.overlaps(loaded[1].range))
    #expect(loaded[1].entry == nil)
    let relroAddress = loaded[0].range.lowerBound + 2 * page
    let relro = try #require(task.mapped.first { $0.address == relroAddress })
    #expect(relro.protection == .read)
    let mapping = try relro.entry.mapLocally(protection: .read)
    let pointer = try #require(UnsafeRawPointer(bitPattern: UInt(mapping.address)))
    #expect(pointer.load(fromByteOffset: 8, as: UInt64.self) == loaded[1].range.lowerBound + page)
    return loaded
  }
  let rejected = Task()
  rejected.failAt = 3
  #expect(throws: Failure.map) { try load(rejected) }
  #expect(rejected.mapped.isEmpty)
  let one = Task(), two = Task()
  let a = try load(one)
  let b = try load(two)
  let firstCode = try #require(one.mapped.first { $0.address == a[1].range.lowerBound + page })
  let secondCode = try #require(two.mapped.first { $0.address == b[1].range.lowerBound + page })
  #expect(firstCode.protection == [.read, .execute])
  #expect(firstCode.entry === secondCode.entry)
}
@Test func dispatch64FieldReachesResolverAndIsSealedReadOnly() throws {
  let page = hostedPageSize
  let image = try HostedVerifiedImage.admit(
    elf(train: 1, dispatchField: true), requiresEntry: true
  ) { _, _ in }
  let task = Task()
  let space = try HostedAddressSpace(window: window, task: task)
  let loader = HostedImageLoader(space: space, cache: HostedImageCache())
  var kinds: [LoaderTableKind] = []
  let loaded = try loader.load(image, resolve: { kind, table, count, base in
    kinds.append(kind)
    #expect(count == 1)
    let selected = base + page
    switch kind {
    case .dispatch:
      #expect(table.count == 24)
      return [HostedRelocation(rva: 2 * page + 8,
        bytes: withUnsafeBytes(of: selected.littleEndian) { Data($0) })]
    case .dispatchFields:
      #expect(table.count == 16)
      return [HostedRelocation(rva: 2 * page + 16,
        bytes: withUnsafeBytes(of: selected.littleEndian) { Data($0) })]
    default: throw Failure.unexpectedRecord
    }
  }, rewrite: { code, _, _, _ in (code, Data(), [:]) })
  #expect(kinds == [.dispatch, .dispatchFields])
  let relroAddress = loaded.range.lowerBound + 2 * page
  let relro = try #require(task.mapped.first { $0.address == relroAddress })
  #expect(relro.protection == .read)
  let mapping = try relro.entry.mapLocally(protection: .read)
  let pointer = try #require(UnsafeRawPointer(bitPattern: UInt(mapping.address)))
  let selected = loaded.range.lowerBound + page
  #expect(pointer.load(fromByteOffset: 8, as: UInt64.self) == selected)
  #expect(pointer.load(fromByteOffset: 16, as: UInt64.self) == selected)
}

@Test func initializersValidateAtAdmissionAndSurfaceAtFinalAddressesInCanonicalOrder() throws {
  let page = UInt64(hostedPageSize)
  let image = try HostedVerifiedImage.admit(
    elf(train: 1, initializers: .ordered), requiresEntry: true
  ) { _, _ in }
  #expect(image.initializers.count == 2)
  #expect(image.initializers[0].priority == 3)
  #expect(image.initializers[0].functionIndex == 5)
  #expect(image.initializers[0].typeTag == 0xd441_5060)
  #expect(image.initializers[1].priority == 4)
  #expect(image.initializers[1].functionIndex == 9)
  let task = Task()
  let space = try HostedAddressSpace(window: window, task: task)
  let loader = HostedImageLoader(space: space, cache: HostedImageCache())
  let loaded = try loader.load(image, resolve: { _, _, _, _ in throw Failure.unexpectedRecord }) {
    code, _, _, _ in (code, Data(), [:])
  }
  #expect(loaded.initializers.count == 2)
  let base = loaded.range.lowerBound
  #expect(loaded.initializers[0].address == base + page + 0x10)
  #expect(loaded.initializers[0].typeTag == 0xd441_5060)
  #expect(loaded.initializers[1].address == base + page + 0x20)
  #expect(loaded.initializers[1].typeTag == 0xd8d1_d4c7)
  // Every address names a tagged entry inside the image's executable
  // segment, never outside the load.
  for initializer in loaded.initializers {
    #expect(initializer.address >= base + page)
    #expect(initializer.address < base + page + 0x40)
  }
}

@Test func malformedInitializerTablesRefuseAdmission() throws {
  for fixture in [InitializerFixture.wrongOrder, .tagMismatch, .unaligned, .missingPad] {
    #expect(throws: HostedImageError.invalidImage) {
      try HostedVerifiedImage.admit(elf(train: 1, initializers: fixture), requiresEntry: true) {
        _, _ in
      }
    }
  }
}

@Test func imageWithoutInitializerTableAdmitsWithNoInitializers() throws {
  let image = try HostedVerifiedImage.admit(elf(train: 1), requiresEntry: true) { _, _ in }
  #expect(image.initializers.isEmpty)
  let task = Task()
  let space = try HostedAddressSpace(window: window, task: task)
  let loader = HostedImageLoader(space: space, cache: HostedImageCache())
  let loaded = try loader.load(image, resolve: { _, _, _, _ in throw Failure.unexpectedRecord }) {
    code, _, _, _ in (code, Data(), [:])
  }
  #expect(loaded.initializers.isEmpty)
}

@Test func groupInitializersConcatenateInDependencyOrder() throws {
  let first = try HostedVerifiedImage.admit(
    elf(train: 1, initializers: .ordered), requiresEntry: true
  ) { _, _ in }
  let second = try HostedVerifiedImage.admit(
    elf(train: 2, hasEntry: false, initializers: .ordered), requiresEntry: false
  ) { _, _ in }
  let task = Task()
  let space = try HostedAddressSpace(window: window, task: task)
  let loader = HostedImageLoader(space: space, cache: HostedImageCache())
  let loaded = try loader.loadGroup(
    [second, first],
    resolve: { _, _, _, _, _ in throw Failure.unexpectedRecord },
    rewrite: { _, code, _, _, _ in (code, Data(), [:]) })
  // Input order is the resolver's dependency order, so the concatenation of
  // each image's canonical sequence is the group invocation sequence.
  let sequence = loaded.flatMap { $0.initializers }
  #expect(sequence.count == 4)
  for (index, initializer) in sequence.enumerated() {
    let image = loaded[index / 2]
    #expect(initializer.address >= image.range.lowerBound)
    #expect(initializer.address < image.range.upperBound)
  }
  #expect(sequence[0].address != sequence[2].address)
}

