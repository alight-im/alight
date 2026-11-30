/// A TLS block reservation made for one exact image in one process layout.
///
/// Values of this type can be constructed only by `reserveInitialImageTLS` or
/// `reserveLateImageTLS`, so downstream installation code need not trust a
/// caller-invented TP-relative integer. The layout remains caller-owned: for
/// an image load that can fail, reserve in a copy of `StaticTLSLayout` and
/// publish that copy only after the image and every thread block are ready.
public struct ImageTLSReservation: Sendable {
  /// The image's inspected template, or `.absent` when it has no PT_TLS.
  public let tls: ImageTLS
  /// Signed TP-relative offset of the block's first byte in every thread.
  public let blockOffset: Int64

  /// Whether the image has a PT_TLS template whose block this reserves.
  public var hasTemplate: Bool {
    if case .template = tls { return true }
    return false
  }

  private init(tls: ImageTLS, blockOffset: Int64) {
    self.tls = tls
    self.blockOffset = blockOffset
  }

  static func make(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    layout: inout StaticTLSLayout, late: Bool
  ) -> ImageTLSReservation? {
    guard let inspected = inspectImageTLS(image, file: file) else { return nil }
    switch inspected {
    case .absent:
      return ImageTLSReservation(tls: .absent, blockOffset: 0)
    case .template(let template):
      guard let offset = late ? layout.appendLate(template) : layout.appendInitial(template)
      else { return nil }
      return ImageTLSReservation(tls: .template(template), blockOffset: offset)
    }
  }
}

/// Reserve the executable-or-initial-image TLS block before process start.
///
/// Failure leaves `layout` unchanged. This reserves layout only; allocating
/// thread memory and copying the relocated template remain separate steps.
public func reserveInitialImageTLS(
  _ image: InspectedImage, file: UnsafeRawBufferPointer,
  layout: inout StaticTLSLayout
) -> ImageTLSReservation? {
  ImageTLSReservation.make(image, file: file, layout: &layout, late: false)
}

/// Reserve a late-loaded image's TLS block inside the already reserved surplus.
///
/// Failure leaves `layout` unchanged. Before the image's code runs, the caller
/// must still initialize this template in every existing thread with
/// `initializeLateTLSBlocks` while those threads are quiesced.
public func reserveLateImageTLS(
  _ image: InspectedImage, file: UnsafeRawBufferPointer,
  layout: inout StaticTLSLayout
) -> ImageTLSReservation? {
  ImageTLSReservation.make(image, file: file, layout: &layout, late: true)
}

private func sameTLS(_ left: ImageTLSTemplate, _ right: ImageTLSTemplate) -> Bool {
  left.fileRange == right.fileRange && left.imageAddress == right.imageAddress
    && left.memoryBytes == right.memoryBytes && left.alignment == right.alignment
}

/// Check that a proof-carrying reservation belongs to this exact image.
func imageTLSReservationMatches(
  _ reservation: ImageTLSReservation, image: InspectedImage, file: UnsafeRawBufferPointer
) -> Bool {
  guard let inspected = inspectImageTLS(image, file: file) else { return false }
  switch (inspected, reservation.tls) {
  case (.absent, .absent):
    return reservation.blockOffset == 0
  case (.template(let expected), .template(let actual)):
    return sameTLS(expected, actual)
  default:
    return false
  }
}
