private func protectionExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  relocationExtent(base, count)
}

private func protectionSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

/// Caller-owned buffers for a complete post-load protection plan.
///
/// Each buffer must have one element per page of the reservation. They are
/// independent typed ranges so the loader neither allocates nor imposes a
/// packed scratch layout. `output` is the persistent final protection byte
/// range; the other three are scratch and may be reused after installation.
public struct ImageProtectionPlanBuffers {
  public var sharingPlan: UnsafeMutableBufferPointer<UInt8>
  public var relroPlan: UnsafeMutableBufferPointer<UInt8>
  public var coverage: UnsafeMutableBufferPointer<UInt16>
  public var output: UnsafeMutableBufferPointer<UInt8>

  public init(
    sharingPlan: UnsafeMutableBufferPointer<UInt8>,
    relroPlan: UnsafeMutableBufferPointer<UInt8>,
    coverage: UnsafeMutableBufferPointer<UInt16>,
    output: UnsafeMutableBufferPointer<UInt8>
  ) {
    self.sharingPlan = sharingPlan
    self.relroPlan = relroPlan
    self.coverage = coverage
    self.output = output
  }
}

/// Produce the complete post-load page-protection plan for a validated image.
///
/// This composes the section 7.2 sharing classification, exact RELRO sealing
/// plan and final segment protections for one reservation. `sharingPlan`,
/// `relroPlan` and `coverage` are caller-owned scratch and may be modified on
/// failure. `output` receives final `ImagePageProtection` bits only if every
/// stage succeeds. No output may overlap another output, the immutable file or
/// input-derived sharing storage once the caller has reused it; this function
/// treats all three scratch buffers as independent.
///
/// The caller must still establish mapping authority, apply all bindings,
/// create copy-on-write writable pages and only then seal pages marked
/// `sealReadOnly` in the intermediate RELRO plan. This function performs no
/// memory operation itself.
public func planImageLoadProtections(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  reservationBytes: Int,
  sharingPlan: UnsafeMutableBufferPointer<UInt8>,
  relroPlan: UnsafeMutableBufferPointer<UInt8>,
  coverage: UnsafeMutableBufferPointer<UInt16>,
  output: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  let sharingRange = protectionExtent(UnsafeRawPointer(sharingPlan.baseAddress), sharingPlan.count)
  let relroRange = protectionExtent(UnsafeRawPointer(relroPlan.baseAddress), relroPlan.count)
  let coverageRange = protectionExtent(
    UnsafeRawPointer(coverage.baseAddress), coverage.count * MemoryLayout<UInt16>.stride)
  let outputRange = protectionExtent(UnsafeRawPointer(output.baseAddress), output.count)
  guard protectionSeparate(sharingRange, relroRange),
    protectionSeparate(sharingRange, coverageRange), protectionSeparate(sharingRange, outputRange),
    protectionSeparate(relroRange, coverageRange), protectionSeparate(relroRange, outputRange),
    protectionSeparate(coverageRange, outputRange)
  else { return false }
  guard classifyImageSharing(
    image, file: file, machine: machine, reservationBytes: reservationBytes,
    output: sharingPlan)
  else { return false }
  return planImageRelroSealing(
    image, file: file, machine: machine, reservationBytes: reservationBytes,
    sharing: UnsafeBufferPointer(sharingPlan), output: relroPlan, coverage: coverage)
    && planImageFinalProtections(
      image, file: file, machine: machine, reservationBytes: reservationBytes,
      relroPlan: UnsafeBufferPointer(relroPlan), output: output)
}
