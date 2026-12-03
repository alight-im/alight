import TarwinLoader
import TarwinLoaderKernel
import TarwinSecurity
import TarwinSecurityHosted

// A loaded image instance on the hosted machine, from authentication to
// unload, against the kernel's protected code-signing records. The rules
// are TarwinLoaderKernel's; these forward to the hosted machine's protected
// data.

extension HostedProtectedData {
  /// Records the admitted image `segment` belongs to as `loading`. `train`
  /// is the train the image cache holds it under (section 7.2).
  public func nameImage(_ segment: NativeExecutableSegment, train: UInt32) -> CodeSigningNaming {
    kernel.nameImage(segment, train: train)
  }

  /// Pages in one code page of the image instance `image` names (section
  /// 25.3 rule 2). `.notExecutable`, with nothing stored, when the record
  /// does not say this instance is executable or the calling thread
  /// executes for no CPU of the machine: such a thread has no alias to mark
  /// a failing instance through, so it publishes nothing.
  public func pageIn(
    _ segment: NativeExecutableSegment, image: CodeSigningReference, pageRVA: UInt64,
    frame: UnsafeMutableBufferPointer<UInt8>, witnesses: UnsafeBufferPointer<UInt8>
  ) -> ProtectedCodePageResult {
    guard machine.currentCPU != nil else { return .notExecutable }
    return kernel.pageIn(segment, image: image, pageRVA: pageRVA, frame: frame, witnesses: witnesses)
  }
}
