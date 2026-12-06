import TarwinProbe

/// One checked boot-memory layout for a hybrid signed-probe verifier.
///
/// The verifier needs two backing regions with different representations: an
/// immutable canonical-signing-input byte scratch and the ML-DSA-65 `Int32`
/// work lanes. Treating them as independently hand-sized allocations leaves
/// composition code free to truncate the scratch, undercount the work lanes,
/// misalign the typed half, or place the verifier object inside memory it
/// must later treat as exclusive scratch. This layout computes both regions
/// in one pinned boot extent and proves their object-location boundary before
/// initialization. It does not own memory; the caller pins `storage` and the
/// verifier object location for the kernel's life.
@safe
public struct ProbeVerificationStorageLayout<Trust: ProbeVerificationTrust>: Sendable {
  public let maximumImageBytes: UInt64
  public let totalBytes: Int
  public let scratchOffset: Int
  public let scratchBytes: Int
  public let workOffset: Int
  public let workCount: Int

  private static func aligned(_ value: UInt64, to alignment: UInt64) -> UInt64? {
    guard alignment != 0, alignment & (alignment - 1) == 0,
      value <= UInt64.max - (alignment - 1)
    else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  /// Compute the fixed layout for images up to `maximumImageBytes`, or nil
  /// when the canonical signing input or machine-memory arithmetic cannot be
  /// represented. The scratch begins at offset zero and is sixteen-byte
  /// aligned by requiring the base to be sixteen-byte aligned. The typed
  /// ML-DSA work follows at its natural alignment, and the total is page
  /// rounded so the extent can come directly from boot page allocation.
  public init?(maximumImageBytes: UInt64) {
    guard maximumImageBytes != 0, maximumImageBytes <= UInt64(Int.max),
      let scratch = ProbeSignatureVerifier<Trust>.scratchBytes(imageBytes: maximumImageBytes),
      scratch <= UInt64(Int.max),
      let workStart = Self.aligned(scratch, to: UInt64(MemoryLayout<Int32>.alignment))
    else { return nil }
    let workCount = ProbeSignatureVerifier<Trust>.workElementCount
    let (workBytes, overflow) = UInt64(workCount).multipliedReportingOverflow(
      by: UInt64(MemoryLayout<Int32>.stride))
    guard !overflow, workStart <= UInt64.max - workBytes,
      let total = Self.aligned(workStart + workBytes, to: 4096),
      total <= UInt64(Int.max), workStart <= UInt64(Int.max)
    else { return nil }

    self.maximumImageBytes = maximumImageBytes
    self.totalBytes = Int(total)
    self.scratchOffset = 0
    self.scratchBytes = Int(scratch)
    self.workOffset = Int(workStart)
    self.workCount = workCount
  }

  /// Whether `storage` is a valid backing extent. The base must be
  /// sixteen-byte aligned because offset zero is the canonical signing-input
  /// scratch; larger alignment, including the natural page alignment of boot
  /// memory, also satisfies this rule.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    return UInt(bitPattern: base) % 16 == 0 && storage.count >= totalBytes
  }

  /// The exact byte scratch for the largest canonical signing input admitted
  /// by this layout. The returned memory is uninitialized caller-owned boot
  /// memory; the verifier rewrites every byte of the signing input before it
  /// is hashed or signed-checked.
  public func scratch(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(
      start: base.advanced(by: scratchOffset), count: scratchBytes)
  }

  /// The naturally aligned ML-DSA-65 work-lane array, exactly
  /// `ProbeSignatureVerifier.workElementCount` elements long.
  public func work(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<Int32>?
  {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let address = unsafe base.advanced(by: workOffset)
    guard UInt(bitPattern: address) % UInt(MemoryLayout<Int32>.alignment) == 0
    else { return nil }
    let start = unsafe address.assumingMemoryBound(to: Int32.self)
    return unsafe UnsafeMutableBufferPointer(start: start, count: workCount)
  }

  private func verifierLocationValid(
    storage: UnsafeMutableRawBufferPointer,
    verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>
  ) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let storageStart = UInt(bitPattern: base)
    let verifierStart = UInt(bitPattern: verifier)
    guard verifierStart % UInt(MemoryLayout<ProbeSignatureVerifier<Trust>>.alignment) == 0
    else { return false }
    return Self.rangesDisjoint(
      storageStart, storage.count, verifierStart,
      MemoryLayout<ProbeSignatureVerifier<Trust>>.size)
  }

  /// Initialize one verifier over this layout's backing storage.
  /// `verifier` must be aligned, disjoint from every backing byte and pinned
  /// uninitialized object storage. False initializes nothing. On success the
  /// returned pointer is initialized and owns neither allocation; both memory
  /// extents remain caller-pinned exactly as they must for the verifier.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    verifierAt verifierStorage: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>,
    trust: Trust
  ) -> UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>? {
    guard unsafe valid(storage: storage),
      unsafe verifierLocationValid(storage: storage, verifier: verifierStorage),
      let scratch = unsafe scratch(in: storage),
      let work = unsafe work(in: storage),
      let verifier = unsafe ProbeSignatureVerifier(
        trust: trust, maximumImageBytes: maximumImageBytes, scratch: scratch, work: work)
    else { return nil }
    unsafe verifierStorage.initialize(to: verifier)
    return unsafe verifierStorage
  }
}
