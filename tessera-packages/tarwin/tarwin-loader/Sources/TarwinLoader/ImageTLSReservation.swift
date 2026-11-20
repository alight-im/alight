/// A TLS block reservation made for one exact image in one process layout.
///
/// Values of this type can be constructed only by `reserveInitialImageTLS` or
/// `reserveLateImageTLS`, so downstream installation code need not trust a
/// caller-invented TP-relative integer. The layout remains caller-owned: for
/// an image load that can fail, reserve in a copy of `StaticTLSLayout` and
/// publish that copy only after the image and every thread block are ready.
public struct ImageTLSReservation: Equatable, Sendable {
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

  static func make(tls: ImageTLS, blockOffset: Int64) -> ImageTLSReservation {
    ImageTLSReservation(tls: tls, blockOffset: blockOffset)
  }

  static func makeInitial(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    layout: inout StaticTLSLayout
  ) -> ImageTLSReservation? {
    guard let inspected = inspectImageTLS(image, file: file) else { return nil }
    switch inspected {
    case .absent:
      return ImageTLSReservation(tls: .absent, blockOffset: 0)
    case .template(let template):
      guard let offset = layout.appendInitial(template) else { return nil }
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
  ImageTLSReservation.makeInitial(image, file: file, layout: &layout)
}


/// Late-loaded TLS reservation outcome. `tlsExhausted` carries the exact
/// `TVISA-RT-0003` admission cause after the image's PT_TLS template is
/// structurally valid but does not fit the reserved 64 KiB static-TLS surplus.
/// Malformed image evidence, invalid template layout and missing surplus
/// sequencing have no assigned runtime cause and are `invalid`.
public enum ImageTLSReservationResult: Equatable {
  case reserved(ImageTLSReservation)
  case invalid
  case tlsExhausted
}

/// Reserve a late-loaded image's TLS block with the exact admission outcome.
///
/// Failure leaves `layout` unchanged. The caller must stage the reservation in
/// a copy for a fallible image load and publish it only after every thread
/// block has been initialized and the image is ready to publish.
public func lateImageTLSReservation(
  _ image: InspectedImage, file: UnsafeRawBufferPointer,
  layout: inout StaticTLSLayout
) -> ImageTLSReservationResult {
  guard let inspected = inspectImageTLS(image, file: file) else { return .invalid }
  switch inspected {
  case .absent:
    return .reserved(ImageTLSReservation.make(tls: .absent, blockOffset: 0))
  case .template(let template):
    switch layout.appendLateDetailed(template) {
    case .appended(let offset):
      return .reserved(ImageTLSReservation.make(tls: .template(template), blockOffset: offset))
    case .invalid:
      return .invalid
    case .exhausted:
      return .tlsExhausted
    }
  }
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
  guard case .reserved(let reservation) = lateImageTLSReservation(
    image, file: file, layout: &layout)
  else { return nil }
  return reservation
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
