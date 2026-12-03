import FuzzCore
import TarwinBoot
import TarwinUpdate

// Surface 5: the slots' system volumes and the boot sets on the EFI system
// partition, on media the harness owns. A write is durable only once a flush
// completed; when power is cut, any subset of the unflushed writes may have
// reached the medium.

extension UpdateFuzz {
  final class Power {
    var operations = 0
    var mutations = 0
    /// The write or flush at which power goes.
    var cutAt = Int.max
    /// The one operation, of any kind, that fails.
    var failAt = Int.max
    /// More operations than any sound walk of these media needs.
    var budget = 200_000
    var cut = false
    var exhausted = false

    /// Count one media operation; false when it does not happen.
    func step(mutating: Bool) -> Bool {
      operations += 1
      if mutating {
        mutations += 1
        if mutations == cutAt { cut = true }
      }
      if operations > budget { exhausted = true }
      return !cut && !exhausted && operations != failAt
    }
  }

  final class Media: SectorMedia, EspMedia {
    let blockBytes: Int
    let blocks: UInt64
    let power: Power
    var durable: [UInt8]
    var pending: [(block: UInt64, bytes: [UInt8])] = []
    var writes = 0
    var misused = false

    init(_ image: [UInt8], blockBytes: Int = 4096, power: Power) {
      durable = image
      self.blockBytes = blockBytes
      blocks = UInt64(image.count / blockBytes)
      self.power = power
    }

    func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
      guard into.count == blockBytes, block < blocks else {
        misused = true
        return false
      }
      guard power.step(mutating: false) else { return false }
      if let held = pending.last(where: { $0.block == block }) {
        into.copyBytes(from: held.bytes)
      } else {
        let at = Int(block) * blockBytes
        durable.withUnsafeBytes {
          into.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[at..<(at + blockBytes)]))
        }
      }
      return true
    }

    func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
      writes += 1
      guard from.count == blockBytes, block < blocks else {
        misused = true
        return false
      }
      guard power.step(mutating: true) else { return false }
      pending.append((block, Array(from)))
      return true
    }

    func flush() -> Bool {
      guard power.step(mutating: true) else { return false }
      settle(keeping: .max)
      return true
    }

    /// Power is gone: the unflushed writes `keeping` selects reached the
    /// medium, the others did not.
    func settle(keeping: UInt64) {
      for (index, write) in pending.enumerated() where keeping >> UInt64(index % 64) & 1 == 1 {
        let at = Int(write.block) * blockBytes
        durable.replaceSubrange(at..<(at + blockBytes), with: write.bytes)
      }
      pending = []
    }
  }

  // MARK: TRFS anchors, as the harness reads the format

  static let anchorFields: [(at: Int, width: Int)] = [
    (0, 8), (8, 8), (16, 8), (24, 8), (32, 8), (40, 8), (72, 8), (2048, 1), (4056, 8), (4064, 8),
  ]

  static func anchor(generation: UInt64, tail: UInt64, blocks: UInt64, head: UInt64, root: [UInt8]) -> [UInt8] {
    var page = [UInt8](repeating: 0, count: 4096)
    put(&page, 0x0001_0000_5346_5254, at: 0, width: 8)
    put(&page, generation, at: 8, width: 8)
    put(&page, tail, at: 16, width: 8)
    put(&page, blocks, at: 24, width: 8)
    put(&page, head, at: 32, width: 8)
    page.replaceSubrange(40..<72, with: root)
    page.replaceSubrange(4064..<4096, with: sha256(Array(page[0..<4064])))
    return page
  }

  struct Published: Equatable {
    var generation: UInt64
    var tail: UInt64
    var head: UInt64
    var root: [UInt8]
  }

  /// The anchors of `image` whose own hash holds.
  static func hashedAnchors(_ image: [UInt8]) -> [Published] {
    var out: [Published] = []
    for slot in 0..<2 {
      let page = Array(image[(slot * 4096)..<(slot * 4096 + 4096)])
      guard !zero(page, 0..<4096), sha256(Array(page[0..<4064])) == Array(page[4064..<4096])
      else { continue }
      out.append(
        Published(
          generation: little(page, 8, 8), tail: little(page, 16, 8), head: little(page, 32, 8),
          root: Array(page[40..<72])))
    }
    return out
  }

  static let systemBlocks: UInt64 = 8

  /// A volume holding the fixture's base snapshot, with the delta's sectors
  /// already lying beyond its tail when `ahead`.
  static func volume(_ fixture: Fixture, generation: UInt64, ahead: Bool) -> [UInt8] {
    var image = [UInt8](repeating: 0, count: Int(systemBlocks) * 4096)
    let page = anchor(
      generation: generation, tail: 4, blocks: systemBlocks, head: 3, root: fixture.baseRoot)
    let slot = Int(generation & 1) * 4096
    image.replaceSubrange(slot..<(slot + 4096), with: page)
    image.replaceSubrange(8192..<12288, with: fixture.baseSectors[0])
    image.replaceSubrange(12288..<16384, with: fixture.baseSectors[1])
    if ahead {
      for (index, sector) in fixture.sectors.enumerated() {
        image.replaceSubrange((4 + index) * 4096..<(5 + index) * 4096, with: sector)
      }
    }
    return image
  }

  static let baseVolumes: [[UInt8]] = [1, 2].map { volume(full, generation: $0, ahead: false) }
  static let targetAnchors: [[UInt8]] = [3, 4].map {
    anchor(generation: $0, tail: full.targetTail, blocks: systemBlocks, head: 5, root: full.targetRoot)
  }
  // MARK: The EFI system partition, as the harness builds and reads it

  typealias BootSet = (archive: [UInt8], signature: [UInt8])

  static let oldBootSet: BootSet = (
    (0..<300).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) },
    (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 0x90) }
  )
  static let newBootSet: BootSet = (full.bootSet, full.bootSignature)
  static let keptFile: [UInt8] = (0..<700).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) }

  // A FAT16 volume of one-sector clusters: the fewest sectors the format
  // allows.
  static let espReserved = 1
  static let espTableSectors = 17
  static let espRootEntries = 512
  static let espClusters = 4096
  static let espDataStart = espReserved + 2 * espTableSectors + espRootEntries * 32 / 512
  static let espSectors = espDataStart + espClusters
  static let espScratchBytes = 2 * 512 + 8192

  static func espName(_ slot: UInt8, signature: Bool) -> [UInt8] {
    Array("BOOT-\(slot == 0 ? "A" : "B")  \(signature ? "SIG" : "TIR")".utf8)
  }

  /// A volume holding `\EFI\TARWIN` with the slots' boot sets and one file
  /// that is nobody's to change.
  static func espImage(a: BootSet?, b: BootSet?) -> [UInt8] {
    var image = [UInt8](repeating: 0, count: espSectors * 512)
    image[0] = 0xeb
    image[1] = 0x3c
    image[2] = 0x90
    image.replaceSubrange(3..<11, with: Array("TARWINFZ".utf8))
    put(&image, 512, at: 11, width: 2)
    image[13] = 1
    put(&image, UInt64(espReserved), at: 14, width: 2)
    image[16] = 2
    put(&image, UInt64(espRootEntries), at: 17, width: 2)
    put(&image, UInt64(espSectors), at: 19, width: 2)
    image[21] = 0xf8
    put(&image, UInt64(espTableSectors), at: 22, width: 2)
    image[510] = 0x55
    image[511] = 0xaa
    var table: [UInt16] = [0xfff8, 0xffff]
    func place(_ bytes: [UInt8]) -> UInt16 {
      let first = table.count
      let count = max(1, (bytes.count + 511) / 512)
      for index in 0..<count {
        table.append(index + 1 == count ? 0xffff : UInt16(first + index + 1))
      }
      let at = (espDataStart + first - 2) * 512
      image.replaceSubrange(at..<(at + bytes.count), with: bytes)
      return UInt16(first)
    }
    func entry(_ name: String, directory: Bool, cluster: UInt16, size: Int) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: 32)
      out.replaceSubrange(0..<11, with: Array(name.utf8))
      out[11] = directory ? 0x10 : 0x20
      put(&out, UInt64(cluster), at: 26, width: 2)
      put(&out, UInt64(size), at: 28, width: 4)
      return out
    }
    let efi: UInt16 = 2
    let tarwin: UInt16 = 3
    table += [0xffff, 0xffff]
    let kept = place(keptFile)
    var folder =
      entry(".          ", directory: true, cluster: tarwin, size: 0)
      + entry("..         ", directory: true, cluster: efi, size: 0)
    for (slot, set) in [(UInt8(0), a), (UInt8(1), b)] {
      guard let set else { continue }
      for (bytes, signature) in [(set.archive, false), (set.signature, true)] {
        let name = String(decoding: espName(slot, signature: signature), as: UTF8.self)
        folder += entry(name, directory: false, cluster: place(bytes), size: bytes.count)
      }
    }
    let root =
      entry("EFI        ", directory: true, cluster: efi, size: 0)
      + entry("KEEP    BIN", directory: false, cluster: kept, size: keptFile.count)
    let parent =
      entry(".          ", directory: true, cluster: efi, size: 0)
      + entry("..         ", directory: true, cluster: 0, size: 0)
      + entry("TARWIN     ", directory: true, cluster: tarwin, size: 0)
    let rootAt = (espReserved + 2 * espTableSectors) * 512
    image.replaceSubrange(rootAt..<(rootAt + root.count), with: root)
    image.replaceSubrange(espDataStart * 512..<(espDataStart * 512 + parent.count), with: parent)
    let folderAt = (espDataStart + 1) * 512
    image.replaceSubrange(folderAt..<(folderAt + folder.count), with: folder)
    for copy in 0..<2 {
      let at = (espReserved + copy * espTableSectors) * 512
      for (index, value) in table.enumerated() {
        put(&image, UInt64(value), at: at + 2 * index, width: 2)
      }
    }
    return image
  }

  static let espOld = espImage(a: oldBootSet, b: oldBootSet)
  static let espNew = espImage(a: oldBootSet, b: newBootSet)

  /// A FAT16 volume as the harness reads one: the geometry its boot sector
  /// states, the first table, names matched byte for byte.
  struct EspReader {
    let image: [UInt8]
    var unit = 0
    var tableAt = 0
    var rootAt = 0
    var rootEntries = 0
    var dataAt = 0
    var clusters = 0

    init?(_ image: [UInt8]) {
      self.image = image
      guard image.count >= 512, little(image, 11, 2) == 512 else { return nil }
      let perCluster = Int(image[13])
      let reserved = Int(little(image, 14, 2))
      let copies = Int(image[16])
      let table = Int(little(image, 22, 2))
      rootEntries = Int(little(image, 17, 2))
      let total = Int(little(image, 19, 2) != 0 ? little(image, 19, 2) : little(image, 32, 4))
      guard perCluster != 0, reserved != 0, copies != 0, table != 0, rootEntries != 0 else {
        return nil
      }
      unit = perCluster * 512
      tableAt = reserved * 512
      rootAt = (reserved + copies * table) * 512
      dataAt = rootAt + (rootEntries * 32 + 511) / 512 * 512
      guard total * 512 > dataAt, total * 512 <= image.count else { return nil }
      clusters = (total * 512 - dataAt) / unit
    }

    func isData(_ cluster: Int) -> Bool { cluster >= 2 && cluster - 2 < clusters }

    func link(_ cluster: Int) -> Int? {
      let at = tableAt + 2 * cluster
      guard at + 2 <= image.count else { return nil }
      return Int(little(image, at, 2))
    }

    /// The bytes of a chain of `count` clusters that ends there.
    func chain(_ first: Int, clusters count: Int) -> [UInt8]? {
      var out: [UInt8] = []
      var cluster = first
      for _ in 0..<count {
        guard isData(cluster), let next = link(cluster) else { return nil }
        let at = dataAt + (cluster - 2) * unit
        guard at + unit <= image.count else { return nil }
        out += image[at..<(at + unit)]
        cluster = next
      }
      return cluster >= 0xfff8 ? out : nil
    }

    /// A directory's entries as far as its chain holds: a name is looked up
    /// from the front, so what lies before a damaged link is still there.
    func directory(_ cluster: Int?) -> [UInt8]? {
      guard let cluster else {
        return rootAt + rootEntries * 32 <= image.count
          ? Array(image[rootAt..<(rootAt + rootEntries * 32)]) : nil
      }
      var out: [UInt8] = []
      var at = cluster
      var visited = 0
      while isData(at), visited < 4096 {
        let start = dataAt + (at - 2) * unit
        guard start + unit <= image.count else { break }
        out += image[start..<(start + unit)]
        visited += 1
        guard let next = link(at), next < 0xfff8 else { break }
        at = next
      }
      return out.isEmpty ? nil : out
    }

    func find(_ name: [UInt8], in entries: [UInt8]) -> (attributes: UInt8, cluster: Int, size: Int)? {
      var at = 0
      while at + 32 <= entries.count, entries[at] != 0 {
        if entries[at] != 0xe5, entries[at + 11] & 0x08 == 0, Array(entries[at..<(at + 11)]) == name {
          return (
            entries[at + 11], Int(little(entries, at + 26, 2)), Int(little(entries, at + 28, 4))
          )
        }
        at += 32
      }
      return nil
    }

    func folder() -> [UInt8]? {
      guard let root = directory(nil), let efi = find(Array("EFI        ".utf8), in: root),
        efi.attributes & 0x10 != 0, let inside = directory(efi.cluster),
        let tarwin = find(Array("TARWIN     ".utf8), in: inside), tarwin.attributes & 0x10 != 0
      else { return nil }
      return directory(tarwin.cluster)
    }

    func file(_ name: [UInt8], in entries: [UInt8]?) -> [UInt8]? {
      guard let entries, let found = find(name, in: entries), found.attributes & 0x10 == 0,
        found.size != 0, let bytes = chain(found.cluster, clusters: (found.size + unit - 1) / unit)
      else { return nil }
      return Array(bytes[0..<found.size])
    }

    func object(_ slot: UInt8, signature: Bool) -> [UInt8]? {
      file(UpdateFuzz.espName(slot, signature: signature), in: folder())
    }

    var kept: [UInt8]? { file(Array("KEEP    BIN".utf8), in: directory(nil)) }
  }

  /// What the package reads back for `slot`, or nil.
  static func served(_ media: Media, slot: BootSlot, scratchBytes: Int = espScratchBytes) -> BootSet? {
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
    defer { scratch.deallocate() }
    guard var store = EspBootSets(media: media, scratch: scratch) else { return nil }
    var out: BootSet?
    let taken = store.read(slot: slot) {
      out = (Array($0.archive), Array($0.signature))
      return true
    }
    return taken ? out : nil
  }

  static func same(_ left: BootSet?, _ right: BootSet?) -> Bool {
    left?.archive == right?.archive && left?.signature == right?.signature
  }

  static func volumeCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    bytes.u8() & 1 == 0 ? tamperedVolumeCase(&bytes) : interruptedInstallCase(&bytes)
  }

  static func tamperedVolumeCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let fixture = full
    var image = volume(fixture, generation: 1, ahead: true)
    var plain = true
    for slot in 0..<2 {
      let mode = bytes.u8()
      let generation = UInt64(mode >> 4 & 7) * 2 + UInt64(slot)
      var page: [UInt8]
      switch mode & 3 {
      case 0:
        page = [UInt8](repeating: 0, count: 4096)
      default:
        page =
          mode & 4 != 0
          ? anchor(generation: generation, tail: 6, blocks: systemBlocks, head: 5, root: fixture.targetRoot)
          : anchor(generation: generation, tail: 4, blocks: systemBlocks, head: 3, root: fixture.baseRoot)
        if generation == 0 { plain = false }
        if mode & 3 >= 2 {
          plain = false
          let field = anchorFields[Int(bytes.u8()) % anchorFields.count]
          put(&page, word(&bytes), at: field.at, width: field.width)
          if mode & 3 == 2 {
            page.replaceSubrange(4064..<4096, with: sha256(Array(page[0..<4064])))
          }
        }
      }
      image.replaceSubrange((slot * 4096)..<(slot * 4096 + 4096), with: page)
    }
    let flip = bytes.u8()
    if flip & 3 != 0 {
      plain = false
      image[(flip & 1 != 0 ? 3 : 5) * 4096 + Int(flip >> 2)] ^= 0x20
    }
    // The EFI system partition with bytes changed where its structure is.
    var esp = espNew
    var espPlain = true
    for _ in 0..<2 {
      let region = bytes.u8()
      let aim = Int(word(&bytes) % 512)
      let change = bytes.u8()
      guard change != 0 else { continue }
      espPlain = false
      let sectors = [
        0, espReserved, espReserved + espTableSectors, espReserved + 2 * espTableSectors,
        espDataStart, espDataStart + 1, espDataStart + 2 + Int(region >> 3),
      ]
      esp[sectors[Int(region & 7) % sectors.count] * 512 + aim] ^= change
    }

    let hashed = hashedAnchors(image)
    let newest = hashed.max { $0.generation < $1.generation }
    let oldest = hashed.min { $0.generation < $1.generation }
    let power = Power()
    let media = Media(image, power: power)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { scratch.deallocate() }
    var result: FuzzEvaluation
    let state = systemVolumeState(media, scratch: scratch)
    if let state {
      result = FuzzEvaluation(outcome: "volume:mounted")
      let found = Published(
        generation: state.generation, tail: state.tail, head: state.head,
        root: UpdateFuzz.bytes(state.root))
      result.require(hashed.contains(found), "volume-state-unhashed")
      let empty = found.head == 0 && found.root == zeroRoot
      result.require(
        found.tail >= 2 && found.tail <= systemBlocks
          && (empty || (found.head >= 2 && found.head < found.tail)), "volume-state-outside-media")
      if !empty, found.head < systemBlocks {
        let at = Int(found.head) * 4096
        result.require(
          sha256(Array(image[at..<(at + 4096)])) == found.root, "volume-head-unauthenticated")
      }
      result.require(found.generation == newest?.generation, "volume-older-snapshot-selected")
    } else {
      result = FuzzEvaluation(outcome: "volume:refused")
      result.edge("volume:refused:anchors\(hashed.count)")
      if plain, let newest, let oldest {
        result.require(newest.tail < oldest.tail, "sound-volume-refused")
      }
    }
    result.require(!media.misused, "volume-buffer-misused")

    // An installation starts only on the snapshot the delta was built on.
    let extent = UpdateFuzz.extent(fixture.delta).value
    if var volumes = TrfsSlotVolumes(a: media, b: media, scratch: scratch) {
      let start = volumes.begin(slot: .b, extent: extent)
      result.edge("volume:begin:\(start)")
      switch start {
      case .append:
        result.require(
          state != nil && newest?.root == fixture.baseRoot && newest?.tail == 4,
          "append-onto-wrong-base")
      case .present:
        result.require(
          state != nil && newest?.root == fixture.targetRoot && newest?.tail == 6
            && newest?.head == 5, "present-without-target")
      case .unavailable: break
      }
    }
    let odd = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4095])
    result.require(
      TrfsSlotVolumes(a: media, b: media, scratch: odd) == nil
        && systemVolumeState(media, scratch: odd) == nil, "volume-scratch-accepted")
    result.require(!media.misused, "volume-buffer-misused")

    // The partition is read as its own structure says, inside the media and
    // in bounded work, whatever that structure was changed to.
    let reader = EspReader(esp)
    let reading = Media(esp, blockBytes: 512, power: Power())
    let read = served(reading, slot: .b)
    result.edge("esp:served:\(read != nil):\(espPlain)")
    if let read {
      let archive = reader?.object(1, signature: false)
      let signature = reader?.object(1, signature: true)
      result.require(
        read.archive == archive && read.signature == signature, "boot-set-read-differs")
    }
    if espPlain { result.require(same(read, newBootSet), "sound-boot-set-unreadable") }
    // A boot set larger than the room it is read into is not read.
    let cramped = served(reading, slot: .b, scratchBytes: 3 * 512)
    result.require(cramped == nil, "volume-buffer-misused")

    // A replacement that reports success left the set where a reader finds it.
    let writing = Media(esp, blockBytes: 512, power: Power())
    let espScratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: espScratchBytes, alignment: 16)
    defer { espScratch.deallocate() }
    if var store = EspBootSets(media: writing, scratch: espScratch) {
      let stored = buffer(oldBootSet.archive) { archive in
        buffer(oldBootSet.signature) { signature in
          store.write(BootSetObjects(archive: archive, signature: signature), slot: .b)
        }
      }
      writing.settle(keeping: .max)
      result.edge("esp:written:\(stored):\(espPlain)")
      let after = EspReader(writing.durable)
      if stored {
        result.require(
          after?.object(1, signature: false) == oldBootSet.archive
            && after?.object(1, signature: true) == oldBootSet.signature,
          "boot-set-write-unreadable")
      }
      if espPlain {
        result.require(stored, "sound-install-refused")
        result.require(
          after?.kept == keptFile && after?.object(0, signature: false) == oldBootSet.archive
            && after?.object(0, signature: true) == oldBootSet.signature,
          "bystander-file-changed")
      }
    } else {
      result.edge("esp:refused")
      result.require(!espPlain, "sound-boot-set-unreadable")
    }
    result.require(!reading.misused && !writing.misused, "volume-buffer-misused")
    result.require(
      !reading.power.exhausted && !writing.power.exhausted, "volume-walk-unbounded")
    return result
  }

  static func interruptedInstallCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let fixture = full
    let shape = bytes.u8()
    let cut = Int(bytes.u8() % 64)
    let fail = Int(bytes.u8())
    let keeping = bytes.u64()
    let run = running(shape & 0x40, start: 1, count: 3)
    let target: UInt8 = run.slot ^ 1
    let m = fixture.manifest(flags: 1, window: window(start: 1, count: 3), slot: target)
    let authority = Authority(
      signed: m, signature: signature, bootSet: fixture.bootSet,
      bootSignature: fixture.bootSignature, claims: BootSetClaims(
        securityVersion: fixture.securityVersion, systemRoot: digest(fixture.targetRoot),
        slot: system0(target)),
      floor: 0)
    let state = SlotState(tries: 3, confirmed: true)
    let slots = Slots(
      stored: ProtectedSlotConfiguration(active: run.slot, a: state, b: state), readable: true,
      mode: 0)
    var result = FuzzEvaluation(outcome: "crash:pending")
    guard let system = runningSystem(run) else { return result }
    let base = baseVolumes[Int(shape & 1)]
    let systemScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    let bootScratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: espScratchBytes, alignment: 16)
    defer {
      systemScratch.deallocate()
      bootScratch.deallocate()
    }

    func attempt(_ images: [[UInt8]], power: Power) -> (TrainInstallResult?, [Media]) {
      let media = [
        Media(images[0], power: power), Media(images[1], power: power),
        Media(images[2], blockBytes: 512, power: power),
      ]
      guard var volumes = TrfsSlotVolumes(a: media[0], b: media[1], scratch: systemScratch),
        var partitions = EspBootSets(media: media[2], scratch: bootScratch)
      else { return (nil, media) }
      var store = slots
      let outcome = buffer(m) { manifest in
        buffer(signature) { sign in
          buffer(fixture.bootSet) { boot in
            buffer(fixture.bootSignature) { bootSign in
              buffer(fixture.delta) { stream in
                installTrain(
                  manifest: manifest, signature: sign,
                  bootSet: BootSetObjects(archive: boot, signature: bootSign), delta: stream,
                  running: system, authority: authority, drivers: Drivers(drivers: []),
                  snapshots: &volumes, bootSets: &partitions, slots: &store)
              }
            }
          }
        }
      }
      return (outcome, media)
    }

    let power = Power()
    if cut != 0 { power.cutAt = cut }
    if fail != 0 { power.failAt = fail }
    let (first, media) = attempt([base, base, espOld], power: power)
    let disturbed = power.cut || power.operations >= power.failAt
    // Whatever happened, power is lost afterwards.
    for medium in media { medium.settle(keeping: keeping) }
    let running = Int(run.slot)
    let other = Int(target)
    result = FuzzEvaluation(outcome: disturbed ? "crash:interrupted" : "crash:undisturbed")
    let esp = EspReader(media[2].durable)
    result.require(
      media[running].writes == 0 && media[running].durable == base
        && esp?.object(run.slot, signature: false) == oldBootSet.archive
        && esp?.object(run.slot, signature: true) == oldBootSet.signature,
      "running-slot-media-written")
    result.require(esp?.kept == keptFile, "bystander-file-changed")
    result.require(!media.contains { $0.misused }, "volume-buffer-misused")
    result.require(!power.exhausted, "volume-walk-unbounded")

    let volume = media[other].durable
    let published = hashedAnchors(volume).max { $0.generation < $1.generation }
    let old = published?.root == fixture.baseRoot && published?.tail == 4 && published?.head == 3
    let new = published?.root == fixture.targetRoot && published?.tail == 6 && published?.head == 5
    result.require(old || new, "volume-neither-old-nor-new")
    result.require(
      Array(volume[8192..<16384]) == Array(base[8192..<16384]), "volume-neither-old-nor-new")
    if new {
      result.require(Array(volume[16384..<24576]) == fixture.sectors[0] + fixture.sectors[1], "published-snapshot-incomplete")
    }
    // The slot's set is the old one, the new one or not there: never one
    // train's archive beside another's signature, never other bytes.
    func which(_ bytes: [UInt8]?, _ old: [UInt8], _ new: [UInt8]) -> Int {
      bytes == nil ? 0 : bytes == old ? 1 : bytes == new ? 2 : 3
    }
    let archive = which(
      esp?.object(target, signature: false), oldBootSet.archive, newBootSet.archive)
    let detached = which(
      esp?.object(target, signature: true), oldBootSet.signature, newBootSet.signature)
    result.edge("crash:volume:\(new):set:\(archive):\(detached)")
    result.require(
      archive != 3 && detached != 3 && (archive == 0 || detached == 0 || archive == detached),
      "boot-set-partition-mixed")
    let partitionNew = archive == 2 && detached == 2
    let armedNow = slots.stored.active == target
    if armedNow {
      result.require(new && partitionNew, "armed-before-durable")
    }
    switch first {
    case .installed(let slot, _):
      result.edge("crash:installed")
      result.require(armedNow && slot.rawValue == target, "installed-unarmed")
    case .refused(let refusal):
      result.edge("crash:refused:\(refusal)")
      result.require(disturbed, "sound-install-refused")
    case nil:
      // A store that could not read its volume was not made.
      result.edge("crash:no-store")
      result.require(disturbed, "sound-install-refused")
    }
    // An interruption anywhere costs nothing but a retry.
    if !armedNow {
      let (second, again) = attempt(media.map { $0.durable }, power: Power())
      var done = false
      if case .installed(let slot, _) = second { done = slot.rawValue == target }
      for medium in again { medium.settle(keeping: .max) }
      let settled = Media(again[2].durable, blockBytes: 512, power: Power())
      result.require(
        done && slots.stored.active == target
          && same(served(settled, slot: target == 0 ? .a : .b), newBootSet)
          && EspReader(again[2].durable)?.kept == keptFile,
        "interrupted-install-not-retryable")
    }
    return result
  }

  static func volumeSeeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Tampered volumes: anchor modes (with a field and a value when
    // patched), a head flip, a partition flip and where.
    for first: UInt8 in [0x00, 0x11, 0x15, 0x21] {
      for second: UInt8 in [0x00, 0x01, 0x05, 0x11, 0x15] {
        out.append([5, 0, first, second, 0, 0, 0])
      }
    }
    for field in 0..<anchorFields.count {
      out.append([5, 0, 0x00, 0x12, UInt8(field), 9, 0, 0, 0])
      out.append([5, 0, 0x00, 0x13, UInt8(field), 9, 0, 0, 0])
      out.append([5, 0, 0x12, 0x01, UInt8(field), 0xa8, 0, 0, 0])
    }
    out.append([5, 0, 0x00, 0x01, 1, 0, 0])
    out.append([5, 0, 0x00, 0x05, 2, 0, 0])
    out.append([5, 0, 0x00, 0x05, 0x41, 0, 0])
    // Then two changes to the EFI system partition: region, where, what.
    for region: UInt8 in 0...6 {
      for aim: UInt8 in [0, 2, 11, 13, 14, 16, 17, 19, 22, 26, 28, 0x20 | 11, 0x40 | 26] {
        out.append([5, 0, 0x00, 0x01, 0, region, aim, 0x01, 0, 0, 0])
        out.append([5, 0, 0x00, 0x01, 0, region, aim, 0xff, region, aim &+ 1, 0x10])
      }
    }
    out.append([5, 0, 0x00, 0x01, 0, 0, 0x41, 0xfe, 0x55, 0, 0, 0])
    out.append([5, 0, 0x00, 0x01, 0, 5, 0x40 | 90, 0x06, 0, 0, 0])
    out.append([5, 0, 0x00, 0x01, 0, 1, 12, 0x0b, 0, 0, 0])
    // The link of a directory's first cluster, whose entries still stand.
    out.append([5, 0, 0x00, 0x01, 0, 1, 4, 0x05, 0, 0, 0])
    out.append([5, 0, 0x00, 0x01, 0, 1, 6, 0x52, 0, 0, 0])
    // Interrupted installations: shape, the operation power is cut at, the
    // operation that fails, and which unflushed writes survive.
    for shape: UInt8 in [0, 1, 0x40, 0x41] { out.append([5, 1, shape, 0, 0]) }
    for operation: UInt8 in 1...56 {
      out.append([5, 1, 0, operation, 0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
      out.append([5, 1, 1, operation, 0, 0x55, 0x55, 0, 0, 0, 0, 0, 0])
      out.append([5, 1, 0x40, operation, 0])
      out.append([5, 1, 0, 0, operation, 0xaa, 0xaa, 0, 0, 0, 0, 0, 0])
    }
    return out
  }
}
