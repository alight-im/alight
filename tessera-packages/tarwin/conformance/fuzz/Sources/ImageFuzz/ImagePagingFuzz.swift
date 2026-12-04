import FuzzCore
import TarwinLoader
import TarwinSecurity

/// Malformed-input harness for code-page verification after an image or a
/// sealed code object has been loaded (Tarwin sections 7.4 and 25.3 rule 2,
/// and the section 34.1 loader suite's tampered pages after load).
///
/// Byte 0 picks the surface:
///
///   0  one `PageIntegrity` check over a BLAKE3 test-vector image stream,
///      with hostile geometry, roots, chunk order, proof shape and content
///   1  one sealed compile-service code object whose pager is offered
///      correct, reordered, incomplete, corrupted and forged page proofs
///
/// The content is the BLAKE3 reference input (byte i = i mod 251), and the
/// roots are the published BLAKE3 test-vector roots rather than values the
/// implementation reports about itself. The oracle is an independent state
/// machine: exactly the next chunk's complete, untampered proof may be
/// accepted; every other proof poisons the page, and a poisoned or complete
/// page never accepts again.
public enum ImagePagingFuzz: FuzzTarget {
  public static let name = "image-paging"
  public static let surface = "image-page-integrity"
  public static let maximumInputBytes = 160
  public static let failureVocabulary = [
    "integrity-geometry-differs", "integrity-accept-differs", "integrity-state-differs",
    "integrity-verified-early", "integrity-late-accept", "proof-construction-differs",
    "sealed-fixture-refused", "sealed-result-differs", "sealed-state-differs",
    "sealed-proof-call-differs", "sealed-object-state-not-terminal",
  ]

  static let sizes: [UInt64] = [4097, 8192, 16384]

  /// BLAKE3 1.8.2 test_vectors/test_vectors.json, unkeyed hash, length 4097.
  static var root4097: BlakeCv { BlakeCv(
    w0: 0xb352_409b, w1: 0xc85f_1c8f, w2: 0x7aff_f9b1, w3: 0xd27c_b2c7,
    w4: 0x3d7b_4842, w5: 0xc915_0d89, w6: 0xb825_1c6a, w7: 0x95b9_0faa) }
  /// The same vector, length 8192. The published digest bytes are these
  /// little-endian chaining-value words in order.
  static var root8192: BlakeCv { BlakeCv(
    w0: 0x4892_e7aa, w1: 0x4ffe_8e4c, w2: 0x7dca_e219, w3: 0x468c_1d37,
    w4: 0x7410_fb7f, w5: 0x1a5a_8a8d, w6: 0x8f94_79e5, w7: 0x632a_8a71) }
  /// The same vector, length 16384.
  static var root16384: BlakeCv { BlakeCv(
    w0: 0x64d6_75f8, w1: 0x8589_e26d, w2: 0xee34_6f64, w3: 0x579a_be13,
    w4: 0xf715_d56f, w5: 0x260a_5b6b, w6: 0x3547_32bb, w7: 0xe4dd_1d04) }

  static func root(for size: UInt64) -> BlakeCv {
    switch size {
    case 4097: return root4097
    case 8192: return root8192
    default: return root16384
    }
  }

  static var zeroCv: BlakeCv { BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0) }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []

    func raw(
      _ size: UInt8, _ page: UInt8, _ offset: UInt8, _ root: UInt8, _ operations: [(UInt8, UInt8)]
    ) -> [UInt8] {
      var writer = FuzzWriter()
      for byte in [0, size, page, offset, root] as [UInt8] { writer.u8(byte) }
      for operation in operations {
        writer.u8(operation.0)
        writer.u8(operation.1)
      }
      return writer.bytes
    }

    // Complete pages on both page sizes and in the odd five-chunk tree.
    out.append(raw(0, 0, 0, 0, [(0, 0), (0, 0), (0, 0), (0, 0)]))
    out.append(raw(1, 0, 0, 0, [(0, 0), (0, 0), (0, 0), (0, 0)]))
    out.append(raw(2, 1, 0, 0, [(0, 0), (0, 0), (0, 0), (0, 0)]))
    // One wrong root and one invalid geometry.
    out.append(raw(0, 0, 0, 1, [(0, 0), (0, 0)]))
    out.append(raw(1, 2, 0, 0, [(0, 0)]))
    out.append(raw(1, 0, 3, 0, [(0, 0)]))
    out.append(raw(1, 0, 4, 0, [(0, 0)]))
    // Every proof defect, then operations after poisoning and completion.
    for defect in 1..<8 as Range<UInt8> {
      out.append(raw(0, 0, 0, 0, [(0, defect), (0, 0), (0, 0)]))
    }
    out.append(raw(0, 0, 0, 0, [(0, 8), (0, 0)]))
    out.append(raw(0, 0, 0, 0, [(0, 0), (0, 0), (0, 0), (0, 0), (0, 0)]))

    func sealed(_ architecture: UInt8, _ operations: [(UInt8, UInt8, UInt8)]) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(1)
      writer.u8(architecture)
      writer.u8(1)
      for operation in operations {
        writer.u8(operation.0)
        writer.u8(operation.1)
        writer.u8(operation.2)
      }
      return writer.bytes
    }
    out.append(sealed(1, [(0, 0, 0), (0, 1, 0), (0, 0, 0), (7, 3, 0)]))
    out.append(sealed(0, [(0, 0, 0)]))
    for defect in 1..<7 as Range<UInt8> {
      out.append(sealed(1, [(defect, 0, 0), (0, 0, 0), (0, 1, 0)]))
    }
    out.append(sealed(1, [(0, 0, 0), (0, 1, 0), (0, 0, 0)]))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 2 {
    case 0: return integrity(&bytes)
    default: return sealed(&bytes)
    }
  }

  // MARK: Reference-input BLAKE3 proofs

  enum AbsorbDefect {
    case none
    case longLength
    case shortLength
    case incomplete
  }

  struct ProofFactory {
    let size: UInt64
    let chunkCount: Int
    let leafCvs: [BlakeCv]
    let levels: [[BlakeCv]]

    init(size: UInt64) {
      self.size = size
      chunkCount = Int((size - 1) / 1024 + 1)
      var leaves: [BlakeCv] = []
      for chunk in 0..<chunkCount {
        let proof = Self.leaf(size: size, chunk: UInt64(chunk), corrupt: false, defect: .none)
        leaves.append(proof.chain)
      }
      leafCvs = leaves
      levels = Self.levels(leaves)
    }

    static func word(_ at: UInt64, _ end: UInt64, corruptAt: UInt64?) -> UInt32 {
      var result: UInt32 = 0
      for byte in 0..<4 {
        let position = at + UInt64(byte)
        if position < end {
          var value = UInt32(position % 251)
          if position == corruptAt { value ^= 1 }
          result |= value << UInt32(byte * 8)
        }
      }
      return result
    }

    static func words(_ at: UInt64, _ end: UInt64, corruptAt: UInt64?) -> BlakeCv {
      BlakeCv(
        w0: word(at, end, corruptAt: corruptAt),
        w1: word(at + 4, end, corruptAt: corruptAt),
        w2: word(at + 8, end, corruptAt: corruptAt),
        w3: word(at + 12, end, corruptAt: corruptAt),
        w4: word(at + 16, end, corruptAt: corruptAt),
        w5: word(at + 20, end, corruptAt: corruptAt),
        w6: word(at + 24, end, corruptAt: corruptAt),
        w7: word(at + 28, end, corruptAt: corruptAt))
    }

    static func leaf(
      size: UInt64, chunk: UInt64, corrupt: Bool, defect: AbsorbDefect
    ) -> ImageChunkProof {
      var proof = imageChunk(size, chunk)
      var offset = chunk * 1024
      let end = min(size, offset + 1024)
      let corruptAt = corrupt && offset < end ? offset : nil
      while !proof.hashed && !proof.failed {
        if defect == .incomplete && end - offset <= 64 { break }
        var length = min(UInt64(64), end - offset)
        switch defect {
        case .none, .incomplete: break
        case .longLength: length += 1
        case .shortLength: length = length > 0 ? length - 1 : 1
        }
        let block = BlakeBlock(
          low: words(offset, end, corruptAt: corruptAt),
          high: words(offset + 32, end, corruptAt: corruptAt))
        if !proof.absorb(block, UInt32(length)) { break }
        offset += min(UInt64(64), end - offset)
      }
      return proof
    }

    static func levels(_ leaves: [BlakeCv]) -> [[BlakeCv]] {
      var out = [leaves]
      var level = leaves
      while level.count > 1 {
        var next: [BlakeCv] = []
        var index = 0
        while index < level.count {
          if index + 1 < level.count {
            next.append(imageParentCv(level[index], level[index + 1]))
          } else {
            next.append(level[index])
          }
          index += 2
        }
        out.append(next)
        level = next
      }
      return out
    }

    static func siblings(for chunk: Int, levels: [[BlakeCv]]) -> [BlakeCv] {
      var out: [BlakeCv] = []
      var index = chunk
      for level in levels.dropLast() {
        if index & 1 == 0 {
          if index + 1 < level.count { out.append(level[index + 1]) }
        } else {
          out.append(level[index - 1])
        }
        index >>= 1
      }
      return out
    }

    func corruptedLevels(chunk: Int) -> [[BlakeCv]] {
      var leaves = leafCvs
      leaves[chunk] = Self.leaf(
        size: size, chunk: UInt64(chunk), corrupt: true, defect: .none).chain
      return Self.levels(leaves)
    }

    /// Build one offered proof. `variant` is the low three bits of the input's
    /// proof selector: zero correct, then leaf corruption, a missing sibling,
    /// reversed sibling order, a sibling after completion, a forged tree over
    /// corrupted content, a bad block length and an incomplete leaf hash.
    func proof(chunk: Int, variant: UInt8) -> ImageChunkProof {
      let corrupt = variant == 1 || variant == 5
      let defect: AbsorbDefect =
        switch variant {
        case 6: chunk & 1 == 0 ? .longLength : .shortLength
        case 7: .incomplete
        default: .none
        }
      var proof = Self.leaf(
        size: size, chunk: UInt64(chunk), corrupt: corrupt, defect: defect)
      let tree = variant == 5 ? corruptedLevels(chunk: chunk) : levels
      var siblings = Self.siblings(for: chunk, levels: tree)
      if variant == 2, !siblings.isEmpty { siblings.removeLast() }
      if variant == 3 { siblings.reverse() }
      for sibling in siblings { _ = proof.sibling(sibling) }
      if variant == 4 { _ = proof.sibling(zeroCv) }
      return proof
    }

    func proofIsSound(chunk: Int, variant: UInt8) -> Bool {
      guard chunk >= 0 && chunk < chunkCount else { return false }
      switch variant {
      case 0:
        return true
      case 2:
        // Dropping the last sibling changes nothing when the tree's shape
        // already gives this chunk no sibling to drop.
        return Self.siblings(for: chunk, levels: levels).isEmpty
      case 3:
        // Reordering is a defect only when it changes the proof offered.
        let siblings = Self.siblings(for: chunk, levels: levels)
        if siblings.count < 2 { return true }
        var reversed = siblings
        reversed.reverse()
        for index in siblings.indices where !siblings[index].matches(reversed[index]) { return false }
        return true
      default:
        return false
      }
    }
  }

  // MARK: One page integrity check

  static func integrity(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let size = sizes[Int(bytes.u8()) % sizes.count]
    let pageBytes = [UInt64(4096), 16384, 2048, 0][Int(bytes.u8()) % 4]
    let offsetMode = bytes.u8()
    let rootMode = bytes.u8()
    let factory = ProofFactory(size: size)

    let offset: UInt64
    switch offsetMode % 5 {
    case 0: offset = 0
    case 1:
      offset = pageBytes == 0 ? 1 : (size - 1) / pageBytes * pageBytes
    case 2: offset = pageBytes
    case 3: offset = 1
    default: offset = pageBytes == 0 ? size + 4096 : ((size + pageBytes - 1) / pageBytes) * pageBytes
    }

    let correctRoot = root(for: size)
    var constructed = true
    for chunk in 0..<factory.chunkCount {
      constructed = constructed && factory.proof(chunk: chunk, variant: 0).verifies(correctRoot)
    }
    let offeredRoot: BlakeCv
    switch rootMode % 4 {
    case 0: offeredRoot = correctRoot
    case 1: offeredRoot = zeroCv
    case 2: offeredRoot = root(for: size == 8192 ? 4097 : 8192)
    default:
      offeredRoot = BlakeCv(
        w0: correctRoot.w0 ^ 1, w1: correctRoot.w1, w2: correctRoot.w2,
        w3: correctRoot.w3, w4: correctRoot.w4, w5: correctRoot.w5,
        w6: correctRoot.w6, w7: correctRoot.w7)
    }

    var integrity = pageIntegrity(size, offset, pageBytes, offeredRoot)
    let geometrySound =
      (pageBytes == 4096 || pageBytes == 16384) && offset < size && offset % pageBytes == 0
    let first = offset / 1024
    let length = geometrySound ? min(pageBytes, size - offset) : 0
    let chunkCount = length == 0 ? 0 : (length - 1) / 1024 + 1
    let end = first + chunkCount

    var evaluation = FuzzEvaluation(
      outcome: "integrity:\(geometrySound):\(rootMode % 4 == 0)")
    evaluation.edge("integrity:geometry:\(geometrySound)")
    evaluation.edge("integrity:root:\(rootMode % 4)")
    evaluation.require(constructed, "proof-construction-differs")
    evaluation.require(integrity.failed == !geometrySound, "integrity-geometry-differs")
    evaluation.require(integrity.endChunk == end, "integrity-geometry-differs")

    var modelNext = first
    var modelFailed = !geometrySound
    let rootCorrect = rootMode % 4 == 0
    var steps = 0
    var accepts = 0
    while !bytes.exhausted && steps < 28 {
      steps += 1
      let operation = bytes.u8()
      let selector = bytes.u8()
      switch operation % 3 {
      case 0, 1:
        accepts += 1
        let wrongChunk = selector & 8 != 0
        let variant = selector & 7
        var chunk = Int(modelNext)
        if wrongChunk || chunk < 0 || chunk >= factory.chunkCount {
          let total = UInt64(factory.chunkCount)
          chunk = Int((UInt64(max(modelNext, 0)) + 1 + UInt64(selector >> 4)) % total)
          if wrongChunk, UInt64(chunk) == modelNext, factory.chunkCount > 1 {
            chunk = (chunk + 1) % factory.chunkCount
          }
        }
        let proof = factory.proof(chunk: chunk, variant: variant)
        let sound =
          factory.proofIsSound(chunk: chunk, variant: variant) && !wrongChunk && rootCorrect
        let mayAccept = !modelFailed && modelNext < end && UInt64(chunk) == modelNext
        let expected = mayAccept && sound
        let accepted = integrity.accept(proof)
        evaluation.require(accepted == expected, "integrity-accept-differs")
        evaluation.edge("integrity:accept:\(variant):\(accepted)")
        if wrongChunk { evaluation.edge("integrity:accept-wrong-chunk:\(accepted)") }
        if expected {
          modelNext += 1
        } else {
          modelFailed = true
        }
      default:
        evaluation.edge("integrity:query")
      }
      let modelVerified = !modelFailed && modelNext == end
      evaluation.require(integrity.nextChunk == modelNext, "integrity-state-differs")
      evaluation.require(integrity.failed == modelFailed, "integrity-state-differs")
      evaluation.require(integrity.verified() == modelVerified, "integrity-state-differs")
      evaluation.require(!(modelVerified && integrity.nextChunk > end), "integrity-late-accept")
    }
    let modelVerified = !modelFailed && modelNext == end
    evaluation.edge("integrity:verified:\(modelVerified)")
    evaluation.edge("integrity:poisoned:\(modelFailed)")
    evaluation.edge("integrity:accepts:\(min(accepts, 4))")
    evaluation.require(!(modelVerified && modelNext != end), "integrity-verified-early")
    evaluation.require(integrity.verified() == modelVerified, "integrity-state-differs")
    return evaluation
  }

  // MARK: Sealed compile-service code paging

  struct SealedFixture {
    var role: CompileServiceRole
    var proof: CompileServiceRoleProof
    var train: TarwinTrainVersion
  }

  static func sealedFixture() -> SealedFixture? {
    var role = CompileServiceRole()
    guard
      role.assign(
        process: 3, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false) == .assigned,
      let proof = role.proof(for: 3),
      let train = TarwinTrainVersion(year: 26, month: 12, week: 1)
    else { return nil }
    return SealedFixture(role: role, proof: proof, train: train)
  }

  static func sealed(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let architectureSelector = bytes.u8()
    let architecture: CpuArchitecture =
      switch architectureSelector % 3 {
      case 0: .aarch64
      case 1: .x64
      default: .rv64
      }
    let kind: SealedCodeKind = bytes.u8() % 2 == 0 ? .shippedTIR : .dynamicTIR
    let pageBytes = UInt64(architecture == .aarch64 ? 16384 : 4096)
    let pageCount = UInt64(architecture == .aarch64 ? 1 : 2)
    let size = pageBytes * pageCount
    let factory = ProofFactory(size: size)
    let chunksPerPage = Int(pageBytes / 1024)

    var evaluation = FuzzEvaluation(outcome: "sealed")
    guard let fixture = sealedFixture(),
      var object = SealedCodeObject(
        id: 9, kind: kind, architecture: architecture, pageCount: pageCount,
        creator: fixture.proof, role: fixture.role)
    else {
      evaluation.fail("sealed-fixture-refused")
      return evaluation
    }
    guard object.freeze(by: fixture.proof, role: fixture.role) == .frozen,
      object.seal(
        by: fixture.proof, role: fixture.role, train: fixture.train,
        digest: sealedCodeDigest(root(for: size)), verifyDeviceSignature: { _ in true }) == .sealed,
      object.state == .sealed
    else {
      evaluation.fail("sealed-fixture-refused")
      return evaluation
    }

    var invalid = false
    var steps = 0
    while !bytes.exhausted && steps < 20 {
      steps += 1
      let operation = bytes.u8()
      let pageSelector = bytes.u8()
      let selector = bytes.u8()
      let plan = operation % 8
      var page: UInt64
      if plan == 7 {
        page = pageCount + UInt64(pageSelector % 3)
      } else if pageSelector == 255 {
        page = .max
      } else {
        page = UInt64(pageSelector) % pageCount
      }
      let inside = page < pageCount
      let firstChunk = inside ? Int(page) * chunksPerPage : 0
      var chunks = inside ? Array(firstChunk..<(firstChunk + chunksPerPage)) : []
      var variantByPosition = [UInt8](repeating: 0, count: chunks.count)
      var sound = inside
      switch plan {
      case 0:
        break
      case 1:
        if !chunks.isEmpty { variantByPosition[0] = 1 }
        sound = false
      case 2:
        chunks.reverse()
        sound = false
      case 3:
        if !chunks.isEmpty { chunks.removeLast() }
        sound = false
      case 4:
        if !chunks.isEmpty { variantByPosition[0] = 5 }
        sound = false
      case 5:
        if !chunks.isEmpty { variantByPosition[0] = 4 }
        sound = false
      case 6:
        if pageCount > 1, inside {
          let other = Int((page + 1) % pageCount) * chunksPerPage
          chunks = Array(other..<(other + chunksPerPage))
        } else {
          chunks.reverse()
        }
        sound = false
      default:
        sound = false
      }
      if selector & 1 != 0, plan == 0 {
        // A hostile pager can reorder even an otherwise correct sequence.
        chunks.reverse()
        sound = false
      }

      var proveCalls = 0
      var acceptedDuringProof = 0
      let result = sealedCodePageIn(&object, page: page) { integrity in
        proveCalls += 1
        for (position, chunk) in chunks.enumerated() {
          let variant = variantByPosition[position]
          if integrity.accept(factory.proof(chunk: chunk, variant: variant)) {
            acceptedDuringProof += 1
          }
        }
      }

      let expected: NativeCodePageResult?
      if !inside {
        expected = nil
      } else if invalid {
        expected = .alreadyInvalid
      } else if sound {
        expected = .prepared
      } else {
        expected = .invalidated(.codeSignatureInvalid)
      }
      evaluation.require(result == expected, "sealed-result-differs")
      evaluation.edge("sealed:result:\(result.map { "\($0)" } ?? "nil")")
      evaluation.edge("sealed:plan:\(plan)")
      let expectProve = inside && !invalid
      evaluation.require((proveCalls == 1) == expectProve, "sealed-proof-call-differs")
      if sound && proveCalls == 1 {
        evaluation.require(acceptedDuringProof == chunksPerPage, "sealed-proof-call-differs")
      }
      if inside, !invalid, !sound { invalid = true }
      evaluation.require(object.state == (invalid ? .invalid : .sealed), "sealed-state-differs")
    }
    evaluation.edge("sealed:invalid:\(invalid)")
    if invalid {
      evaluation.require(object.state == .invalid, "sealed-object-state-not-terminal")
    }
    return evaluation
  }
}
