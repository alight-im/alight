// Tarwin native images share the same protection-class shape even though the
// §7.6 one-gibibyte ceiling is kernel-only. The kernel's `KernelImageExtents`
// remains the kernel-mapping type with that ceiling; this type is the exact
// zero-based layout evidence of any role the image producer emits.

/// The zero-based protection-class boundaries of one Tarwin native image.
///
/// Boundaries are page aligned and strictly ordered by class. Code must exist
/// and start above the deliberately unmapped first page; empty trailing
/// classes collapse onto the next boundary. Unlike `KernelImageExtents`, this
/// type deliberately carries no one-gibibyte ceiling: that ceiling exists so
/// every §7.6 kernel virtual position can hold the kernel, while a system
/// executable, framework or driver has no such fixed position lattice.
public struct NativeImageExtents: Equatable, Sendable {
  public let codeStart: UInt64
  public let codeEnd: UInt64
  public let readOnlyEnd: UInt64
  public let relocatedEnd: UInt64
  public let imageEnd: UInt64
  public let architecture: KernelImageArchitecture

  /// Admit only ascending page-aligned boundaries with nonempty code. The
  /// values are zero-based image displacements, never file offsets or placed
  /// virtual addresses.
  public init?(
    architecture: KernelImageArchitecture, codeStart: UInt64, codeEnd: UInt64,
    readOnlyEnd: UInt64, relocatedEnd: UInt64, imageEnd: UInt64
  ) {
    let page = architecture.pageBytes
    guard codeStart >= page, codeStart < codeEnd, codeEnd <= readOnlyEnd,
      readOnlyEnd <= relocatedEnd, relocatedEnd <= imageEnd,
      codeStart % page == 0, codeEnd % page == 0, readOnlyEnd % page == 0,
      relocatedEnd % page == 0, imageEnd % page == 0
    else { return nil }
    self.architecture = architecture
    self.codeStart = codeStart
    self.codeEnd = codeEnd
    self.readOnlyEnd = readOnlyEnd
    self.relocatedEnd = relocatedEnd
    self.imageEnd = imageEnd
  }
}
