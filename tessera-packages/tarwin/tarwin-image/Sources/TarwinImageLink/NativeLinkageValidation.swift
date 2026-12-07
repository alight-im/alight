import TarwinLoader
import TarwinLoaderLinking

// Independent executable-artifact validation of the `.tirload` write
// contract. The loader's artifact inspection proves the directory's wire
// shape and the operands it must know before authentication; the linking
// package's `validateLinkImage` is the production proof that every decoded
// relocation destination, cross-table overlap, operand target, TLS template
// reference, dispatch fallback and GPU entry count binds back to the same
// immutable bytes before any write exists. Artifact verification composes
// that proof for signed images rather than paraphrasing it, so release
// reproduction does not report an artifact as verified when the first loader
// binding of it would have to refuse the bytes.

/// Validate the complete linkage write contract of one authenticated signed
/// image and return the number of destination ranges in its decoded write
/// set. Nil means the image's `.tirload` evidence cannot bind the immutable
/// bytes exactly; it is never a zero-write result.
///
/// `reservationBytes` is the image's zero-based page-rounded memory extent,
/// derived through the loader's production `imageReservationRequirement`
/// from the same admitted PT_LOAD headers. The proof intentionally uses that
/// final image geometry rather than the ELF file length: file-only metadata,
/// notes and section-table bytes are
/// never writable image memory. `bytes` must be the same immutable artifact
/// whose structural and signature proofs produced `image`.
///
/// This boundary is defined only for signed executable evidence. An unsigned
/// intermediate is interchange input to the signer, deliberately not an
/// `InspectedImage` process-image candidate in the loader's type flow, so
/// artifact verification does not weaken that type boundary by forging one.
func verifiedNativeLinkageWriteCount(
  _ bytes: UnsafeRawBufferPointer, image: InspectedImage, machine: UInt16,
  reservationBytes: UInt64
) -> Int? {
  guard let recordRange = image.loaderRecords,
    recordRange.lowerBound >= 0, recordRange.upperBound <= bytes.count
  else { return nil }
  let section = UnsafeRawBufferPointer(rebasing: bytes[recordRange])
  guard
    let directory = inspectLoaderRecords(section, addressLimit: reservationBytes),
    let writeCount = linkValidationWriteEntryCount(
      directory, section: section, reservationBytes: reservationBytes)
  else { return nil }

  var scratch = [LoaderWriteDestination](
    repeating: LoaderWriteDestination(start: 0, bytes: 0), count: writeCount)
  return scratch.withUnsafeMutableBufferPointer { buffer in
    guard
      validateLinkImage(
        image, file: bytes, machine: machine,
        reservationBytes: reservationBytes, writeScratch: buffer) != nil
    else { return nil }
    return writeCount
  }
}
