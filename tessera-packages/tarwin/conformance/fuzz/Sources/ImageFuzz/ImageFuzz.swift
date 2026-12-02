import FuzzCore
import TarwinLoader

/// Malformed-input harness for image loading (Tarwin sections 7.1, 7.3 and
/// the section 34.1 loader suite's tampered images).
///
/// Input layout: byte 0 selects the parser and its flags, byte 1 the address
/// limit, the rest is the untrusted file content.
///
/// The oracle is an independent restatement of the section 7.1 profile: the
/// loader may refuse anything, but whatever it accepts must satisfy every
/// profile rule and every range it returns must lie inside the input.
public enum ImageFuzz: FuzzTarget {
  public static let name = "image"
  public static let surface = "image-loader"
  public static let maximumInputBytes = 2 + 16_384 + 2_048
  public static let failureVocabulary = [
    "accepted-foreign-machine", "accepted-non-profile-header", "accepted-forbidden-segment",
    "accepted-writable-executable", "accepted-misaligned-segment", "accepted-segment-outside-file",
    "accepted-segment-outside-address-space", "accepted-unmapped-entry", "range-outside-input",
    "accepted-missing-note", "finalizer-note-mismatch", "accepted-without-loader-records",
    "records-outside-section", "records-not-tiling", "der-range-outside-input",
    "der-nonminimal-length", "der-child-outside-parent", "certificate-range-outside-input",
    "base64-not-canonical", "base64-output-overrun", "scratch-count-disagrees",
  ]

  static let machines: [UInt16] = [ElfMachine.aarch64, ElfMachine.x64, ElfMachine.rv64]
  static let limits: [UInt64] = [0x10000, 0x4000, 0x4200, 1 << 47, .max, 0]

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    for (index, machine) in machines.enumerated() {
      let select = UInt8(index << 2)
      out.append([select | 0x20, 0] + profileImage(machine: machine, finalizer: false, sections: false))
      out.append([select | 0x30, 0] + profileImage(machine: machine, finalizer: true, sections: false))
    }
    out.append([0x24, 0] + profileImage(machine: ElfMachine.x64, finalizer: false, sections: true))
    out.append([0x64, 0] + profileImage(machine: ElfMachine.x64, finalizer: false, sections: true))
    // Wrong target for the file's machine: a valid image the loader must refuse.
    out.append([0x20, 0] + profileImage(machine: ElfMachine.x64, finalizer: false, sections: false))
    out.append([2, 0] + loaderRecordSection())
    out.append([3, 0] + certificateShapedDER())
    out.append([3, 0] + der(0x30, der(0x02, [1]) + der(0x04, [UInt8](repeating: 3, count: 200))))
    out.append([3, 1] + Array("{\"ed25519\":[\"AAAA\"],\"mldsa65\":[\"AAAA\"]}".utf8))
    out.append([3, 2] + Array("VGFyd2luIGtlcm5lbA==".utf8))
    out.append([3, 2] + Array("VGFyd2lu".utf8))
    out.append([0, 0])
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let control = reader.u8()
    let selector = reader.u8()
    let body = reader.rest()
    switch control & 3 {
    case 2: return records(body, selector)
    case 3: return encodings(body, selector)
    default: return image(body, control, selector)
    }
  }

  // MARK: ELF profile

  private static func le(_ b: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<width { value |= UInt64(b[at + i]) << UInt64(8 * i) }
    return value
  }

  private static func inside(_ range: Range<Int>?, _ count: Int) -> Bool {
    guard let range else { return true }
    return range.lowerBound >= 0 && range.upperBound <= count
  }

  private static func image(_ body: [UInt8], _ control: UInt8, _ selector: UInt8) -> FuzzEvaluation {
    let machine = machines[Int(control >> 2 & 3) % machines.count]
    let finalized = control & 0x10 != 0
    let requiresEntry = control & 0x20 != 0
    let requiresRecords = control & 0x40 != 0
    let limit = limits[Int(selector) % limits.count]
    let inspected = body.withUnsafeBytes {
      inspectELF(
        $0, target: machine, addressLimit: limit, finalized: finalized,
        requiresEntry: requiresEntry, requiresLoaderRecords: requiresRecords)
    }
    // The scratch sizing preflight walks the same file; it may be stricter
    // than structural inspection but can never size an image it rejects.
    let scratch = body.withUnsafeBytes {
      unsignedInspectionScratchCount(
        $0, machine: machine, addressLimit: limit, finalized: finalized,
        requiresEntry: requiresEntry)
    }
    guard let inspected else {
      var result = FuzzEvaluation(outcome: "image-refused")
      result.edge("refused-size:\(min(body.count / 64, 3))")
      if body.count >= 64 {
        result.edge("refused-magic:\(le(body, 0, 4) == 0x464c_457f)")
        result.edge("refused-machine:\(le(body, 18, 2) == UInt64(machine))")
        result.edge("refused-phnum:\(min(le(body, 56, 2), 4))")
      }
      return result
    }
    var result = FuzzEvaluation(outcome: "image-accepted")
    result.edge("machine:\(machine)")
    result.edge("finalized:\(finalized)")
    result.edge("entry-required:\(requiresEntry)")
    result.edge("records:\(inspected.loaderRecords != nil)")
    result.edge("sized:\(scratch != nil)")
    let size = body.count
    let page = imagePage(machine)

    // Header: ELF64, little-endian, ET_DYN, for exactly this machine.
    result.require(
      size >= 64 && le(body, 0, 4) == 0x464c_457f && body[4] == 2 && body[5] == 1
        && le(body, 16, 2) == 3,
      "accepted-non-profile-header")
    guard size >= 64 else { return result }
    result.require(le(body, 18, 2) == UInt64(machine), "accepted-foreign-machine")

    let headers = inspected.programHeaders
    result.require(inside(headers, size) && headers.count % 56 == 0, "range-outside-input")
    let notes = inspected.notes
    for range in [
      notes.buildID, notes.signature, notes.entitlements, notes.train, notes.target,
      notes.finalizer, notes.profile, inspected.loaderRecords,
    ] {
      result.require(inside(range, size), "range-outside-input")
    }
    result.require(
      notes.buildID != nil && notes.signature != nil && notes.entitlements != nil
        && notes.train != nil && notes.target != nil && notes.profile != nil,
      "accepted-missing-note")
    result.require((notes.finalizer != nil) == finalized, "finalizer-note-mismatch")
    result.require(!requiresRecords || inspected.loaderRecords != nil, "accepted-without-loader-records")

    guard inside(headers, size), headers.count % 56 == 0 else { return result }
    var entryMapped = false
    var loads = 0
    for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56) {
      let kind = le(body, at, 4)
      result.require(kind != 2 && kind != 3, "accepted-forbidden-segment")
      guard kind == 1 else { continue }
      loads += 1
      let flags = le(body, at + 4, 4)
      let offset = le(body, at + 8, 8)
      let address = le(body, at + 16, 8)
      let fileBytes = le(body, at + 32, 8)
      let memoryBytes = le(body, at + 40, 8)
      result.require(flags & 3 != 3, "accepted-writable-executable")
      result.require(page != 0 && address % page == 0, "accepted-misaligned-segment")
      let (fileEnd, fileWraps) = offset.addingReportingOverflow(fileBytes)
      result.require(
        !fileWraps && fileEnd <= UInt64(size) && fileBytes <= memoryBytes,
        "accepted-segment-outside-file")
      let (memoryEnd, memoryWraps) = address.addingReportingOverflow(memoryBytes)
      result.require(!memoryWraps && memoryEnd <= limit, "accepted-segment-outside-address-space")
      if flags & 1 != 0, inspected.entry >= address, inspected.entry - address < memoryBytes {
        entryMapped = true
      }
    }
    result.edge("loads:\(min(loads, 3))")
    result.require(loads > 0, "accepted-non-profile-header")
    result.require(entryMapped || (!requiresEntry && inspected.entry == 0), "accepted-unmapped-entry")
    return result
  }

  // MARK: loader records

  private static func records(_ body: [UInt8], _ selector: UInt8) -> FuzzEvaluation {
    let limit = [4096, 16_384, 1 << 47, UInt64.max, 0][Int(selector) % 5]
    let directory = body.withUnsafeBytes { inspectLoaderRecords($0, addressLimit: limit) }
    guard let directory else {
      var result = FuzzEvaluation(outcome: "records-refused")
      result.edge("refused-size:\(min(body.count / 48, 4))")
      if body.count >= 8 {
        result.edge("refused-magic:\(le(body, 0, 4) == 0x3144_4c54)")
        result.edge("refused-version:\(min(le(body, 4, 2), 3))")
      }
      return result
    }
    var result = FuzzEvaluation(outcome: "records-accepted")
    let kinds: [LoaderTableKind] = [
      .relative, .authenticated, .imports, .runtime, .dispatch, .tls, .gpu, .features,
    ]
    // The tables partition the section after the directory: in order, with
    // no gap, overlap or trailing bytes a later stage would never validate.
    var end: Int?
    for kind in kinds {
      let table = directory[kind]
      result.require(
        table.bytes.lowerBound >= 0 && table.bytes.upperBound <= body.count,
        "records-outside-section")
      if let end { result.require(table.bytes.lowerBound == end, "records-not-tiling") }
      end = table.bytes.upperBound
      result.edge("table:\(kind.rawValue):\(min(table.count, 3))")
    }
    let fields = directory[.dispatchFields]
    result.require(
      fields.bytes.lowerBound >= 0 && fields.bytes.upperBound <= body.count,
      "records-outside-section")
    result.edge("fields:\(min(fields.count, 2))")
    let last = fields.count == 0 ? end : fields.bytes.upperBound
    result.require(last == body.count, "records-not-tiling")
    return result
  }

  // MARK: certificate encodings

  private static func walk(
    _ element: DERElement, in bytes: UnsafeRawBufferPointer, depth: Int,
    result: inout FuzzEvaluation
  ) {
    let count = bytes.count
    result.require(
      element.encoded.lowerBound >= 0 && element.encoded.upperBound <= count
        && element.content.lowerBound >= element.encoded.lowerBound
        && element.content.upperBound == element.encoded.upperBound,
      "der-range-outside-input")
    // DER admits exactly one length encoding: the shortest.
    let header = element.content.lowerBound - element.encoded.lowerBound
    let length = element.content.count
    let minimal = length < 128 ? 2 : 2 + (Int.bitWidth - length.leadingZeroBitCount + 7) / 8
    result.require(header == minimal, "der-nonminimal-length")
    guard element.tag & 0x20 != 0, depth < 8 else { return }
    var children: [DERElement] = []
    let complete = element.children(in: bytes) { child in
      children.append(child)
      return children.count <= 64
    }
    result.edge("der-children:\(complete):\(min(children.count, 4))")
    for child in children {
      result.require(
        child.encoded.lowerBound >= element.content.lowerBound
          && child.encoded.upperBound <= element.content.upperBound,
        "der-child-outside-parent")
      walk(child, in: bytes, depth: depth + 1, result: &result)
    }
  }

  private static func base64(_ data: [UInt8]) -> [UInt8] {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    var out: [UInt8] = []
    var at = 0
    while at < data.count {
      let a = UInt32(data[at])
      let b = at + 1 < data.count ? UInt32(data[at + 1]) : 0
      let c = at + 2 < data.count ? UInt32(data[at + 2]) : 0
      let group = a << 16 | b << 8 | c
      out.append(alphabet[Int(group >> 18 & 63)])
      out.append(alphabet[Int(group >> 12 & 63)])
      out.append(at + 1 < data.count ? alphabet[Int(group >> 6 & 63)] : 61)
      out.append(at + 2 < data.count ? alphabet[Int(group & 63)] : 61)
      at += 3
    }
    return out
  }

  private static func encodings(_ body: [UInt8], _ selector: UInt8) -> FuzzEvaluation {
    switch selector % 3 {
    case 1:
      let chain = body.withUnsafeBytes { CertificateChainJSON($0) }
      guard let chain else { return FuzzEvaluation(outcome: "chain-refused") }
      var result = FuzzEvaluation(outcome: "chain-accepted")
      for range in [
        chain.ed25519Certificates, chain.mldsa65Certificates, chain.ed25519Leaf,
        chain.ed25519Root, chain.mldsa65Leaf, chain.mldsa65Root,
      ] {
        result.require(inside(range, body.count), "certificate-range-outside-input")
      }
      return result
    case 2:
      // Canonical base64 has exactly one text per byte string, so a decode
      // the loader accepts must re-encode to the very bytes it was given.
      let guardBytes = 8
      var output = [UInt8](repeating: 0xa5, count: body.count + guardBytes)
      let capacity = body.count / 4 * 3
      let written = body.withUnsafeBytes { source in
        output.withUnsafeMutableBytes { raw in
          decodeCanonicalBase64(
            source, range: 0..<source.count,
            into: UnsafeMutableRawBufferPointer(rebasing: raw.prefix(capacity)))
        }
      }
      var result = FuzzEvaluation(outcome: written == nil ? "base64-refused" : "base64-accepted")
      result.require(output[capacity...].allSatisfy { $0 == 0xa5 }, "base64-output-overrun")
      if let written {
        result.require(written >= 0 && written <= capacity, "base64-output-overrun")
        if written >= 0, written <= capacity {
          result.require(base64(Array(output[..<written])) == body, "base64-not-canonical")
          result.edge("base64-tail:\(written % 3)")
        }
      } else {
        result.edge("base64-shape:\(body.count % 4)")
      }
      return result
    default:
      return body.withUnsafeBytes { bytes in
        let certificate = X509Certificate(bytes)
        guard let root = DERElement.exactly(bytes) else {
          var result = FuzzEvaluation(outcome: "der-refused")
          // A certificate is one exact DER element; nothing else parses.
          result.require(certificate == nil, "certificate-range-outside-input")
          return result
        }
        var result = FuzzEvaluation(
          outcome: certificate == nil ? "der-accepted" : "certificate-accepted")
        result.require(root.encoded == 0..<bytes.count, "der-range-outside-input")
        walk(root, in: bytes, depth: 0, result: &result)
        if let certificate {
          for range in [
            certificate.tbs, certificate.serial, certificate.signatureAlgorithm,
            certificate.signature, certificate.issuer, certificate.subject,
            certificate.notBefore, certificate.notAfter, certificate.publicKeyAlgorithm,
            certificate.publicKey, certificate.extensions,
          ] {
            result.require(inside(range, bytes.count), "certificate-range-outside-input")
          }
        }
        return result
      }
    }
  }
}
