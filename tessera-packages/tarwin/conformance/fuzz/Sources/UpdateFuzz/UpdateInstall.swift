import FuzzCore
import TarwinBoot
import TarwinUpdate

// Surface 3: installing a train (section 29.1). The harness owns the key
// chain, the driver inventory and all three stores, so it sees every call the
// installer makes and in which order.

extension UpdateFuzz {
  /// The platform key chain: it knows which manifest bytes and which boot
  /// set were signed, and nothing else verifies.
  final class Authority: TrainAuthority {
    var signed: [UInt8]
    var signature: [UInt8]
    var bootSet: [UInt8]
    var bootSignature: [UInt8]
    var claims: BootSetClaims?
    var floor: UInt64

    init(
      signed: [UInt8], signature: [UInt8], bootSet: [UInt8], bootSignature: [UInt8],
      claims: BootSetClaims?, floor: UInt64
    ) {
      self.signed = signed
      self.signature = signature
      self.bootSet = bootSet
      self.bootSignature = bootSignature
      self.claims = claims
      self.floor = floor
    }

    func manifestAuthentic(_ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer) -> Bool {
      Array(manifest) == signed && Array(signature) == self.signature
    }

    func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
      Array(bootSet.archive) == self.bootSet && Array(bootSet.signature) == bootSignature
        ? claims : nil
    }

    func securityFloor() -> UInt64 { floor }
  }

  struct Drivers: RequiredDriverInventory {
    var drivers: [RequiredDriver]
    var requiredDriverCount: Int { drivers.count }
    func requiredDriver(at index: Int) -> RequiredDriver { drivers[index] }
  }

  final class Snapshots: SystemVolumeFormatter {
    let delta: [UInt8]
    let start: SystemSnapshotStart
    /// One-based index of the sector write that fails; zero for none.
    let failWrite: Int
    let sealMode: Int
    let publishFails: Bool
    var begun: [BootSlot] = []
    var open = false
    var written = 0
    var sealed = false
    var sealedGood = false
    var published = false
    var discards = 0
    var calls = 0
    var failures: Set<String> = []

    init(delta: [UInt8], start: SystemSnapshotStart, failWrite: Int, sealMode: Int, publishFails: Bool) {
      self.delta = delta
      self.start = start
      self.failWrite = failWrite
      self.sealMode = sealMode
      self.publishFails = publishFails
    }

    var sectors: Int { (delta.count - 96) / 4096 }

    func begin(slot: BootSlot, extent: SystemDeltaExtent) -> SystemSnapshotStart {
      calls += 1
      begun.append(slot)
      if extent != UpdateFuzz.extent(delta).value { failures.insert("snapshot-extent-differs") }
      open = start == .append
      written = 0
      sealed = false
      sealedGood = false
      return start
    }

    /// Every delta here extends a snapshot: a volume is emptied only for a
    /// whole system image (29.1), never for one of these.
    func format(slot: BootSlot) -> Bool {
      calls += 1
      failures.insert("volume-formatted-for-delta")
      return false
    }

    /// The slot holds the snapshot the fixture's delta extends, and the
    /// delta's target once the installation is published.
    func publishedRoot(of slot: BootSlot) -> Digest256? {
      let extent = UpdateFuzz.extent(delta)
      return UpdateFuzz.digest(published ? extent.targetRoot : extent.baseRoot)
    }

    func write(sector: UInt64, _ bytes: UnsafeRawBufferPointer) -> Bool {
      calls += 1
      guard open, !sealed else {
        failures.insert("snapshot-written-outside-installation")
        return false
      }
      let at = 96 + written * 4096
      if written >= sectors || sector != UpdateFuzz.little(delta, 8, 8) &+ UInt64(written)
        || Array(bytes) != Array(delta[at..<(at + 4096)])
      {
        failures.insert("delta-sectors-misapplied")
        return false
      }
      if written + 1 == failWrite { return false }
      written += 1
      return true
    }

    func seal() -> Digest256? {
      calls += 1
      guard open, !sealed else {
        failures.insert("snapshot-written-outside-installation")
        return nil
      }
      if written != sectors { failures.insert("snapshot-sealed-incomplete") }
      switch sealMode {
      case 2: return nil
      case 3:
        sealed = true
        return UpdateFuzz.digest(UpdateFuzz.table)
      default:
        sealed = true
        sealedGood = written == sectors
        return UpdateFuzz.digest(Array(delta[56..<88]))
      }
    }

    func publish() -> Bool {
      calls += 1
      if !(open && sealed && sealedGood) { failures.insert("snapshot-published-unsealed") }
      let good = open && sealed && sealedGood && !publishFails
      open = false
      sealed = false
      if good { published = true }
      return good
    }

    func discard() {
      discards += 1
      open = false
      sealed = false
    }
  }

  final class BootSets: BootSetStore {
    let writeFails: Bool
    let readMode: Int
    /// A corrupt readback changes the signature instead of the archive.
    let corruptSignature: Bool
    var stored: [(archive: [UInt8], signature: [UInt8])?] = [nil, nil]
    var writes: [BootSlot] = []
    var readbackGood = false
    var corruptAccepted = false
    var calls = 0

    init(writeFails: Bool, readMode: Int, corruptSignature: Bool) {
      self.writeFails = writeFails
      self.readMode = readMode
      self.corruptSignature = corruptSignature
    }

    func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool {
      calls += 1
      writes.append(slot)
      readbackGood = false
      stored[Int(slot.rawValue)] =
        writeFails ? nil : (Array(bootSet.archive), Array(bootSet.signature))
      return !writeFails
    }

    func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
      calls += 1
      guard readMode != 2, var held = stored[Int(slot.rawValue)], !held.archive.isEmpty,
        !held.signature.isEmpty
      else { return false }
      if readMode == 3 {
        if corruptSignature {
          held.signature[held.signature.count / 2] ^= 1
        } else {
          held.archive[held.archive.count / 2] ^= 1
        }
      }
      let taken = UpdateFuzz.buffer(held.archive) { archive in
        UpdateFuzz.buffer(held.signature) { signature in
          body(BootSetObjects(archive: archive, signature: signature))
        }
      }
      if taken {
        if readMode == 3 { corruptAccepted = true } else { readbackGood = true }
      }
      return taken
    }
  }

  final class Slots: ProtectedSlotStore {
    var stored: ProtectedSlotConfiguration
    let readable: Bool
    /// 0 writes; 1 drops the write and says so; 2 writes but reports
    /// failure; 3 drops the write and reports success.
    let mode: Int
    var writes: [ProtectedSlotConfiguration] = []
    var beforeWrite: ((ProtectedSlotConfiguration, ProtectedSlotConfiguration) -> Void)?

    init(stored: ProtectedSlotConfiguration, readable: Bool, mode: Int) {
      self.stored = stored
      self.readable = readable
      self.mode = mode
    }

    func read() -> ProtectedSlotConfiguration? { readable ? stored : nil }

    func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
      beforeWrite?(stored, configuration)
      writes.append(configuration)
      if mode == 0 || mode == 2 { stored = configuration }
      return mode == 0 || mode == 3
    }
  }

  /// Whether a driver built against the version `months` before the train's
  /// own month stops working on the train (section 33.3): the window holds
  /// twelve versions and none before 26.11.
  static func driver(_ train: Train, monthsBack months: Int) -> (driver: RequiredDriver?, blocks: Bool) {
    let ordinal = Int(train.year) * 12 + Int(train.month) - 1 - months
    guard ordinal >= 12,
      let api = DriverAPIVersion(year: UInt8(ordinal / 12), month: UInt8(ordinal % 12 + 1))
    else { return (nil, false) }
    return (RequiredDriver(identifier: 0x44_5249_5645, api: api), months >= 12 || ordinal < 26 * 12 + 10)
  }

  static func system0(_ slot: UInt8) -> BootSlot { slot & 1 == 0 ? .a : .b }

  static func armed(_ before: ProtectedSlotConfiguration, _ target: UInt8) -> ProtectedSlotConfiguration {
    var next = before
    next.active = target
    if target == 0 {
      next.a = SlotState(tries: 3, confirmed: false)
    } else {
      next.b = SlotState(tries: 3, confirmed: false)
    }
    return next
  }

  static func installCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let fixture = full
    let tamper = bytes.u8() % 16
    let aim = bytes.u8()
    let value = word(&bytes)
    let shape = bytes.u8()
    let selector = bytes.u8() & 0x78
    let slotByte = bytes.u8()
    let snapshotByte = bytes.u8()
    let bootByte = bytes.u8()
    let driverByte = bytes.u8()

    let count = 2 + Int(shape >> 4) % 3
    let start = Int(shape & 3)
    var run = running(selector, start: start, count: count)
    // Bit 2: the kernel is unchanged from the previous train; bit 3: the
    // train carries firmware.
    let flags: UInt8 = (shape & 4 == 0 ? 1 : 0) | (shape & 8 != 0 ? 2 : 0)
    // A train publishes one manifest for each slot; this one is for the slot
    // that is not running unless the case hands over the other.
    let wrongSlot = slotByte & 0x80 != 0
    var m = fixture.manifest(
      flags: flags, window: window(start: start, count: count),
      slot: wrongSlot ? run.slot : run.slot ^ 1)
    var signature = UpdateFuzz.signature
    var bootSet = fixture.bootSet
    var bootSignature = fixture.bootSignature
    var delta = fixture.delta
    let authority = Authority(
      signed: m, signature: signature, bootSet: bootSet, bootSignature: bootSignature,
      claims: BootSetClaims(
        securityVersion: fixture.securityVersion, systemRoot: digest(fixture.targetRoot),
        slot: system0(wrongSlot ? run.slot : run.slot ^ 1)),
      floor: 3)
    var claimVersion: UInt64? = fixture.securityVersion
    var claimRoot = fixture.targetRoot
    var claimSlot = wrongSlot ? run.slot : run.slot ^ 1

    switch tamper {
    case 1, 2:
      let field = manifestFields[Int(aim) % manifestFields.count]
      put(&m, value, at: field.at, width: field.width)
      if tamper == 2 { authority.signed = m }
    case 3:
      signature[Int(aim) % signature.count] ^= UInt8(truncatingIfNeeded: value) | 1
    case 4, 5:
      bootSet[Int(value % UInt64(bootSet.count))] ^= aim | 1
      if tamper == 5 {
        put(&m, UInt64(bootSet.count), at: 24, width: 8)
        m.replaceSubrange(32..<64, with: sha256(bootSet))
        authority.signed = m
      }
    case 6, 7, 8:
      if tamper == 7 {
        let field = deltaFields[Int(aim) % deltaFields.count]
        put(&delta, value, at: field.at, width: field.width)
      } else {
        delta[Int(value % UInt64(delta.count))] ^= aim | 1
      }
      if tamper != 6 {
        m.replaceSubrange(200..<232, with: sha256(delta))
        authority.signed = m
      }
    case 9:
      authority.floor = fixture.securityVersion + 1 + value % 4
    case 10:
      authority.claims = nil
      claimVersion = nil
    case 11:
      claimVersion = fixture.securityVersion + 1 + value % 4
      authority.claims = BootSetClaims(
        securityVersion: claimVersion ?? 0, systemRoot: digest(fixture.targetRoot),
        slot: system0(claimSlot))
    case 12:
      // The boot set's signed configuration names another root or slot.
      if aim & 1 == 0 { claimRoot = fixture.baseRoot } else { claimSlot ^= 1 }
      authority.claims = BootSetClaims(
        securityVersion: fixture.securityVersion, systemRoot: digest(claimRoot),
        slot: system0(claimSlot))
    case 13:
      run.train = train(start + count + Int(aim & 1))
    case 14, 15:
      bootSignature[Int(value % UInt64(bootSignature.count))] ^= aim | 1
      if tamper == 15 {
        m.replaceSubrange(392..<424, with: sha256(bootSignature))
        authority.signed = m
      }
    default: break
    }
    let blocking = driver(manifestTrain(m, 8), monthsBack: Int(driverByte & 31))
    var inventory = Drivers(drivers: [])
    if driverByte & 0x80 != 0, trainValid(manifestTrain(m, 8)), let found = blocking.driver {
      inventory.drivers = [found]
    }

    // What a correct installer establishes before it touches anything.
    let authentic = m == authority.signed && signature == authority.signature
    let rule = manifestRule(m)
    var verified = authentic && rule == nil
    var bootSetUnauthentic = false
    var rollback = false
    if verified {
      verified = ordinal(run.train) < ordinal(manifestTrain(m, 8)) && m[15] == run.slot ^ 1
      if !inventory.drivers.isEmpty && blocking.blocks { verified = false }
      let bootDigest = bootSet == fixture.bootSet ? fixture.bootSetDigest : sha256(bootSet)
      let signatureDigest =
        bootSignature == fixture.bootSignature
        ? fixture.bootSignatureDigest : sha256(bootSignature)
      let intact =
        little(m, 24, 8) == UInt64(bootSet.count) && Array(m[32..<64]) == bootDigest
        && little(m, 388, 4) == UInt64(bootSignature.count)
        && Array(m[392..<424]) == signatureDigest
      let signedSet =
        bootSet == authority.bootSet && bootSignature == authority.bootSignature
        && claimVersion != nil
      if verified && intact {
        bootSetUnauthentic = !signedSet
        rollback = signedSet && (claimVersion ?? 0) < authority.floor
      }
      let deltaDigest = delta == fixture.delta ? fixture.deltaDigest : sha256(delta)
      verified =
        verified && intact && signedSet && (claimVersion ?? 0) >= authority.floor
        && claimVersion == little(m, 16, 8) && claimRoot == Array(m[160..<192])
        && claimSlot == m[15]
        && little(m, 192, 8) == UInt64(delta.count) && Array(m[200..<232]) == deltaDigest
        && deltaRule(delta) == nil && Array(delta[16..<48]) == Array(m[128..<160])
        && Array(delta[56..<88]) == Array(m[160..<192])
    }

    let target: UInt8 = run.slot ^ 1
    let active: UInt8
    switch slotByte & 3 {
    case 1: active = target
    case 2: active = 2
    default: active = run.slot
    }
    let targetState = SlotState(tries: slotByte & 16 != 0 ? 7 : 1, confirmed: slotByte & 32 != 0)
    let runningState = SlotState(tries: 2, confirmed: true)
    let before = ProtectedSlotConfiguration(
      active: active, a: run.slot == 0 ? runningState : targetState,
      b: run.slot == 0 ? targetState : runningState, recoveryRequested: slotByte & 64 != 0)
    let slots = Slots(stored: before, readable: slotByte & 3 != 3, mode: Int(slotByte >> 2 & 3))
    let starts: [SystemSnapshotStart] = [.append, .append, .present, .unavailable]
    let snapshots = Snapshots(
      delta: delta, start: starts[Int(snapshotByte & 3)],
      failWrite: [0, 1, 2, 0][Int(snapshotByte >> 2 & 3)],
      sealMode: Int(snapshotByte >> 4 & 3), publishFails: snapshotByte & 64 != 0)
    let bootSets = BootSets(
      writeFails: bootByte & 1 != 0, readMode: Int(bootByte >> 1 & 3),
      corruptSignature: bootByte & 8 != 0)

    var result = FuzzEvaluation(outcome: "install:pending")
    var arming: Set<String> = []
    slots.beforeWrite = { [snapshots, bootSets] current, next in
      if next != armed(current, target) { arming.insert("fallback-slot-changed") }
      if !(snapshots.published || (snapshots.start == .present && !snapshots.begun.isEmpty)) {
        arming.insert("armed-without-snapshot")
      }
      let held = bootSets.stored[Int(target)]
      if held?.archive != bootSet || held?.signature != bootSignature || !bootSets.readbackGood {
        arming.insert("armed-without-boot-set-readback")
      }
    }
    guard let system = runningSystem(run) else { return result }
    var snapshotStore = snapshots
    var bootSetStore = bootSets
    var slotStore = slots
    let outcome = buffer(m) { manifest in
      buffer(signature) { sign in
        buffer(bootSet) { boot in
          buffer(bootSignature) { bootSign in
            buffer(delta) { stream in
              installTrain(
                manifest: manifest, signature: sign,
                bootSet: BootSetObjects(archive: boot, signature: bootSign), delta: stream,
                running: system, authority: authority, drivers: inventory,
                snapshots: &snapshotStore, bootSets: &bootSetStore, slots: &slotStore)
            }
          }
        }
      }
    }
    result.failures.formUnion(snapshots.failures)
    result.failures.formUnion(arming)
    let touched = snapshots.calls + bootSets.calls + slots.writes.count
    let storesSound =
      slots.readable && active == run.slot && targetState.tries <= 3 && slots.mode != 1
      && slots.mode != 3 && snapshots.start != .unavailable
      && (snapshots.start == .present
        || (snapshots.failWrite == 0 && snapshots.sealMode < 2 && !snapshots.publishFails))
      && !bootSets.writeFails && bootSets.readMode < 2
    let nowArmed = slots.stored == armed(before, target) && before.active == run.slot
    if !verified {
      result.require(touched == 0, "slot-touched-before-verification")
    }
    if slots.readable && active != run.slot {
      result.require(snapshots.calls + bootSets.calls == 0, "pending-update-overwritten")
    }
    result.require(
      !snapshots.begun.contains { $0.rawValue == run.slot }
        && !bootSets.writes.contains { $0.rawValue == run.slot }, "running-slot-written")
    result.require(!bootSets.corruptAccepted, "corrupt-boot-set-readback-accepted")

    switch outcome {
    case .installed(let slot, let path):
      result = FuzzEvaluation(outcome: "install:installed", failures: result.failures)
      result.require(verified && storesSound, "installed-unverified")
      result.require(slot.rawValue == target && nowArmed, "installed-unarmed")
      if rule == nil {
        result.edge("install:path:\(UpdateFuzz.path(m, run))")
        result.require(pathNumber(path) == UpdateFuzz.path(m, run), "install-path-differs")
      }
    case .refused(let refusal):
      result = FuzzEvaluation(outcome: "install:refused", failures: result.failures)
      result.edge("install:refused:tamper\(tamper):touched\(min(touched, 1))")
      result.edge("install:refused:verified\(verified):\(snapshots.calls):\(bootSets.calls):\(slots.writes.count)")
      result.require(!(verified && storesSound), "sound-train-refused")
      if snapshots.start == .append && !snapshots.begun.isEmpty && !snapshots.published {
        result.require(snapshots.discards > 0, "installation-not-discarded")
      }
      // TARWIN-B0001 and TARWIN-B0002 name the boot set failures.
      if bootSetUnauthentic {
        result.require(refusal.bootDiagnostic == 1, "unauthenticated-boot-set-undiagnosed")
      }
      if rollback { result.require(refusal.bootDiagnostic == 2, "rollback-undiagnosed") }
    }
    return result
  }

  static func installSeeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // tamper, aim, value, shape, running, slots, snapshots, boot sets, drivers.
    for shape: UInt8 in [0, 0x0c, 0x04, 0x08, 0x11, 0x22] {
      for selector: UInt8 in [0, 0x40, 0x08, 0x20] {
        out.append([3, 0, 0, 0, shape, selector, 0, 0, 0, 0])
      }
    }
    for tamper: UInt8 in 1...15 {
      out.append([3, tamper, 3, 0, 0, 0, 0, 0, 0, 0])
      out.append([3, tamper, 9, 0x41, 0x30, 0, 0, 0, 0, 0])
      out.append([3, tamper, 16, 5, 0, 0, 0, 0, 0, 0])
    }
    for field in 0..<manifestFields.count {
      out.append([3, 2, UInt8(field), 2, 0, 0, 0, 0, 0, 0])
    }
    for field in 0..<deltaFields.count {
      out.append([3, 7, UInt8(field), 6, 0, 0, 0, 0, 0, 0])
    }
    out.append([3, 8, 1, 0x60, 0x40, 0, 0, 0, 0, 0, 0])
    out.append([3, 8, 1, 0x50, 0x80, 0, 0, 0, 0, 0, 0])
    for slotByte: UInt8 in [1, 2, 3, 4, 8, 12, 16, 32, 64, 0x80] {
      out.append([3, 0, 0, 0, 0, 0, slotByte, 0, 0, 0])
    }
    for snapshotByte: UInt8 in [2, 3, 4, 8, 0x20, 0x30, 0x40, 0x42] {
      out.append([3, 0, 0, 0, 0, 0, 0, snapshotByte, 0, 0])
    }
    for bootByte: UInt8 in [1, 4, 6, 14] { out.append([3, 0, 0, 0, 0, 0, 0, 0, bootByte, 0]) }
    for driverByte: UInt8 in [0x80, 0x8b, 0x8c, 0x9f, 0x0c] {
      out.append([3, 0, 0, 0, 0, 0, 0, 0, 0, driverByte])
    }
    return out
  }
}
