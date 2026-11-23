import FuzzCore
import TarwinBoot
import TarwinUpdate

// Surface 5: the slots' system volumes and boot-set partitions on media the
// harness owns. A write is durable only once a flush completed; when power
// is cut, any subset of the unflushed writes may have reached the medium.

extension UpdateFuzz {
  final class Power {
    var operations = 0
    var cutAt = Int.max
    var failAt = Int.max
    var cut = false

    /// Count one media operation; false when it does not happen.
    func step() -> Bool {
      operations += 1
      if operations == cutAt { cut = true }
      return !cut && operations != failAt
    }
  }

  final class Media: SectorMedia {
    let blocks: UInt64
    let power: Power
    var durable: [UInt8]
    var pending: [(block: UInt64, bytes: [UInt8])] = []
    var writes = 0
    var misused = false

    init(_ image: [UInt8], power: Power) {
      durable = image
      blocks = UInt64(image.count / 4096)
      self.power = power
    }

    func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
      guard into.count == 4096, block < blocks else {
        misused = true
        return false
      }
      guard power.step() else { return false }
      if let held = pending.last(where: { $0.block == block }) {
        into.copyBytes(from: held.bytes)
      } else {
        let at = Int(block) * 4096
        durable.withUnsafeBytes { into.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[at..<(at + 4096)])) }
      }
      return true
    }

    func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
      writes += 1
      guard from.count == 4096, block < blocks else {
        misused = true
        return false
      }
      guard power.step() else { return false }
      pending.append((block, Array(from)))
      return true
    }

    func flush() -> Bool {
      guard power.step() else { return false }
      settle(keeping: .max)
      return true
    }

    /// Power is gone: the unflushed writes `keeping` selects reached the
    /// medium, the others did not.
    func settle(keeping: UInt64) {
      for (index, write) in pending.enumerated() where keeping >> UInt64(index % 64) & 1 == 1 {
        let at = Int(write.block) * 4096
        durable.replaceSubrange(at..<(at + 4096), with: write.bytes)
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
  static let oldBootSet: [UInt8] = (0..<300).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
  static let bootBlocks = 4

  /// A partition holding `bootSet`, written by the package on sound media.
  static func partition(_ bootSet: [UInt8]) -> [UInt8] {
    let power = Power()
    let media = Media([UInt8](repeating: 0, count: bootBlocks * 4096), power: power)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 16)
    defer { scratch.deallocate() }
    guard var store = SlotBootSetPartitions(a: media, b: media, scratch: scratch),
      buffer(bootSet, { store.write($0, slot: .a) })
    else { return [UInt8](repeating: 0, count: bootBlocks * 4096) }
    return media.durable
  }

  static let oldPartition = partition(oldBootSet)
  static let newPartition = partition(full.bootSet)

  /// What a partition serves: nil for nothing.
  static func served(_ image: [UInt8], scratchBytes: Int = 8192) -> (bytes: [UInt8]?, misused: Bool) {
    let media = Media(image, power: Power())
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
    defer { scratch.deallocate() }
    guard var store = SlotBootSetPartitions(a: media, b: media, scratch: scratch) else {
      return (nil, false)
    }
    var out: [UInt8]?
    let taken = store.read(slot: .a) {
      out = Array($0)
      return true
    }
    return (taken ? out : nil, media.misused)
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
    let partitionFlip = bytes.u8()
    let partitionAim = word(&bytes)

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

    // A boot-set partition serves the boot set it was given or nothing.
    var partition = newPartition
    if partitionFlip != 0 {
      partition[Int(partitionAim % UInt64(partition.count))] ^= partitionFlip
    }
    let whole = served(partition)
    result.edge("partition:served:\(whole.bytes != nil):\(partitionFlip != 0)")
    result.require(whole.bytes == nil || whole.bytes == fixture.bootSet, "tampered-boot-set-served")
    if partitionFlip == 0 { result.require(whole.bytes != nil, "sound-install-refused") }
    // A boot set larger than the scratch is not read.
    let cramped = served(partition, scratchBytes: 4096)
    result.require(cramped.bytes == nil && !cramped.misused && !whole.misused, "volume-buffer-misused")
    return result
  }

  static func interruptedInstallCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let fixture = full
    let shape = bytes.u8()
    let cut = Int(bytes.u8() % 48)
    let fail = Int(bytes.u8() % 48)
    let keeping = bytes.u64()
    let run = running(shape & 0x40, start: 1, count: 3)
    let target: UInt8 = run.slot ^ 1
    let m = fixture.manifest(flags: 1, window: window(start: 1, count: 3))
    let authority = Authority(
      signed: m, signature: signature, bootSet: fixture.bootSet,
      claims: BootSetClaims(
        securityVersion: fixture.securityVersion, systemRoot: digest(fixture.targetRoot)),
      floor: 0)
    let state = SlotState(tries: 3, confirmed: true)
    let slots = Slots(
      stored: ProtectedSlotConfiguration(active: run.slot, a: state, b: state), readable: true,
      mode: 0)
    var result = FuzzEvaluation(outcome: "crash:pending")
    guard let system = runningSystem(run) else { return result }
    let base = baseVolumes[Int(shape & 1)]
    let systemScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    let bootScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 16)
    defer {
      systemScratch.deallocate()
      bootScratch.deallocate()
    }

    func attempt(_ images: [[UInt8]], power: Power) -> (TrainInstallResult?, [Media]) {
      let media = images.map { Media($0, power: power) }
      guard var volumes = TrfsSlotVolumes(a: media[0], b: media[1], scratch: systemScratch),
        var partitions = SlotBootSetPartitions(a: media[2], b: media[3], scratch: bootScratch)
      else { return (nil, media) }
      var store = slots
      let outcome = buffer(m) { manifest in
        buffer(signature) { sign in
          buffer(fixture.bootSet) { boot in
            buffer(fixture.delta) { stream in
              installTrain(
                manifest: manifest, signature: sign, bootSet: boot, delta: stream,
                running: system, authority: authority, drivers: Drivers(drivers: []),
                snapshots: &volumes, bootSets: &partitions, slots: &store)
            }
          }
        }
      }
      return (outcome, media)
    }

    let power = Power()
    if cut != 0 { power.cutAt = cut }
    if fail != 0 { power.failAt = fail }
    let (first, media) = attempt([base, base, oldPartition, oldPartition], power: power)
    let disturbed = power.cut || power.operations >= power.failAt
    // Whatever happened, power is lost afterwards.
    for medium in media { medium.settle(keeping: keeping) }
    let running = Int(run.slot)
    let other = Int(target)
    result = FuzzEvaluation(outcome: disturbed ? "crash:interrupted" : "crash:undisturbed")
    result.require(
      media[running].writes == 0 && media[2 + running].writes == 0
        && media[running].durable == base && media[2 + running].durable == oldPartition,
      "running-slot-media-written")
    result.require(!media.contains { $0.misused }, "volume-buffer-misused")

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
    let partition = served(media[2 + other].durable).bytes
    result.edge("crash:volume:\(new):partition:\(partition == nil ? 0 : partition == oldBootSet ? 1 : 2)")
    result.require(
      partition == nil || partition == oldBootSet || partition == fixture.bootSet,
      "boot-set-partition-mixed")
    let armedNow = slots.stored.active == target
    if armedNow {
      result.require(new && partition == fixture.bootSet, "armed-before-durable")
    }
    switch first {
    case .installed(let slot, _):
      result.edge("crash:installed")
      result.require(armedNow && slot.rawValue == target, "installed-unarmed")
    case .refused(let refusal):
      result.edge("crash:refused:\(refusal)")
      result.require(disturbed, "sound-install-refused")
    case nil:
      result.fail("sound-install-refused")
    }
    // An interruption anywhere costs nothing but a retry.
    if !armedNow {
      let (second, again) = attempt(media.map { $0.durable }, power: Power())
      var done = false
      if case .installed(let slot, _) = second { done = slot.rawValue == target }
      result.require(
        done && slots.stored.active == target
          && served(again[2 + other].durable).bytes == fixture.bootSet,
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
    for aim: UInt8 in [0, 8, 16, 48, 60] {
      out.append([5, 0, 0x00, 0x01, 0, 0x10, aim])
      out.append([5, 0, 0x00, 0x01, 0, 0x01, 0x40 | 0x10, aim])
      out.append([5, 0, 0x00, 0x01, 0, 0x01, 0x40 | 0x24, aim])
    }
    // Interrupted installations: shape, the operation power is cut at, the
    // operation that fails, and which unflushed writes survive.
    for shape: UInt8 in [0, 1, 0x40, 0x41] { out.append([5, 1, shape, 0, 0]) }
    for operation: UInt8 in 1...26 {
      out.append([5, 1, 0, operation, 0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
      out.append([5, 1, 1, operation, 0, 0x55, 0x55, 0, 0, 0, 0, 0, 0])
      out.append([5, 1, 0x40, operation, 0])
      out.append([5, 1, 0, 0, operation, 0xaa, 0xaa, 0, 0, 0, 0, 0, 0])
    }
    return out
  }
}
