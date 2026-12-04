import KCore

/// A byte source re-based at a physical address inside another source, so
/// a table parser reads offsets relative to that table rather than to the
/// pinned window the caller supplied. Reads remain bounded by the outer
/// source; there is no independent backing and no new ownership.
struct WindowedSource<S: ByteSource>: ByteSource {
  let source: S
  let base: UInt64

  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 {
    let count = source.byteCount()
    return count > base ? count - base : 0
  }

  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 {
    source.byteAt(base + offset)
  }
}
