import TarwinSecurity

// Page-in of code memory objects sealed by the compile service (Tarwin.md
// sections 7.4 and 25.3). A sealed object's content digest is the BLAKE3
// root of its bytes, the same tree the loader verifies image pages through,
// so a sealed page and an image page take one verification path.

/// The BLAKE3 root held in a sealed object's digest. Digest word `n` holds
/// root bytes `8n ..< 8n + 8`, little-endian.
public func sealedCodeRoot(_ digest: Measurement256) -> BlakeCv {
  func low(_ word: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: word) }
  func high(_ word: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: word >> 32) }
  return BlakeCv(
    w0: low(digest.w0), w1: high(digest.w0), w2: low(digest.w1), w3: high(digest.w1),
    w4: low(digest.w2), w5: high(digest.w2), w6: low(digest.w3), w7: high(digest.w3))
}

/// The digest the compile service presents at seal for BLAKE3 root `root`.
public func sealedCodeDigest(_ root: BlakeCv) -> Measurement256 {
  func word(_ low: UInt32, _ high: UInt32) -> UInt64 { UInt64(low) | UInt64(high) << 32 }
  return Measurement256(
    w0: word(root.w0, root.w1), w1: word(root.w2, root.w3),
    w2: word(root.w4, root.w5), w3: word(root.w6, root.w7))
}

/// Page `page` of a sealed object in, verified against its sealed root.
/// `prove` receives the page's integrity check and feeds it the chunk proofs
/// computed from the frame that is about to be mapped; the frame stays
/// private and pinned until this returns `.prepared`. Anything less than a
/// complete, matching proof invalidates the object for every mapper. Nil when
/// the object is not sealed or `page` is outside it.
public func sealedCodePageIn(
  _ object: inout SealedCodeObject, page: UInt64, prove: (inout PageIntegrity) -> Void
) -> NativeCodePageResult? {
  let pageBytes = UInt64(object.pageBytes)
  let size = object.pageCount * pageBytes
  return object.pageIn(page) { index, digest in
    guard index < size / pageBytes else { return false }
    var integrity = pageIntegrity(size, index * pageBytes, pageBytes, sealedCodeRoot(digest))
    prove(&integrity)
    return integrity.verified()
  }
}
