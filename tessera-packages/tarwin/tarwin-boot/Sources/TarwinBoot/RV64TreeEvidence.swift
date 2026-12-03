import KCore

/// Number of words in one rv64 discovery snapshot (decisions AR-011, BO-041):
/// format version, three extension-presence words, the SBI specification
/// version, the mmu-type mask and the hart's `vlenb`.
public let rv64DiscoverySnapshotWords = 7

// The snapshot's extension numbering (AR-011), by the name each extension
// has in a device tree's `riscv,isa-extensions` list. Sv39 and Svbare have
// positions too; a tree states them through `mmu-type` (decision BO-068).
func rv64ExtensionPosition(_ named: (StaticString) -> Bool) -> UInt64? {
  if named("i") { return 0 }
  if named("m") { return 1 }
  if named("a") { return 2 }
  if named("f") { return 3 }
  if named("d") { return 4 }
  if named("c") { return 5 }
  if named("h") { return 6 }
  if named("v") { return 7 }
  if named("zawrs") { return 8 }
  if named("za64rs") { return 9 }
  if named("zba") { return 10 }
  if named("zbb") { return 11 }
  if named("zbc") { return 12 }
  if named("zbs") { return 13 }
  if named("zca") { return 14 }
  if named("zcb") { return 15 }
  if named("zcd") { return 16 }
  if named("zcmop") { return 17 }
  if named("zfa") { return 18 }
  if named("zfh") { return 19 }
  if named("zfhmin") { return 20 }
  if named("zic64b") { return 21 }
  if named("zicbom") { return 22 }
  if named("zicbop") { return 23 }
  if named("zicboz") { return 24 }
  if named("ziccamoa") { return 25 }
  if named("ziccif") { return 26 }
  if named("zicclsm") { return 27 }
  if named("ziccrse") { return 28 }
  if named("zicfiss") { return 29 }
  if named("zicfilp") { return 30 }
  if named("zicntr") { return 31 }
  if named("zicond") { return 32 }
  if named("zicsr") { return 33 }
  if named("zifencei") { return 34 }
  if named("zihintntl") { return 35 }
  if named("zihintpause") { return 36 }
  if named("zihpm") { return 37 }
  if named("zimop") { return 38 }
  if named("zkr") { return 39 }
  if named("zkt") { return 40 }
  if named("zvbb") { return 41 }
  if named("zvbc") { return 42 }
  if named("zvfh") { return 43 }
  if named("zvfhmin") { return 44 }
  if named("zvkg") { return 45 }
  if named("zvkned") { return 46 }
  if named("zvknhb") { return 47 }
  if named("zvkt") { return 48 }
  if named("zacas") { return 49 }
  if named("supm") { return 50 }
  if named("ss1p13") { return 51 }
  if named("ssaia") { return 52 }
  if named("ssccptr") { return 53 }
  if named("sscofpmf") { return 54 }
  if named("sscounterenw") { return 55 }
  if named("ssnpm") { return 56 }
  if named("ssstateen") { return 57 }
  if named("sstc") { return 58 }
  if named("sstvala") { return 59 }
  if named("sstvecd") { return 60 }
  if named("ssu64xl") { return 61 }
  if named("svade") { return 64 }
  if named("svnapot") { return 65 }
  if named("svpbmt") { return 66 }
  if named("svvptc") { return 67 }
  if named("smmtt") { return 68 }
  if named("shcounterenw") { return 69 }
  if named("shvstvala") { return 70 }
  if named("shtvala") { return 71 }
  if named("shvstvecd") { return 72 }
  if named("shvsatpa") { return 73 }
  if named("shgatpa") { return 74 }
  if named("svinval") { return 75 }
  return nil
}

// Names that stand for several positions: `b` is Zba, Zbb and Zbs; `sha` is
// H with every augmented-hypervisor fact.
private func markBitManipulation(_ presence: inout (UInt64, UInt64, UInt64)) {
  markRV64Extension(&presence, 10)
  markRV64Extension(&presence, 11)
  markRV64Extension(&presence, 13)
}
private func markAugmentedHypervisor(_ presence: inout (UInt64, UInt64, UInt64)) {
  markRV64Extension(&presence, 6)
  markRV64Extension(&presence, 57)
  var bit: UInt64 = 69
  while bit <= 74 {
    markRV64Extension(&presence, bit)
    bit += 1
  }
}
func markRV64Extension(_ presence: inout (UInt64, UInt64, UInt64), _ bit: UInt64) {
  switch bit / 64 {
  case 0: presence.0 |= 1 << (bit % 64)
  case 1: presence.1 |= 1 << (bit % 64)
  default: presence.2 |= 1 << (bit % 64)
  }
}
/// Mark the extension `named` answers to, composites included. False when
/// the snapshot has no position for it.
func markNamedRV64Extension(
  _ presence: inout (UInt64, UInt64, UInt64), _ named: (StaticString) -> Bool
) -> Bool {
  if named("b") {
    markBitManipulation(&presence)
  } else if named("sha") {
    markAugmentedHypervisor(&presence)
  } else if let bit = rv64ExtensionPosition(named) {
    markRV64Extension(&presence, bit)
  } else {
    return false
  }
  return true
}
let rv64Svbare: UInt64 = 62
let rv64Sv39: UInt64 = 63

/// Reduce what a device tree says about one hart to the rv64 discovery
/// snapshot `admitRV64ProcessorEvidence` decodes (decision BO-068).
///
/// The hart is the enabled `/cpus/cpu@…` node whose `reg` is `hardwareID`.
/// Its `riscv,isa-extensions` names set the extension positions; names the
/// snapshot has no position for are ignored. Its `mmu-type` gives the paged
/// modes: `riscv,sv39`, `riscv,sv48` or `riscv,sv57`, each including the
/// smaller ones, and with any of them Svbare, which every paged hart has.
/// `sbiVersion` is the exact `sbi_get_spec_version` value and `vlenb` the
/// CSR read on that hart; neither is in a tree.
///
/// Returns false, leaving `words` zero, when the tree is malformed, the hart
/// is absent or named twice, or it lacks either property. A snapshot built
/// from a tree is only as true as the tree: the caller takes the tree from
/// the verified boot chain.
public func treeRV64ProcessorEvidence<S: ByteSource>(
  _ s: S, hardwareID: UInt64, sbiVersion: UInt64, vlenb: UInt64,
  into words: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard words.count >= rv64DiscoverySnapshotWords else { return false }
  for index in 0..<words.count { words[index] = 0 }
  var presence: (UInt64, UInt64, UInt64) = (0, 0, 0)
  var modes: UInt64?
  var extensions = false
  var c = openTree(s)
  var parent = false, cpu = false, matched = false, found = false
  var addressCells: UInt64 = 0
  // Facts of the node being read, committed when it turns out to be the hart.
  var id: UInt64?
  var enabled = true
  var nodeModes: UInt64?
  var nodeExtensions = false
  var nodePresence: (UInt64, UInt64, UInt64) = (0, 0, 0)
  while !c.ended {
    let x = nextItem(s, c: &c)
    guard !c.failed else { return false }
    if x.token == 1 && c.depth == 2 {
      parent = matches(s, at: x.nameAt, length: x.nameLength, "cpus")
    }
    guard parent else { continue }
    if x.token == 1 && c.depth == 3 {
      cpu = x.nameLength > 4 && big(s, p: x.nameAt, n: 4) == 0x6370_7540
      id = nil
      enabled = true
      nodeModes = nil
      nodeExtensions = false
      nodePresence = (0, 0, 0)
    }
    if x.token == 3 {
      func prop(_ name: StaticString) -> Bool {
        matches(s, at: x.nameAt, length: x.nameLength, name)
      }
      if c.depth == 2 && prop("#address-cells") {
        guard x.valueLength == 4 else { return false }
        addressCells = big(s, p: x.valueAt, n: 4)
        guard addressCells == 1 || addressCells == 2 else { return false }
      } else if c.depth == 3 && cpu {
        if prop("reg") {
          guard id == nil, addressCells != 0, x.valueLength == addressCells * 4 else {
            return false
          }
          id = big(s, p: x.valueAt, n: x.valueLength)
        } else if prop("status") {
          enabled = matches(s, at: x.valueAt, length: x.valueLength, "okay", cstring: true)
        } else if prop("mmu-type") {
          guard nodeModes == nil else { return false }
          func mode(_ name: StaticString) -> Bool {
            matches(s, at: x.valueAt, length: x.valueLength, name, cstring: true)
          }
          // Bit 0 Sv39, bit 1 Sv48, bit 2 Sv57; zero for a hart without paging.
          nodeModes = mode("riscv,sv57") ? 7 : mode("riscv,sv48") ? 3 : mode("riscv,sv39") ? 1 : 0
        } else if prop("riscv,isa-extensions") {
          guard !nodeExtensions, x.valueLength != 0 else { return false }
          nodeExtensions = true
          let end = x.valueAt + x.valueLength
          var at = x.valueAt
          while at < end {
            let stop = nul(s, p: at, limit: end)
            guard stop < end, stop > at else { return false }
            let length = stop - at
            let start = at
            func named(_ name: StaticString) -> Bool {
              matches(s, at: start, length: length, name)
            }
            _ = markNamedRV64Extension(&nodePresence, named)
            at = stop + 1
          }
        }
      }
    }
    if x.token == 2 {
      if c.depth == 2 && cpu {
        cpu = false
        if enabled, id == hardwareID {
          guard !matched else { return false }
          matched = true
          found = nodeExtensions && nodeModes != nil
          modes = nodeModes
          extensions = nodeExtensions
          presence = nodePresence
        }
      } else if c.depth == 1 {
        parent = false
      }
    }
  }
  guard matched, found, extensions, let modes else { return false }
  if modes & 1 != 0 {
    markRV64Extension(&presence, rv64Sv39)
    markRV64Extension(&presence, rv64Svbare)
  }
  words[0] = 1
  words[1] = presence.0
  words[2] = presence.1
  words[3] = presence.2
  words[4] = sbiVersion
  words[5] = modes >> 1
  words[6] = vlenb
  return true
}
