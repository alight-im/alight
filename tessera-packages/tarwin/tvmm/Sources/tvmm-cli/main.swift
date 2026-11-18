import Foundation
import TVMMHost

// tvmm — the Tessera virtual machine monitor. `tcshostd`'s TvmmGuestRuntime
// supervises one `tvmm run` process per guest; stdout/stderr already land in
// the guest's console.log. On macOS this drives Virtualization.framework;
// the native backend builds the same contract over tarwin-hv + TVMM devices.
let code: Int32 = {
  do {
    switch try parseCommandLine(Array(Swift.CommandLine.arguments.dropFirst())) {
    case .help:
      print(usage)
      return 0
    case .version:
      print("tvmm 0.1 (hosted VZ backend)")
      return 0
    case .run(let spec):
      #if canImport(Virtualization)
      try Runner(spec: spec).run()
      #else
      FileHandle.standardError.write(
        Data("[tvmm] this build has no hypervisor backend (Virtualization.framework missing)\n".utf8))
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
