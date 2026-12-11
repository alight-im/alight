// Tarwin.md section 11.3 and TVISA.md section 19: every thread's thread
// pointer names its own control block. The address is not trace evidence
// and never enters a ring record; it is the opaque native token with which
// a per-thread writer proves it is still running on its owning thread.

@_extern(c, "libtessera_tarwin_thread_pointer")
private func readArchitecturalThreadPointer() -> UInt64

/// The calling thread's opaque native identity token, read in user mode by
/// the one architecture sequence in `LibTesseraCounter`. Zero means the
/// thread has no Tarwin control block and therefore cannot own a user trace
/// ring writer.
@inline(__always)
func currentArchitecturalThreadToken() -> UInt64 {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Bionic)
    // Host builds exist only for the package's model tests and have no
    // Tarwin control block. Give the synchronous test thread one nonzero
    // token; target images read their real thread pointer below.
    return 1
  #else
    return readArchitecturalThreadPointer()
  #endif
}
