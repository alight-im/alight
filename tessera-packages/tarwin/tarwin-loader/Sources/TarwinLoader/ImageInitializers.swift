/// One initializer entry translated by the finalizer from the TVISA image's
/// initializer list. The function index is the original TVISA global function
/// index; it participates in the normative `(priority, function index)` order
/// and is not a native symbol-table index.
public struct ImageInitializerRecord: Equatable, Sendable {
  public let imageOffset: UInt64
  public let typeTag: UInt32
  public let priority: UInt16
  public let functionIndex: UInt32

  public init(imageOffset: UInt64, typeTag: UInt32, priority: UInt16, functionIndex: UInt32) {
    self.imageOffset = imageOffset
    self.typeTag = typeTag
    self.priority = priority
    self.functionIndex = functionIndex
  }
}

/// The thread on which Tarwin §7.2 item 5 runs one image's initializers.
public enum ImageInitializerContext: Equatable, Sendable {
  /// The image belongs to process creation: initializers run on the process's
  /// main thread when the process starts.
  case processMainThread
  /// The image was loaded after process start: initializers run on the thread
  /// that performed the load.
  case loadingThread
}

/// A validated, immutable initializer invocation plan.
///
/// Parsing validates the complete `.tirinit` section and every native function
/// entry before a plan exists. The plan then borrows that signed immutable
/// section; it copies nothing and allocates nothing. The caller must keep the
/// authenticated image bytes pinned and immutable for at least the plan's
/// lifetime, which the loader already requires of the backing used for later
/// authenticated page-in. `sealForExecution` is the explicit state edge after
/// loader-record writes, RELRO sealing and trap/unwind registration have
/// completed; no initializer is emitted before it. The plan does not itself
/// enter user mode, sign a thread entry, or mutate a mapping.
public struct ImageInitializerPlan {
  public let context: ImageInitializerContext
  private let file: UnsafeRawBufferPointer?
  private let extent: Range<Int>
  public let count: Int
  private var sealed = false
  private var nextIndex = 0

  fileprivate init(
    context: ImageInitializerContext,
    file: UnsafeRawBufferPointer?, extent: Range<Int>, count: Int
  ) {
    self.context = context
    self.file = file
    self.extent = extent
    self.count = count
  }

  public var complete: Bool { nextIndex == count }

  /// Whether the immutable signed bytes this plan rereads are entirely
  /// outside `extent`. Process image entries are mutable kernel memory, so a
  /// plan retained over overlapping bytes is not immutable evidence. The
  /// comparison is over the authenticated file backing as a whole: that
  /// backing is the pinned input the loader holds for the image.
  func memoryDisjoint(from extent: Range<UInt>?) -> Bool {
    guard let file else { return true }
    guard let extent, let fileExtent = relocationExtent(file.baseAddress, file.count)
    else { return false }
    return !extent.overlaps(fileExtent)
  }

  /// Mark the load fully assembled and protected. This is intentionally
  /// one-way: a later image mutation or failed load cannot reuse a plan whose
  /// initializers were made runnable.
  public mutating func sealForExecution() -> Bool {
    guard !sealed else { return false }
    sealed = true
    return true
  }

  /// The next initializer in canonical order without consuming it, or nil
  /// when the sequence is complete. Returns nil forever before
  /// `sealForExecution`. Re-reading one fixed-size validated record is
  /// constant-time and does not allocate.
  public func peek() -> ImageInitializerRecord? {
    guard sealed, nextIndex < count, let file else { return nil }
    let reader = ELFReader(bytes: file)
    let at = extent.lowerBound + 16 + nextIndex * 20
    return ImageInitializerRecord(
      imageOffset: reader.u64(at), typeTag: reader.u32(at + 8),
      priority: reader.u16(at + 12), functionIndex: reader.u32(at + 16))
  }

  /// Consume the next record. False when the plan is sealed off or complete.
  /// Consumption is separate so a thread machine can prove that it can invoke
  /// the exact initializer `peek` exposed before the loader's ordering cursor
  /// moves beyond it; `ProcessImageSet.consumeInitializer` performs that
  /// exact-record proof rather than trusting this cursor primitive alone.
  public mutating func consumePeeked() -> Bool {
    guard sealed, nextIndex < count else { return false }
    nextIndex += 1
    return true
  }

  /// The next initializer in canonical order, or nil when the sequence is
  /// complete. This is the one-step compatibility form of `peek` followed by
  /// `consumePeeked`; callers arranging a user-mode invocation should use the
  /// two-phase form instead.
  public mutating func next() -> ImageInitializerRecord? {
    guard let record = peek() else { return nil }
    guard consumePeeked() else { return nil }
    return record
  }
}

/// Inspect the optional non-loaded `.tirinit` section of an already
/// authenticated image.
///
/// Wire format v1, all integers little-endian:
///
/// - bytes 0–3: ASCII `TINI`
/// - bytes 4–5: version 1
/// - bytes 6–7: zero
/// - bytes 8–11: record count, nonzero
/// - bytes 12–15: zero
/// - then tightly packed 20-byte records: `u64` image RVA, `u32` nonzero
///   TVISA type tag, `u16` priority, `u16` zero, `u32` TVISA global function
///   index below 2^28
///
/// Records are stored in canonical strictly ascending `(priority, function index)`
/// order. The loader validates that order rather than sorting attacker input.
/// Every RVA must name a valid aligned local function entry of the image for
/// the image's machine, including the architecture landing pad and type tag.
public func inspectImageInitializers(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  context: ImageInitializerContext
) -> ImageInitializerPlan? {
  let reader = ELFReader(bytes: file)
  let extent: Range<Int>
  switch reader.findMetadataSection(".tirinit", programs: image.programHeaders, unloaded: true) {
  case .absent:
    return ImageInitializerPlan(context: context, file: nil, extent: 0..<0, count: 0)
  case .invalid:
    return nil
  case .found(let found):
    extent = found
  }

  guard extent.count >= 16, (extent.count - 16) % 20 == 0,
    reader.u32(extent.lowerBound) == 0x494e_4954,  // "TINI"
    reader.u16(extent.lowerBound + 4) == 1,
    reader.u16(extent.lowerBound + 6) == 0,
    reader.u32(extent.lowerBound + 12) == 0
  else { return nil }
  let count = Int(reader.u32(extent.lowerBound + 8))
  guard count != 0, count == (extent.count - 16) / 20, count < 1 << 28 else { return nil }

  var previousPriority: UInt16 = 0
  var previousIndex: UInt32 = 0
  var first = true
  var hint: Int?
  for index in 0..<count {
    let at = extent.lowerBound + 16 + index * 20
    let entry = reader.u64(at)
    let tag = reader.u32(at + 8)
    let priority = reader.u16(at + 12)
    let functionIndex = reader.u32(at + 16)
    guard tag != 0, reader.u16(at + 14) == 0, functionIndex < 1 << 28,
      reader.validLocalEntry(entry, tag: tag, machine: machine, programs: image.programHeaders, hint: &hint)
    else { return nil }
    if !first {
      guard priority > previousPriority
        || (priority == previousPriority && functionIndex > previousIndex)
      else { return nil }
    }
    first = false
    previousPriority = priority
    previousIndex = functionIndex
  }
  return ImageInitializerPlan(context: context, file: file, extent: extent, count: count)
}
