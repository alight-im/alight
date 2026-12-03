import Foundation
import TVMMHost
#if os(Linux) && arch(x86_64)
import TVMMLinux
#endif

// tvmm — the Tessera virtual machine monitor. `tcshostd`'s TvmmGuestRuntime
// supervises one `tvmm run` process per guest; stdout/stderr already land in
// the guest's console.log. On macOS this drives Virtualization.framework; on
// x86-64 Linux it runs tvmm's own machine and device models over KVM; the
// native backend runs the same machine over tarwin-hv.
let code: Int32 = {
  do {
    switch try parseCommandLine(Array(Swift.CommandLine.arguments.dropFirst())) {
    case .help:
      print(usage)
      return 0
    case .version:
      #if canImport(Virtualization)
      print("tvmm 0.1 (hosted VZ backend)")
      #elseif os(Linux) && arch(x86_64)
      print("tvmm 0.1 (hosted KVM backend)")
      #else
      print("tvmm 0.1 (no hypervisor backend)")
      #endif
      return 0
    case .run(let spec):
      #if canImport(Virtualization)
      try Runner(spec: spec).run()
      #elseif os(Linux) && arch(x86_64)
      return try runLinuxGuest(spec)
      #else
      FileHandle.standardError.write(
        Data("[tvmm] this build has no hypervisor backend\n".utf8))
      return 2
      #endif
    }
  } catch let error as UsageError {
    FileHandle.standardError.write(Data("[tvmm] \(error.message)\n".utf8))
    return 2
  } catch {
    FileHandle.standardError.write(Data("[tvmm] \(error.localizedDescription)\n".utf8))
    return 1
  }
}()
exit(code)
