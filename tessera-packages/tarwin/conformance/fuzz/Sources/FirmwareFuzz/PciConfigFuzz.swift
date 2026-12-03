import FuzzCore
import TarwinDevice
import TarwinFirmware

/// One PCI function as the harness models it: 1,024 configuration words,
/// each with the bits a write can change. The status half of word 1 clears
/// the bits written as one. Every access is recorded and judged as it
/// happens.
struct PciFuzzFunction: PciEnumerationAccess {
  var words: [UInt32]
  var writable: [UInt32]
  let segment: UInt16
  let requester: UInt16
  /// Registers whose value changes on every read: a device that is being
  /// removed, or one built to confuse enumeration.
  var unstable: [Int: UInt32] = [:]
  let initial: [UInt32]
  var reads = 0
  var violations: Set<String> = []
  var acsWrites: [(offset: UInt32, value: UInt32)] = []

  init(words: [UInt32], writable: [UInt32], segment: UInt16, requester: UInt16) {
    self.words = words
    self.writable = writable
    self.segment = segment
    self.requester = requester
    initial = words
  }

  var header: UInt32 { (initial[3] >> 16) & 0x7f }
  var barCount: Int { header == 0 ? 6 : header == 1 ? 2 : 0 }

  private mutating func admit(_ segment: UInt16, _ requester: UInt16, _ offset: UInt32) -> Bool {
    if segment != self.segment || requester != self.requester { violations.insert("access-to-other-function") }
    if offset >= 4096 {
      violations.insert("access-outside-configuration-space")
      return false
    }
    if offset & 3 != 0 {
      violations.insert("access-misaligned")
      return false
    }
    return true
  }

  mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    reads += 1
    if reads > 4096 { violations.insert("reads-unbounded") }
    guard admit(segment, requester, offset) else { return 0xffff_ffff }
    let index = Int(offset / 4)
    if let step = unstable[index] { words[index] = words[index] &+ step }
    return words[index]
  }

  mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {
    guard admit(segment, requester, offset) else { return }
    let index = Int(offset / 4)
    if index == 1 {
      // Command: only the two decode enables may change. Status: writing a
      // one clears an event the driver has not seen.
      if (value ^ initial[1]) & 0xffff & ~UInt32(3) != 0 { violations.insert("command-bits-changed") }
      if value >> 16 & words[1] >> 16 != 0 { violations.insert("status-cleared") }
      words[1] = words[1] & ~(writable[1] & 0xffff) | value & writable[1] & 0xffff
      words[1] &= ~(value & 0xffff_0000)
      return
    }
    if index >= 4, index < 4 + barCount {
      if value != 0xffff_ffff, value != initial[index] { violations.insert("bar-written-with-other-value") }
      // An aperture must not move while the function decodes it.
      if value != initial[index], words[1] & 3 != 0 { violations.insert("bar-sized-while-decoding") }
    } else if index >= 0x41, words[index - 1] & 0xffff == 0x000d {
      acsWrites.append((offset, value))
    } else {
      violations.insert("wrote-other-register")
    }
    words[index] = words[index] & ~writable[index] | value & writable[index]
  }
}

/// Malformed-input harness for PCI enumeration (Tarwin section 19.1): what
/// the kernel does with the configuration space of a function it has not
/// seen before, which hot-plug makes an input from outside the machine.
///
/// Input: a flag byte, the header type, command and status, six base
/// address registers each as a value and a writable mask, a capability
/// list, an extended capability list, then raw word patches. A second case
/// gives `pciIsolationGroups` a list of functions.
public enum PciConfigFuzz: FuzzTarget {
  public static let name = "pci-config"
  public static let surface = "pci-configuration-space"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "access-to-other-function", "access-outside-configuration-space", "access-misaligned",
    "reads-unbounded", "command-bits-changed", "status-cleared", "bar-written-with-other-value",
    "bar-sized-while-decoding", "wrote-other-register", "register-not-restored",
    "aperture-unsound", "apertures-differ", "header-fields-differ", "capabilities-differ",
    "acs-differs", "acs-enabled-unimplemented-control", "groups-unsound",
    "unisolated-functions-separated",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var r = FuzzBytes(input)
    let flags = r.u8()
    return flags & 0x80 != 0 ? groups(&r) : probe(flags, &r)
  }

  // MARK: One function

  static func probe(_ flags: UInt8, _ r: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "probe")
    var words = [UInt32](repeating: 0, count: 1024)
    var writable = [UInt32](repeating: 0, count: 1024)
    let headerType = r.u8()
    let header = UInt32(headerType & 0x7f)
    let command = UInt32(r.u16())
    let status = UInt32(r.u16())
    words[0] = 0x1234_1af4
    words[1] = status << 16 | command
    writable[1] = 0x0000_07ff
    words[3] = UInt32(headerType) << 16
    let barCount = header == 0 ? 6 : header == 1 ? 2 : 0
    var upper = false
    for i in 0..<6 {
      let value = r.u32()
      var mask = r.u32()
      // The low bits of a base address register are its type, read-only.
      mask &= value & 1 != 0 ? ~UInt32(3) : ~UInt32(0xf)
      guard i < barCount else { continue }
      // A 64-bit register's upper half is a plain address word.
      if upper { mask = value & 1 == 0 ? 0xffff_ffff : mask | r.u32() }
      writable[4 + i] = mask
      words[4 + i] = upper ? value & mask : value & mask | value & (value & 1 != 0 ? 3 : 0xf)
      upper = !upper && words[4 + i] & 7 == 4
    }
    if header == 0 { words[11] = r.u32() } else { _ = r.u32() }
    let secondary = r.u8()
    if header == 1 { words[6] = UInt32(secondary) << 8 }
    let pin = r.u8()
    words[15] = UInt32(pin) << 8
    words[13] = UInt32(r.u8())
    for _ in 0..<Int(r.u8() % 8) {
      let at = Int(r.u8()) / 4
      let word = r.u32()
      if at >= 16 { words[at] = word }
    }
    for _ in 0..<Int(r.u8() % 8) {
      let at = 0x40 + Int(r.u16()) % (1024 - 0x40)
      words[at] = r.u32()
      let next = r.u32()
      let mask = r.u32() & 0xffff_0000
      if at + 1 < 1024 {
        words[at + 1] = next
        writable[at + 1] = mask
      }
    }
    var function = PciFuzzFunction(
      words: words, writable: writable, segment: UInt16(flags & 3),
      requester: UInt16(r.u8()) << 8 | UInt16(r.u8()))
    var stable = true
    if flags & 0x40 != 0 {
      for _ in 0..<Int(1 + r.u8() % 4) {
        function.unstable[4 + Int(r.u16()) % 1020] = r.u32() | 1
        stable = false
      }
    }
    let identity = PciFunction(
      bus: UInt32(function.requester >> 8), device: UInt32(function.requester >> 3 & 31),
      functionNumber: UInt32(function.requester & 7), identity: words[0], classRevision: 0, parent: -1)
    let evidence = probePciFunction(identity, segment: function.segment, access: &function)
    for violation in function.violations {
      // What a register "was" has no meaning once it changes by itself.
      if !stable, violation.hasPrefix("bar-") { continue }
      e.fail(violation)
    }
    e.edge("header:\(min(header, 3))")
    e.edge("apertures:\(evidence.bars.count)")
    e.edge("port:\(evidence.portType)")
    if !stable { e.edge("unstable") }

    // Whatever the device answered, an aperture is a power of two of at
    // least sixteen bytes, aligned to its size, inside the address space.
    for bar in evidence.bars {
      let size = bar.range.length
      e.require(
        Int(bar.index) < barCount && size >= 16 && size & (size &- 1) == 0
          && bar.range.base & (size - 1) == 0 && bar.range.base != 0
          && !bar.range.base.addingReportingOverflow(size - 1).overflow, "aperture-unsound")
    }
    guard stable else { return e }
    for write in function.acsWrites {
      let implemented = function.initial[Int(write.offset / 4)] & 0xffff
      e.require(write.value >> 16 & ~implemented == 0, "acs-enabled-unimplemented-control")
    }

    // A function that keeps what it is told ends as it began, apart from
    // the isolation controls enumeration is there to switch on.
    for index in 0..<1024 where function.words[index] != function.initial[index] {
      let acs = index >= 0x41 && function.initial[index - 1] & 0xffff == 0x000d
      e.require(acs, "register-not-restored")
    }

    // The apertures, from the registers and their writable bits.
    var expected: [PciMemoryBar] = []
    var index = 0
    while index < barCount {
      let low = words[4 + index]
      let kind = low >> 1 & 3
      if low & 1 != 0 || kind == 1 || kind == 3 {
        index += 1
        continue
      }
      let wide = kind == 2
      if wide, index + 1 >= barCount { break }
      var mask = UInt64(writable[4 + index]) | 0xffff_ffff_0000_0000
      var base = UInt64(low & ~UInt32(0xf))
      if wide {
        mask = UInt64(writable[4 + index]) | UInt64(writable[5 + index]) << 32
        base |= UInt64(words[5 + index]) << 32
      }
      let implemented = wide ? mask != 0 : writable[4 + index] != 0
      let size = ~mask &+ 1
      if implemented, size >= 16, size & (size &- 1) == 0, base != 0, base & (size - 1) == 0 {
        expected.append(
          PciMemoryBar(
            index: UInt8(index), range: DeviceRange(base: base, length: size), prefetchable: low & 8 != 0))
      }
      index += wide ? 2 : 1
    }
    e.require(evidence.bars == expected, "apertures-differ")
    e.require(
      evidence.isBridge == (header == 1) && evidence.secondaryBus == (header == 1 ? secondary : nil)
        && evidence.interruptPin == (header <= 1 && (1...4).contains(pin) ? pin : 0)
        && evidence.subsystem == (header == 0 ? words[11] : 0), "header-fields-differ")

    // The capability list, followed with a visited set so a loop ends.
    var power: [UInt32] = []
    var express: [UInt32] = []
    if status & 0x10 != 0, status != 0xffff {
      var seen = Set<Int>()
      var pointer = Int(words[13] & 0xfc)
      while pointer >= 0x40, seen.insert(pointer).inserted {
        let word = words[pointer / 4]
        if word == 0xffff_ffff { break }
        if word & 0xff == 0x01 { power.append(word >> 16) }
        if word & 0xff == 0x10 { express.append(word >> 20 & 0xf) }
        pointer = Int(word >> 8 & 0xfc)
      }
    }
    e.edge("power-capabilities:\(min(power.count, 2))")
    if power.count <= 1, express.count <= 1 {
      var states = DevicePowerState.d0.bit
      var wake = false
      if let capabilities = power.first {
        states |= DevicePowerState.d3hot.bit
        if capabilities & (1 << 9) != 0 { states |= DevicePowerState.d1.bit }
        if capabilities & (1 << 10) != 0 { states |= DevicePowerState.d2.bit }
        wake = capabilities >> 11 != 0
      }
      let port: PciPortType
      switch express.first {
      case nil: port = .conventional
      case 0?: port = .endpoint
      case 1?: port = .legacyEndpoint
      case 4?: port = .rootPort
      case 5?: port = .upstreamPort
      case 6?: port = .downstreamPort
      case 7?: port = .pcieToPciBridge
      case 8?: port = .pciToPcieBridge
      case 9?: port = .rootComplexEndpoint
      default: port = .other
      }
      e.require(
        evidence.powerStates == states && evidence.wakeCapable == wake && evidence.portType == port,
        "capabilities-differ")

      // Access control services. The extended list is evidence only when
      // all of it can be read: every header has an identifier, every link
      // is an aligned offset in the extended space that was not visited,
      // the list ends within the 64 capabilities the kernel keeps, and each
      // isolation capability (ACS, ATS, PRI, PASID) has room for its first
      // two registers. A list that fails any of this hides what follows
      // it, so it gives no assurance and nothing in it is written.
      var found: Int?
      var several = false
      var sound = true
      if !express.isEmpty, words[0x100 / 4] != 0xffff_ffff, words[0x100 / 4] != 0 {
        var seen = Set<Int>()
        var offset = 0x100
        var ended = false
        for _ in 0..<64 {
          guard offset >= 0x100, offset <= 0xffc, offset & 3 == 0, seen.insert(offset).inserted
          else { break }
          let word = words[offset / 4]
          let identifier = word & 0xffff
          guard word != 0, identifier != 0, identifier != 0xffff else { break }
          if [0x000d, 0x000f, 0x0013, 0x001b].contains(identifier) {
            guard offset <= 0xff8 else { break }
            if identifier == 0x000d {
              several = found != nil
              if found == nil { found = offset }
            }
          }
          offset = Int(word >> 20 & 0xfff)
          if offset == 0 {
            ended = true
            break
          }
        }
        sound = ended
      }
      e.edge("extended-list:\(sound ? "sound" : "unsound")")
      if sound, several {
        // A function has one such capability; which of several counts is
        // not the specification's to say.
        e.edge("acs:several")
      } else if sound, let found {
        let capability = UInt16(truncatingIfNeeded: words[found / 4 + 1])
        e.edge("acs:present")
        e.require(
          evidence.acsCapability == capability
            && evidence.acsControl == UInt16(truncatingIfNeeded: function.words[found / 4 + 1] >> 16),
          "acs-differs")
        // Each isolation control the function implements and accepts is on.
        let accepted = UInt16(truncatingIfNeeded: writable[found / 4 + 1] >> 16)
        let wanted = capability & PciAcs.enabled & accepted
        e.require(evidence.acsControl & wanted == wanted, "acs-differs")
      } else {
        e.require(evidence.acsCapability == nil && evidence.acsControl == 0, "acs-differs")
        e.require(function.acsWrites.isEmpty, "acs-differs")
      }
    }
    return e
  }

  // MARK: Isolation groups

  static func groups(_ r: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "groups")
    var functions: [PciFunctionEvidence] = []
    let kinds: [PciPortType] = [
      .conventional, .endpoint, .legacyEndpoint, .rootComplexEndpoint, .rootPort, .upstreamPort,
      .downstreamPort, .pcieToPciBridge, .pciToPcieBridge, .other,
    ]
    let count = Int(r.u8() % 24)
    for index in 0..<count {
      let place = r.u16()
      let shape = r.u8()
      let link = r.u8()
      // A walk lists a bridge before what is behind it.
      let parent = index == 0 || link >= 0xf0 ? -1 : Int(link) % index
      let acs = r.u16()
      functions.append(
        PciFunctionEvidence(
          function: PciFunction(
            bus: UInt32(place >> 8 & 3), device: UInt32(place >> 3 & 3), functionNumber: UInt32(place & 3),
            identity: 0, classRevision: 0, parent: parent),
          segment: 0, isBridge: shape & 0x40 != 0, portType: kinds[Int(shape & 0x0f) % kinds.count],
          acsCapability: shape & 0x80 != 0 ? acs & 0x7f : nil, acsControl: acs >> 8))
    }
    var aliases: [(UInt16, UInt16)] = []
    for _ in 0..<Int(r.u8() % 4) { aliases.append((r.u16() & 0x3ff, r.u16() & 0x3ff)) }
    let groups = pciIsolationGroups(functions, aliases: aliases)
    e.edge("functions:\(min(count, 4))")
    guard groups.count == count else {
      e.fail("groups-unsound")
      return e
    }
    for (index, group) in groups.enumerated() {
      e.require(group >= 0 && group <= index && groups[group] == group, "groups-unsound")
    }
    e.edge("groups:\(min(Set(groups).count, 4))")
    // Without access control services nothing separates a function from the
    // bridge above it or from the other functions of its device.
    for (index, evidence) in functions.enumerated() {
      let above = evidence.function.parent
      // An upstream port only forwards; every other bridge has to enforce.
      if above >= 0, functions[above].acsCapability == nil, functions[above].portType != .upstreamPort {
        e.require(groups[index] == groups[above], "unisolated-functions-separated")
      }
      for (other, sibling) in functions.enumerated() where other < index {
        if sibling.requester >> 3 == evidence.requester >> 3, sibling.acsCapability == nil,
          evidence.acsCapability == nil
        {
          e.require(groups[index] == groups[other], "unisolated-functions-separated")
        }
      }
    }
    for (a, b) in aliases {
      // The last function with a requester is the one that answers to it.
      if let x = functions.lastIndex(where: { $0.requester == a }),
        let y = functions.lastIndex(where: { $0.requester == b })
      {
        e.require(groups[x] == groups[y], "unisolated-functions-separated")
      }
    }
    return e
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    func function(
      flags: UInt8 = 0, header: UInt8 = 0, command: UInt16 = 0x0007, status: UInt16 = 0x0010,
      bars: [(UInt32, UInt32)] = [], pointer: UInt8 = 0x40, low: [(UInt8, UInt32)] = [],
      high: [(UInt16, UInt32, UInt32, UInt32)] = [], unstable: [(UInt16, UInt32)] = []
    ) -> [UInt8] {
      var w = FuzzWriter()
      w.u8(flags)
      w.u8(header)
      w.u16(command)
      w.u16(status)
      for i in 0..<6 {
        w.u32(i < bars.count ? bars[i].0 : 0)
        w.u32(i < bars.count ? bars[i].1 : 0)
      }
      w.u32(0x1100_1af4)
      w.u8(2)
      w.u8(1)
      w.u8(pointer)
      w.u8(UInt8(low.count))
      for (at, word) in low {
        w.u8(at)
        w.u32(word)
      }
      w.u8(UInt8(high.count))
      for (at, word, next, mask) in high {
        w.u16(at / 4 - 0x40)
        w.u32(word)
        w.u32(next)
        w.u32(mask)
      }
      w.u8(0x01)
      w.u8(0x08)
      if flags & 0x40 != 0 {
        w.u8(UInt8(unstable.count - 1))
        for (at, step) in unstable {
          w.u16(at)
          w.u32(step)
        }
      }
      return w.bytes
    }
    let memory32: (UInt32, UInt32) = (0xfe00_0000, 0xffff_f000)
    let memory64: [(UInt32, UInt32)] = [(0x0000_000c, 0xc000_0000), (0x0000_0008, 0xffff_ffff)]
    // An endpoint with a 32-bit and a 64-bit aperture, power management,
    // PCI Express and access control services.
    out.append(
      function(
        bars: [memory32] + memory64 + [(0x0000_c001, 0xffff_ff00)],
        low: [(0x40, 0x7e03_5001), (0x50, 0x0002_0010)],
        high: [(0x100, 0x1401_000d, 0x0000_001f, 0x001f_0000)]))
    // A root port: a bridge with two registers and a secondary bus.
    out.append(
      function(
        header: 1, bars: [memory32], low: [(0x40, 0x0042_0010)],
        high: [(0x100, 0x0001_000d, 0x0000_005d, 0x005d_0000)]))
    // Capability lists that loop, point below 0x40 and point at themselves.
    out.append(function(low: [(0x40, 0x0000_5001), (0x50, 0x0000_4010)]))
    out.append(function(low: [(0x40, 0x0000_4001)]))
    out.append(function(pointer: 0x20))
    // Extended capabilities that loop, and one in the last word of the space.
    out.append(
      function(
        low: [(0x40, 0x0002_0010)],
        high: [(0x100, 0x2001_0001, 0, 0), (0x200, 0x1001_0002, 0, 0)]))
    out.append(
      function(
        low: [(0x40, 0x0002_0010)],
        high: [(0x100, 0xffc1_0001, 0, 0), (0xffc, 0x0001_000d, 0, 0)]))
    // Base address registers: a 64-bit one in the last slot, holes in the
    // writable bits, an address that is not aligned to the size, all ones.
    out.append(function(bars: [(0, 0), (0, 0), (0, 0), (0, 0), (0, 0), (0xfe00_0004, 0xffff_0000)]))
    out.append(function(bars: [(0xfe00_0000, 0xff0f_f000), (0xfe10_0000, 0x0000_f000)]))
    out.append(function(bars: [(0xffff_fff0, 0xffff_fff0), (0x0000_0002, 0xffff_f000), (0x6, 0xffff_0000)]))
    out.append(function(bars: [(0x0000_0004, 0x0000_0000), (0xffff_ffff, 0x8000_0000)]))
    // A header type that is neither, and a function that is not there.
    out.append(function(header: 2, bars: [memory32]))
    out.append(function(header: 0xff, command: 0xffff, status: 0xffff))
    // Registers that change under the walk.
    out.append(
      function(
        flags: 0x40, bars: [memory32], low: [(0x40, 0x0000_4001)],
        unstable: [(12, 0x0100), (0, 0x1000), (0x3c, 0x10)]))
    out.append(
      function(
        flags: 0x40, low: [(0x40, 0x0002_0010)], high: [(0x100, 0x1001_0001, 0, 0)],
        unstable: [(0x3c, 0x0010_0000)]))

    // Isolation groups: a root port with a two-function device below it,
    // with and without access control, and aliases.
    func group(_ members: [(UInt16, UInt8, UInt8, UInt16)], aliases: [(UInt16, UInt16)] = []) -> [UInt8] {
      var w = FuzzWriter()
      w.u8(0x80)
      w.u8(UInt8(members.count))
      for (place, shape, link, acs) in members {
        w.u16(place)
        w.u8(shape)
        w.u8(link)
        w.u16(acs)
      }
      w.u8(UInt8(aliases.count))
      for (a, b) in aliases {
        w.u16(a)
        w.u16(b)
      }
      return w.bytes
    }
    out.append(group([(0x000, 0xc4, 0, 0x1d1d), (0x100, 0x01, 0, 0), (0x101, 0x01, 0, 0)]))
    out.append(group([(0x000, 0x44, 0, 0), (0x100, 0x81, 0, 0x1c1c), (0x101, 0x81, 0, 0x1c1c)]))
    out.append(
      group(
        [(0x000, 0xc4, 0, 0x1d1d), (0x100, 0x47, 0, 0), (0x200, 0x00, 1, 0), (0x208, 0x00, 1, 0)],
        aliases: [(0x200, 0x100), (0x3ff, 0x000)]))
    out.append(group([(0x000, 0x00, 0xf1, 0), (0x008, 0x00, 0xf3, 0), (0x008, 0x81, 0xf0, 0x1c00)]))
    return out
  }
}
