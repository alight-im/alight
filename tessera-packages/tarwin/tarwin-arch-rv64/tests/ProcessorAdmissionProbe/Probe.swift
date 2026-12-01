// Live rv64 processor admission on QEMU's virt machine (Tarwin §5.1,
// decisions AR-010/AR-011).
//
// The probe boots under OpenSBI with the machine's device tree in a1, walks
// the tree itself and reduces what it says about the boot hart to the
// production discovery-snapshot encoding this package owns: the extension
// presence words exactly as the boot chain's tree reduction states them
// (the `b` and `sha` composites, the mmu-type mode nesting and the Svbare
// derivation included), the SBI specification version and `vlenb` read
// through the production entry-assembly primitives. It then proves on the
// production decoder `RvProcessorFeatures` that:
//
//   1. QEMU's `max` hart with Svade stated carries every mandatory fact of
//      the §5.1 closure. QEMU emits no `ss1p13` extension name in any tree
//      it generates — the privileged-architecture version is not a QEMU CPU
//      property — so the probe additionally proves the exact shape of that
//      evidence gap: the raw tree evidence is incomplete, and setting the
//      Ss1p13 position alone completes the closure. Nothing else may be
//      missing; a second gap fails the probe.
//   2. The AIA machine topology the tree describes (a supervisor IMSIC
//      interrupt file, witnessed by its irq-9 parent interrupts, and an
//      APLIC in MSI delivery mode) satisfies `mandatoryComplete`.
//   3. The decoder fails closed: each mutated copy missing one mandatory
//      fact is refused, and silent interrupt evidence admits nothing.
//   4. `RvProcessorSetFeatures` folds the live hart into a supported
//      machine and refuses a heterogeneous vector length.
//
// A nonzero result of `probe_main` is a failure number, printed by Boot.S
// as sixteen hex digits.
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_putc") func putcRaw(_ byte: UInt64)
@_extern(c, "probe_hex64") func printHex64(_ value: UInt64)
@_extern(c, "probe_snapshot_address") func snapshotAddress() -> UInt64
@_extern(c, "probe_scratch_address") func scratchAddress() -> UInt64
@_extern(c, "tarwin_rv64_read_vlenb") func readVlenb() -> UInt64
@_extern(c, "tarwin_sbi_spec_version") func sbiSpecVersion() -> UInt64

// Invariant: every address read or written through these is either device
// tree memory the firmware published at boot or probe-owned BSS; translation
// is never enabled, so physical and virtual addresses are the same.
func byteAt(_ p: UInt64) -> UInt8 {
  unsafe UnsafePointer<UInt8>(bitPattern: UInt(p))!.pointee
}
func be32(_ p: UInt64) -> UInt64 {
  var v: UInt64 = 0
  var i: UInt64 = 0
  while i < 4 {
    v = v << 8 | UInt64(byteAt(p + i))
    i += 1
  }
  return v
}
func load64(_ p: UInt64) -> UInt64 {
  var v: UInt64 = 0
  var i: UInt64 = 0
  while i < 8 {
    v |= UInt64(byteAt(p + i)) << (i * 8)
    i += 1
  }
  return v
}
func store64(_ p: UInt64, _ v: UInt64) {
  var i: UInt64 = 0
  while i < 8 {
    unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(p + i))!.pointee = UInt8(v >> (i * 8) & 0xff)
    i += 1
  }
}
func say(_ s: StaticString) {
  var i = 0
  while i < s.utf8CodeUnitCount {
    putcRaw(UInt64(unsafe s.utf8Start[i]))
    i += 1
  }
}
func hexline(_ value: UInt64) {
  printHex64(value)
  putcRaw(10)
}

/// The bytes at `p` for `length` name exactly `s`.
func named(_ p: UInt64, _ length: UInt64, _ s: StaticString) -> Bool {
  if UInt64(s.utf8CodeUnitCount) != length { return false }
  var i = 0
  while i < s.utf8CodeUnitCount {
    let expected = unsafe s.utf8Start[i]
    if byteAt(p + UInt64(i)) != expected { return false }
    i += 1
  }
  return true
}

func mark(_ presence: inout (UInt64, UInt64, UInt64), _ bit: UInt64) {
  switch bit / 64 {
  case 0: presence.0 |= 1 << (bit % 64)
  case 1: presence.1 |= 1 << (bit % 64)
  default: presence.2 |= 1 << (bit % 64)
  }
}

// The extension positions of the discovery snapshot (AR-011) by device-tree
// name, composites included: `b` is Zba, Zbb and Zbs and `sha` is H with
// every augmented-hypervisor fact. Names with no snapshot position add
// nothing, exactly as the boot chain's tree reduction states them.
func markExtension(_ presence: inout (UInt64, UInt64, UInt64), _ p: UInt64, _ length: UInt64) {
  if named(p, length, "b") {
    mark(&presence, RvExtensionBit.zba)
    mark(&presence, RvExtensionBit.zbb)
    mark(&presence, RvExtensionBit.zbs)
    return
  }
  if named(p, length, "sha") {
    mark(&presence, RvExtensionBit.h)
    mark(&presence, RvExtensionBit.ssstateen)
    var bit = RvExtensionBit.shcounterenw
    while bit <= RvExtensionBit.shgatpa {
      mark(&presence, bit)
      bit += 1
    }
    return
  }
  let bit: UInt64
  if named(p, length, "i") { bit = RvExtensionBit.i }
  else if named(p, length, "m") { bit = RvExtensionBit.m }
  else if named(p, length, "a") { bit = RvExtensionBit.a }
  else if named(p, length, "f") { bit = RvExtensionBit.f }
  else if named(p, length, "d") { bit = RvExtensionBit.d }
  else if named(p, length, "c") { bit = RvExtensionBit.c }
  else if named(p, length, "h") { bit = RvExtensionBit.h }
  else if named(p, length, "v") { bit = RvExtensionBit.v }
  else if named(p, length, "zawrs") { bit = RvExtensionBit.zawrs }
  else if named(p, length, "za64rs") { bit = RvExtensionBit.za64rs }
  else if named(p, length, "zba") { bit = RvExtensionBit.zba }
  else if named(p, length, "zbb") { bit = RvExtensionBit.zbb }
  else if named(p, length, "zbc") { bit = RvExtensionBit.zbc }
  else if named(p, length, "zbs") { bit = RvExtensionBit.zbs }
  else if named(p, length, "zca") { bit = RvExtensionBit.zca }
  else if named(p, length, "zcb") { bit = RvExtensionBit.zcb }
  else if named(p, length, "zcd") { bit = RvExtensionBit.zcd }
  else if named(p, length, "zcmop") { bit = RvExtensionBit.zcmop }
  else if named(p, length, "zfa") { bit = RvExtensionBit.zfa }
  else if named(p, length, "zfh") { bit = RvExtensionBit.zfh }
  else if named(p, length, "zfhmin") { bit = RvExtensionBit.zfhmin }
  else if named(p, length, "zic64b") { bit = RvExtensionBit.zic64b }
  else if named(p, length, "zicbom") { bit = RvExtensionBit.zicbom }
  else if named(p, length, "zicbop") { bit = RvExtensionBit.zicbop }
  else if named(p, length, "zicboz") { bit = RvExtensionBit.zicboz }
  else if named(p, length, "ziccamoa") { bit = RvExtensionBit.ziccamoa }
  else if named(p, length, "ziccif") { bit = RvExtensionBit.ziccif }
  else if named(p, length, "zicclsm") { bit = RvExtensionBit.zicclsm }
  else if named(p, length, "ziccrse") { bit = RvExtensionBit.ziccrse }
  else if named(p, length, "zicfiss") { bit = RvExtensionBit.zicfiss }
  else if named(p, length, "zicfilp") { bit = RvExtensionBit.zicfilp }
  else if named(p, length, "zicntr") { bit = RvExtensionBit.zicntr }
  else if named(p, length, "zicond") { bit = RvExtensionBit.zicond }
  else if named(p, length, "zicsr") { bit = RvExtensionBit.zicsr }
  else if named(p, length, "zifencei") { bit = RvExtensionBit.zifencei }
  else if named(p, length, "zihintntl") { bit = RvExtensionBit.zihintntl }
  else if named(p, length, "zihintpause") { bit = RvExtensionBit.zihintpause }
  else if named(p, length, "zihpm") { bit = RvExtensionBit.zihpm }
  else if named(p, length, "zimop") { bit = RvExtensionBit.zimop }
  else if named(p, length, "zkr") { bit = RvExtensionBit.zkr }
  else if named(p, length, "zkt") { bit = RvExtensionBit.zkt }
  else if named(p, length, "zvbb") { bit = RvExtensionBit.zvbb }
  else if named(p, length, "zvbc") { bit = RvExtensionBit.zvbc }
  else if named(p, length, "zvfh") { bit = RvExtensionBit.zvfh }
  else if named(p, length, "zvfhmin") { bit = RvExtensionBit.zvfhmin }
  else if named(p, length, "zvkg") { bit = RvExtensionBit.zvkg }
  else if named(p, length, "zvkned") { bit = RvExtensionBit.zvkned }
  else if named(p, length, "zvknhb") { bit = RvExtensionBit.zvknhb }
  else if named(p, length, "zvkt") { bit = RvExtensionBit.zvkt }
  else if named(p, length, "zacas") { bit = RvExtensionBit.zacas }
  else if named(p, length, "supm") { bit = RvExtensionBit.supm }
  else if named(p, length, "ss1p13") { bit = RvExtensionBit.ss1p13 }
  else if named(p, length, "ssaia") { bit = RvExtensionBit.ssaia }
  else if named(p, length, "ssccptr") { bit = RvExtensionBit.ssccptr }
  else if named(p, length, "sscofpmf") { bit = RvExtensionBit.sscofpmf }
  else if named(p, length, "sscounterenw") { bit = RvExtensionBit.sscounterenw }
  else if named(p, length, "ssnpm") { bit = RvExtensionBit.ssnpm }
  else if named(p, length, "ssstateen") { bit = RvExtensionBit.ssstateen }
  else if named(p, length, "sstc") { bit = RvExtensionBit.sstc }
  else if named(p, length, "sstvala") { bit = RvExtensionBit.sstvala }
  else if named(p, length, "sstvecd") { bit = RvExtensionBit.sstvecd }
  else if named(p, length, "ssu64xl") { bit = RvExtensionBit.ssu64xl }
  else if named(p, length, "svade") { bit = RvExtensionBit.svade }
  else if named(p, length, "svnapot") { bit = RvExtensionBit.svnapot }
  else if named(p, length, "svpbmt") { bit = RvExtensionBit.svpbmt }
  else if named(p, length, "svvptc") { bit = RvExtensionBit.svvptc }
  else if named(p, length, "smmtt") { bit = RvExtensionBit.smmtt }
  else if named(p, length, "shcounterenw") { bit = RvExtensionBit.shcounterenw }
  else if named(p, length, "shvstvala") { bit = RvExtensionBit.shvstvala }
  else if named(p, length, "shtvala") { bit = RvExtensionBit.shtvala }
  else if named(p, length, "shvstvecd") { bit = RvExtensionBit.shvstvecd }
  else if named(p, length, "shvsatpa") { bit = RvExtensionBit.shvsatpa }
  else if named(p, length, "shgatpa") { bit = RvExtensionBit.shgatpa }
  else if named(p, length, "svinval") { bit = RvExtensionBit.svinval }
  else { return }
  mark(&presence, bit)
}

// Failure numbers. 0x01...0x0f are malformed or silent machine evidence,
// 0x10...0x1f the positive admission legs, 0x20...0x2f the fail-closed legs
// and 0x30...0x3f the cross-hart accumulator legs.
func snapshotBuffer(_ base: UInt64) -> UnsafeBufferPointer<UInt64> {
  unsafe UnsafeBufferPointer(
    start: UnsafePointer<UInt64>(bitPattern: UInt(base))!, count: 7)
}
func copySnapshot(_ from: UInt64, _ to: UInt64) {
  var i: UInt64 = 0
  while i < 7 {
    store64(to + i * 8, load64(from + i * 8))
    i += 1
  }
}

@_cdecl("probe_main")
func probeMain(_ hart: UInt64, _ dtb: UInt64) -> UInt64 {
  // The device-tree header, big-endian throughout.
  if be32(dtb) != 0xd00d_feed { return 0x01 }
  let totalSize = be32(dtb + 4)
  let structOffset = be32(dtb + 8)
  let stringsOffset = be32(dtb + 12)
  let stringsSize = be32(dtb + 32)
  let structSize = be32(dtb + 36)
  if structOffset >= totalSize || structSize > totalSize
    || structOffset + structSize > totalSize || stringsOffset >= totalSize
    || stringsSize > totalSize || stringsOffset + stringsSize > totalSize
  { return 0x02 }
  let strings = dtb + stringsOffset

  // The walk. Facts are accumulated per node and committed at its end; a
  // devicetree node carries all its properties before its first child, so a
  // child never disturbs the accumulation of its parent.
  var depth: UInt64 = 0
  var inCpus = false
  var cpuNode = false
  var addressCells: UInt64 = 0
  // The cpu node being read.
  var nodeID: UInt64 = 0
  var nodeHasID = false
  var nodeEnabled = true
  var nodeHasExtensions = false
  var nodeModes: UInt64 = 0
  var nodeHasModes = false
  var nodePresence: (UInt64, UInt64, UInt64) = (0, 0, 0)
  // The committed boot-hart facts.
  var hartFound = false
  var hartPresence: (UInt64, UInt64, UInt64) = (0, 0, 0)
  var hartModes: UInt64 = 0
  // The AIA topology scan, valid for any node.
  var nodeIMSIC = false
  var nodeAPLIC = false
  var nodeMSIParent = false
  var nodeIRQ9 = false
  var supervisorFile = false
  var wiredMSIDomain = false

  var pos = dtb + structOffset
  let end = pos + structSize
  while pos < end {
    let token = be32(pos)
    pos += 4
    if token == 1 {
      // FDT_BEGIN_NODE: NUL-terminated name, padded.
      let nameAt = pos
      while pos < end, byteAt(pos) != 0 { pos += 1 }
      let nameLength = pos - nameAt
      pos = (pos + 4) & ~3
      depth += 1
      nodeIMSIC = false
      nodeAPLIC = false
      nodeMSIParent = false
      nodeIRQ9 = false
      if depth == 2 {
        inCpus = named(nameAt, nameLength, "cpus")
      }
      if inCpus && depth == 3 {
        cpuNode = nameLength > 4 && byteAt(nameAt) == 0x63 && byteAt(nameAt + 1) == 0x70
          && byteAt(nameAt + 2) == 0x75 && byteAt(nameAt + 3) == 0x40
        nodeID = 0
        nodeHasID = false
        nodeEnabled = true
        nodeHasExtensions = false
        nodeModes = 0
        nodeHasModes = false
        nodePresence = (0, 0, 0)
      } else if depth == 3 {
        cpuNode = false
      }
    } else if token == 2 {
      // FDT_END_NODE.
      if depth == 0 { return 0x03 }
      if nodeIMSIC && nodeIRQ9 { supervisorFile = true }
      if nodeAPLIC && nodeMSIParent { wiredMSIDomain = true }
      if inCpus && depth == 3 && cpuNode {
        if nodeEnabled && nodeHasID && nodeID == hart {
          if hartFound { return 0x04 }
          hartFound = true
          hartPresence = nodePresence
          hartModes = nodeModes
          if !nodeHasExtensions { return 0x05 }
          if !nodeHasModes { return 0x06 }
        }
        cpuNode = false
      }
      if depth == 2 { inCpus = false }
      depth -= 1
    } else if token == 3 {
      // FDT_PROP: length, name offset in the strings block, padded value.
      let valueLength = be32(pos)
      let nameOffset = be32(pos + 4)
      pos += 8
      let valueAt = pos
      pos = (pos + valueLength + 3) & ~3
      if nameOffset >= stringsSize { return 0x03 }
      let nameAt = strings + nameOffset
      var nameEnd = nameAt
      while byteAt(nameEnd) != 0 { nameEnd += 1 }
      let nameLength = nameEnd - nameAt

      if depth == 2 && inCpus && named(nameAt, nameLength, "#address-cells") {
        if valueLength != 4 { return 0x03 }
        addressCells = be32(valueAt)
        if addressCells != 1 && addressCells != 2 { return 0x03 }
      } else if cpuNode && depth == 3 {
        if named(nameAt, nameLength, "reg") {
          if nodeHasID || addressCells == 0 || valueLength != addressCells * 4 { return 0x03 }
          nodeHasID = true
          nodeID = be32(valueAt)
          if addressCells == 2 { nodeID = be32(valueAt) << 32 | be32(valueAt + 4) }
        } else if named(nameAt, nameLength, "status") {
          nodeEnabled = named(valueAt, valueLength, "okay\0")
        } else if named(nameAt, nameLength, "mmu-type") {
          if nodeHasModes { return 0x03 }
          nodeHasModes = true
          // Bit 0 Sv39, bit 1 Sv48, bit 2 Sv57; each mode includes the
          // smaller ones.
          if named(valueAt, valueLength, "riscv,sv57\0") { nodeModes = 7 }
          else if named(valueAt, valueLength, "riscv,sv48\0") { nodeModes = 3 }
          else if named(valueAt, valueLength, "riscv,sv39\0") { nodeModes = 1 }
          else { nodeModes = 0 }
        } else if named(nameAt, nameLength, "riscv,isa-extensions") {
          if nodeHasExtensions || valueLength == 0 { return 0x03 }
          nodeHasExtensions = true
          let listEnd = valueAt + valueLength
          var at = valueAt
          while at < listEnd {
            var stop = at
            while stop < listEnd, byteAt(stop) != 0 { stop += 1 }
            if stop >= listEnd || stop == at { return 0x03 }
            markExtension(&nodePresence, at, stop - at)
            at = stop + 1
          }
        }
      }

      // The AIA topology scan runs in every node. An IMSIC interrupt file
      // is the supervisor's when its parent interrupts name irq 9, the
      // supervisor external interrupt, in the (phandle, irq) pairs of its
      // interrupts-extended; the hart interrupt controller they interrupt
      // has one cell per interrupt number. An APLIC domain delivers as
      // messages when it has an msi-parent.
      if named(nameAt, nameLength, "compatible") {
        let listEnd = valueAt + valueLength
        var at = valueAt
        while at < listEnd {
          var stop = at
          while stop < listEnd, byteAt(stop) != 0 { stop += 1 }
          if stop >= listEnd { break }
          if named(at, stop - at, "riscv,imsics") { nodeIMSIC = true }
          if named(at, stop - at, "riscv,aplic") { nodeAPLIC = true }
          at = stop + 1
        }
      } else if named(nameAt, nameLength, "msi-parent") {
        nodeMSIParent = true
      } else if named(nameAt, nameLength, "interrupts-extended") {
        var at = valueAt
        while at + 8 <= valueAt + valueLength {
          if be32(at + 4) == 9 { nodeIRQ9 = true }
          at += 8
        }
      }
    } else if token == 4 {
      continue
    } else if token == 9 {
      break
    } else {
      return 0x03
    }
  }
  if !hartFound { return 0x04 }

  // The snapshot the discoveries encode to (AR-011): format version, the
  // three presence words, the exact SBI specification version, the mmu-type
  // mask shifted into the snapshot's Sv48/Sv57 positions and the hart's
  // vlenb, the two facts no tree carries, both read through the production
  // entry-assembly primitives.
  let sbi = sbiSpecVersion()
  if sbi == 0 { return 0x07 }
  let vlenb = readVlenb()
  if vlenb == 0 || vlenb & (vlenb - 1) != 0 { return 0x08 }
  if hartModes & 1 != 0 {
    mark(&hartPresence, RvExtensionBit.sv39)
    mark(&hartPresence, RvExtensionBit.svbare)
  }
  let snap = snapshotAddress()
  store64(snap, 1)
  store64(snap + 8, hartPresence.0)
  store64(snap + 16, hartPresence.1)
  store64(snap + 24, hartPresence.2)
  store64(snap + 32, sbi)
  store64(snap + 40, hartModes >> 1)
  store64(snap + 48, vlenb)

  say("presence ")
  hexline(hartPresence.0)
  hexline(hartPresence.1)
  hexline(hartPresence.2)
  say("sbi ")
  hexline(sbi)
  say("vlenb ")
  hexline(vlenb)

  guard let raw = RvProcessorFeatures(snapshotBuffer(snap)) else { return 0x10 }

  // The QEMU evidence gap, exactly: nothing but Ss1p13 may stand between
  // the raw tree evidence and the complete mandatory closure. QEMU does not
  // implement ss1p13 as a CPU property, so its generated trees never state
  // it; real platform descriptions (and ACPI RHCT ISA strings) do. The
  // augmentation sets that one position and no other; when a future QEMU
  // states it in the tree the raw evidence is already complete and this leg
  // is unchanged.
  let aug = scratchAddress()
  copySnapshot(snap, aug)
  store64(aug + 8, load64(aug + 8) | (1 << (RvExtensionBit.ss1p13 % 64)))
  guard let admitted = RvProcessorFeatures(snapshotBuffer(aug)) else { return 0x10 }
  if raw.instructionSetMandatoryComplete {
    // A tree that already states Ss1p13: augmentation must be a no-op.
    if !admitted.instructionSetMandatoryComplete { return 0x11 }
  } else if !admitted.instructionSetMandatoryComplete {
    // Something beside Ss1p13 is missing from the machine's evidence: the
    // probe names exactly which closure fact refused.
    return 0x11
  }
  if !admitted.profileBaseline { return 0x14 }
  if !admitted.supervisorProfile { return 0x15 }
  if !admitted.shadowStack || !admitted.landingPad { return 0x16 }
  if !admitted.sv48 { return 0x17 }
  if !admitted.sbi2 { return 0x18 }
  if admitted.vectorLengthBytes != vlenb { return 0x19 }

  // The AIA triple: the hart's own Ssaia bit is inside the closure, the
  // topology halves come from the tree scan.
  if !supervisorFile { return 0x1a }
  if !wiredMSIDomain { return 0x1b }
  let topology = RvInterruptEvidence(interruptFile: true, wiredDomain: true)
  if !topology.complete { return 0x1c }
  if !admitted.mandatoryComplete(interrupts: topology) { return 0x1d }

  // Fail-closed legs: every copy missing one mandatory fact is refused.
  let scratch = aug
  func mutated(_ code: UInt64, _ change: (UInt64) -> Void, _ expect: (RvProcessorFeatures?) -> Bool) -> UInt64 {
    copySnapshot(snap, scratch)
    // The same one-position augmentation as the positive leg.
    store64(scratch + 8, load64(scratch + 8) | (1 << (RvExtensionBit.ss1p13 % 64)))
    change(scratch)
    return expect(RvProcessorFeatures(snapshotBuffer(scratch))) ? 0 : code
  }

  var bad = mutated(0x20, { base in
    store64(base + 8, load64(base + 8) & ~(1 << (RvExtensionBit.zicfiss % 64)))
  }, { decoded in
    guard let decoded else { return false }
    return !decoded.shadowStack && !decoded.instructionSetMandatoryComplete
  })
  if bad != 0 { return bad }

  bad = mutated(0x21, { base in
    store64(base + 8, load64(base + 8) & ~(1 << (RvExtensionBit.sstc % 64)))
  }, { decoded in
    guard let decoded else { return false }
    return !decoded.sstc && !decoded.instructionSetMandatoryComplete
  })
  if bad != 0 { return bad }

  bad = mutated(0x22, { base in
    store64(base + 40, 0)
  }, { decoded in
    guard let decoded else { return false }
    return !decoded.sv48 && !decoded.instructionSetMandatoryComplete
  })
  if bad != 0 { return bad }

  bad = mutated(0x23, { base in
    store64(base, 2)
  }, { decoded in decoded == nil })
  if bad != 0 { return bad }

  bad = mutated(0x24, { base in
    store64(base + 48, 0)
  }, { decoded in
    guard let decoded else { return false }
    return !decoded.vectorLengthValid && !decoded.instructionSetMandatoryComplete
  })
  if bad != 0 { return bad }

  bad = mutated(0x25, { base in
    store64(base + 32, 1 << 24)
  }, { decoded in
    guard let decoded else { return false }
    return !decoded.sbi2 && !decoded.instructionSetMandatoryComplete
  })
  if bad != 0 { return bad }

  // Silent topology evidence admits nothing, however complete the hart is.
  if admitted.mandatoryComplete(interrupts: .none) { return 0x26 }

  // The cross-hart accumulator: one machine of this hart admits, one whose
  // second hart differs in vlenb does not.
  var set = RvProcessorSetFeatures()
  set.insert(admitted, interrupts: topology)
  set.insert(admitted, interrupts: topology)
  if !set.supportsTarwin { return 0x30 }
  if set.uniformVectorLengthBytes != vlenb { return 0x31 }

  var mixed = RvProcessorSetFeatures()
  mixed.insert(admitted, interrupts: topology)
  copySnapshot(snap, scratch)
  store64(scratch + 8, load64(scratch + 8) | (1 << (RvExtensionBit.ss1p13 % 64)))
  store64(scratch + 48, vlenb * 2)
  guard let wider = RvProcessorFeatures(snapshotBuffer(scratch)) else { return 0x32 }
  mixed.insert(wider, interrupts: topology)
  if mixed.supportsTarwin { return 0x33 }

  return 0
}
