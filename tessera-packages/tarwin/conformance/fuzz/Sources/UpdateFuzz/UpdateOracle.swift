import FuzzCore
import TarwinBoot
import TarwinUpdate

// The harness's own reading of the update formats: SHA-256, the train
// manifest, the system image delta and the choice of update path. Nothing
// here calls the package under test.

private let roundConstants: [UInt32] = [
  0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
  0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
  0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
  0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
  0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
  0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
  0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
  0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
  0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
  0xc671_78f2,
]

extension UpdateFuzz {
  /// SHA-256 (FIPS 180-4), written out from the standard.
  static func sha256(_ message: [UInt8]) -> [UInt8] {
    var padded = message
    padded.append(0x80)
    while padded.count % 64 != 56 { padded.append(0) }
    let bits = UInt64(message.count) &* 8
    for index in 0..<8 { padded.append(UInt8(truncatingIfNeeded: bits >> (8 * UInt64(7 - index)))) }
    var state: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab,
      0x5be0_cd19,
    ]
    var schedule = [UInt32](repeating: 0, count: 64)
    padded.withUnsafeBufferPointer { input in
      schedule.withUnsafeMutableBufferPointer { w in
        var block = 0
        while block < input.count {
          for t in 0..<16 {
            let at = block + 4 * t
            w[t] =
              UInt32(input[at]) << 24 | UInt32(input[at + 1]) << 16 | UInt32(input[at + 2]) << 8
              | UInt32(input[at + 3])
          }
          for t in 16..<64 {
            let x = w[t - 15]
            let y = w[t - 2]
            let small0 = (x >> 7 | x << 25) ^ (x >> 18 | x << 14) ^ (x >> 3)
            let small1 = (y >> 17 | y << 15) ^ (y >> 19 | y << 13) ^ (y >> 10)
            w[t] = w[t - 16] &+ small0 &+ w[t - 7] &+ small1
          }
          var a = state[0]
          var b = state[1]
          var c = state[2]
          var d = state[3]
          var e = state[4]
          var f = state[5]
          var g = state[6]
          var h = state[7]
          for t in 0..<64 {
            let big1 = (e >> 6 | e << 26) ^ (e >> 11 | e << 21) ^ (e >> 25 | e << 7)
            let choose = (e & f) ^ (~e & g)
            let first = h &+ big1 &+ choose &+ roundConstants[t] &+ w[t]
            let big0 = (a >> 2 | a << 30) ^ (a >> 13 | a << 19) ^ (a >> 22 | a << 10)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let second = big0 &+ majority
            h = g
            g = f
            f = e
            e = d &+ first
            d = c
            c = b
            b = a
            a = first &+ second
          }
          state[0] &+= a
          state[1] &+= b
          state[2] &+= c
          state[3] &+= d
          state[4] &+= e
          state[5] &+= f
          state[6] &+= g
          state[7] &+= h
          block += 64
        }
      }
    }
    var out = [UInt8]()
    out.reserveCapacity(32)
    for word in state {
      for index in 0..<4 { out.append(UInt8(truncatingIfNeeded: word >> (8 * UInt32(3 - index)))) }
    }
    return out
  }

  static func digest(_ bytes: [UInt8]) -> Digest256 {
    precondition(bytes.count == 32)
    return bytes.withUnsafeBytes { Digest256($0, at: 0) }
  }

  static func bytes(_ digest: Digest256) -> [UInt8] { (0..<32).map { digest.byte($0) } }

  static func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<width where at + index < bytes.count {
      value |= UInt64(bytes[at + index]) << (8 * UInt64(index))
    }
    return value
  }

  static func put(_ bytes: inout [UInt8], _ value: UInt64, at: Int, width: Int) {
    for index in 0..<width where at + index < bytes.count {
      bytes[at + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index)))
    }
  }

  static func zero(_ bytes: [UInt8], _ range: Range<Int>) -> Bool {
    for index in range where bytes[index] != 0 { return false }
    return true
  }

  static let boundaries: [UInt64] = [
    0, 1, 2, 3, 4, 5, 6, 12, 13, 51, 52, 53, 95, 96, 97, 99, 100, 255, 256, 511, 512, 4095, 4096,
    4097, 4191, 4192, 4193, 8191, 8192, 8288, 0xffff, 0x10_0000, 0xffff_ffff, 0x1_0000_0000,
    0x000f_ffff_ffff_ffff, 0x0010_0000_0000_0000, 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000,
    0xffff_ffff_ffff_f000, 0xffff_ffff_ffff_fffe, 0xffff_ffff_ffff_ffff,
  ]

  /// One arbitrary word in one to nine input bytes.
  static func word(_ bytes: inout FuzzBytes) -> UInt64 {
    let tag = bytes.u8()
    switch tag >> 6 {
    case 0: return UInt64(tag & 0x3f)
    case 1: return UInt64(tag & 0x3f) << 8 | UInt64(bytes.u8())
    case 2: return boundaries[Int(tag & 0x3f) % boundaries.count]
    default: return bytes.u64()
    }
  }

  // MARK: Trains

  typealias Train = (year: UInt8, month: UInt8, week: UInt8)

  static func trainValid(_ train: Train) -> Bool {
    (1...99).contains(train.year) && (1...12).contains(train.month) && (1...5).contains(train.week)
  }

  static func ordinal(_ train: Train) -> UInt32 {
    UInt32(train.year) << 16 | UInt32(train.month) << 8 | UInt32(train.week)
  }

  /// The train `steps` releases after 26.11.1 in a calendar of four weeks a
  /// month, which is all the harness needs: an ascending sequence.
  static func train(_ steps: Int) -> Train {
    let weeks = 10 * 4 + steps
    return (UInt8(26 + weeks / 48), UInt8(1 + weeks / 4 % 12), UInt8(1 + weeks % 4))
  }

  static func version(_ train: Train) -> TarwinTrainVersion? {
    TarwinTrainVersion(year: train.year, month: train.month, week: train.week)
  }

  // MARK: The train manifest (decision UP-002)

  /// The fields a patch can aim at: offset and width.
  static let manifestFields: [(at: Int, width: Int)] = [
    (0, 4), (4, 1), (5, 1), (6, 2), (8, 1), (9, 1), (10, 1), (11, 1), (12, 1), (13, 1), (14, 1),
    (15, 1), (16, 8), (24, 8), (32, 8), (56, 8), (64, 8), (96, 8), (128, 8), (136, 8), (160, 8),
    (184, 8), (192, 8), (200, 8), (224, 8), (232, 1), (233, 1), (234, 1), (235, 3), (238, 3),
    (385, 3), (388, 4), (392, 8), (416, 8), (424, 1), (440, 8), (511, 1),
  ]

  static func manifest(
    flags: UInt8, window: [Train], securityVersion: UInt64, bootSetSize: UInt64,
    bootSetDigest: [UInt8], kernel: [UInt8], table: [UInt8], base: [UInt8], target: [UInt8],
    deltaSize: UInt64, deltaDigest: [UInt8], bootSignatureSize: UInt64,
    bootSignatureDigest: [UInt8], slot: UInt8
  ) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 512)
    out.replaceSubrange(0..<4, with: [0x54, 0x54, 0x52, 0x4e])
    out[4] = 3
    out[15] = slot
    out[5] = flags
    if let current = window.last {
      out[8] = current.year
      out[9] = current.month
      out[10] = current.week
    }
    out[11] = UInt8(truncatingIfNeeded: window.count)
    if window.count >= 2 {
      let previous = window[window.count - 2]
      out[12] = previous.year
      out[13] = previous.month
      out[14] = previous.week
    }
    put(&out, securityVersion, at: 16, width: 8)
    put(&out, bootSetSize, at: 24, width: 8)
    out.replaceSubrange(32..<64, with: bootSetDigest)
    out.replaceSubrange(64..<96, with: kernel)
    out.replaceSubrange(96..<128, with: table)
    out.replaceSubrange(128..<160, with: base)
    out.replaceSubrange(160..<192, with: target)
    put(&out, deltaSize, at: 192, width: 8)
    out.replaceSubrange(200..<232, with: deltaDigest)
    for (index, train) in window.prefix(52).enumerated() {
      out[232 + 3 * index] = train.year
      out[233 + 3 * index] = train.month
      out[234 + 3 * index] = train.week
    }
    put(&out, bootSignatureSize, at: 388, width: 4)
    out.replaceSubrange(392..<424, with: bootSignatureDigest)
    return out
  }

  static func manifestTrain(_ m: [UInt8], _ at: Int) -> Train { (m[at], m[at + 1], m[at + 2]) }

  /// The rule of the manifest layout that `m` breaks, or nil for a manifest
  /// that must be taken.
  static func manifestRule(_ m: [UInt8]) -> String? {
    guard m.count == 512 else { return "length" }
    guard Array(m[0..<4]) == [0x54, 0x54, 0x52, 0x4e], m[4] == 3 else { return "header" }
    guard m[5] & 0xf8 == 0 else { return "flags" }
    guard m[6] == 0, m[7] == 0, zero(m, 424..<512) else { return "reserved" }
    guard m[15] <= 1 else { return "slot" }
    guard trainValid(manifestTrain(m, 8)) else { return "train" }
    let count = Int(m[11])
    guard (1...52).contains(count) else { return "window" }
    var last: UInt32 = 0
    for index in 0..<52 {
      let entry = manifestTrain(m, 232 + 3 * index)
      if index < count {
        guard trainValid(entry), index == 0 || ordinal(entry) > last else { return "window" }
        last = ordinal(entry)
      } else if ordinal(entry) != 0 {
        return "window"
      }
    }
    guard last == ordinal(manifestTrain(m, 8)) else { return "window" }
    if count >= 2 {
      guard ordinal(manifestTrain(m, 12)) == ordinal(manifestTrain(m, 232 + 3 * (count - 2)))
      else { return "previous" }
    } else {
      guard ordinal(manifestTrain(m, 12)) == 0 else { return "previous" }
      // A first train has no previous kernel to be unchanged from.
      guard m[5] & 1 == 1 else { return "inconsistent" }
    }
    // Sizes and digests are never empty, a delta holds at least its header,
    // and it changes the snapshot it names.
    guard little(m, 24, 8) != 0, little(m, 192, 8) >= 96, little(m, 388, 4) != 0
    else { return "inconsistent" }
    for at in [32, 64, 96, 160, 200, 392] where zero(m, at..<(at + 32)) { return "inconsistent" }
    guard Array(m[128..<160]) != Array(m[160..<192]) else { return "inconsistent" }
    return nil
  }

  /// What is running, as the harness describes it.
  struct Running {
    var train: Train
    var slot: UInt8
    var kernel: [UInt8]
    var table: [UInt8]
    var softReboot: Bool
  }

  /// Section 29.2 and 29.3 for a sound manifest: 0 live activation, 1 soft
  /// reboot, 2 a reboot through firmware.
  static func path(_ m: [UInt8], _ running: Running) -> Int {
    if m[5] & 6 != 0 { return 2 }
    let count = Int(m[11])
    let unchanged = m[5] & 1 == 0
    if unchanged, count >= 2, ordinal(manifestTrain(m, 12)) == ordinal(running.train),
      Array(m[64..<96]) == running.kernel, Array(m[96..<128]) == running.table
    {
      return 0
    }
    // The new kernel takes a boot information block only from the 52 trains
    // ending at its own (section 33.4).
    var inside = false
    for index in 0..<count where ordinal(manifestTrain(m, 232 + 3 * index)) == ordinal(running.train) {
      inside = true
    }
    return running.softReboot && inside ? 1 : 2
  }

  static func pathNumber(_ path: UpdatePath) -> Int {
    switch path {
    case .liveActivation: return 0
    case .softReboot: return 1
    case .fullReboot: return 2
    }
  }

  static func runningSystem(_ running: Running) -> RunningSystem? {
    guard let train = version(running.train), let slot = BootSlot(rawValue: running.slot) else {
      return nil
    }
    return RunningSystem(
      train: train, slot: slot, kernelDigest: digest(running.kernel),
      systemCallTable: digest(running.table), softRebootAvailable: running.softReboot)
  }

  // MARK: The system image delta (decisions UP-003 and UP-018)

  static let deltaFields: [(at: Int, width: Int)] = [
    (0, 4), (4, 1), (5, 3), (8, 8), (16, 8), (40, 8), (48, 8), (56, 8), (80, 8), (88, 8),
  ]

  static func sector(_ fill: UInt8, _ tag: UInt64) -> [UInt8] {
    var out = [UInt8](repeating: fill, count: 4096)
    put(&out, tag, at: 0, width: 8)
    put(&out, tag ^ 0x5a5a_5a5a_5a5a_5a5a, at: 4088, width: 8)
    return out
  }

  static func delta(baseTail: UInt64, baseRoot: [UInt8], sectors: [[UInt8]], head: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 96)
    out.replaceSubrange(0..<4, with: [0x54, 0x44, 0x4c, 0x54])
    out[4] = 2
    put(&out, baseTail, at: 8, width: 8)
    out.replaceSubrange(16..<48, with: baseRoot)
    put(&out, baseTail &+ UInt64(head), at: 48, width: 8)
    out.replaceSubrange(56..<88, with: sha256(sectors[head]))
    put(&out, baseTail &+ UInt64(sectors.count), at: 88, width: 8)
    for sector in sectors { out += sector }
    return out
  }

  struct Extent {
    var baseTail: UInt64
    var baseRoot: [UInt8]
    var head: UInt64
    var targetRoot: [UInt8]
    var targetTail: UInt64

    /// Sectors 0 and 1 are the volume's anchors; a delta adds at least the
    /// head record, which is one of the sectors it adds.
    var rule: String? {
      guard baseTail >= 2, targetTail > baseTail else { return "extent" }
      guard head >= baseTail, head < targetTail else { return "head" }
      guard targetRoot != [UInt8](repeating: 0, count: 32), baseRoot != targetRoot else {
        return "roots"
      }
      return nil
    }

    var value: SystemDeltaExtent {
      SystemDeltaExtent(
        baseRoot: UpdateFuzz.digest(baseRoot), baseTail: baseTail,
        targetRoot: UpdateFuzz.digest(targetRoot), targetHead: head, targetTail: targetTail)
    }
  }

  static func extent(_ d: [UInt8]) -> Extent {
    Extent(
      baseTail: little(d, 8, 8), baseRoot: Array(d[16..<48]), head: little(d, 48, 8),
      targetRoot: Array(d[56..<88]), targetTail: little(d, 88, 8))
  }

  /// The rule of the delta stream that `d` breaks, or nil.
  static func deltaRule(_ d: [UInt8]) -> String? {
    guard d.count >= 96 else { return "length" }
    guard Array(d[0..<4]) == [0x54, 0x44, 0x4c, 0x54], d[4] == 2, zero(d, 5..<8) else {
      return "header"
    }
    let found = extent(d)
    if let rule = found.rule { return rule }
    let sectors = found.targetTail - found.baseTail
    guard sectors <= UInt64(d.count) / 4096, 96 + Int(sectors) * 4096 == d.count else {
      return "size"
    }
    let at = 96 + Int(found.head - found.baseTail) * 4096
    guard sha256(Array(d[at..<(at + 4096)])) == found.targetRoot else { return "head-hash" }
    return nil
  }
}
