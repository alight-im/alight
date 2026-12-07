import LibTesseraTarwin
import TarwinSyscall

// Exception-control numbers are part of the kernel ABI. Take them from the
// canonical train-generated index rather than copying their values here; the
// backend still owns only the word transport and trap entry. Keeping the
// extension inside LibTesseraNative also makes a stale generated transport
// table unable to change the kernel number these calls trap with.
extension LibTesseraTarwin.TarwinCall {
  static let debugAnswerException = TarwinSyscall.TarwinCall.debugAnswerException
  static let debugBindException = TarwinSyscall.TarwinCall.debugBindException
  static let debugUnbindException = TarwinSyscall.TarwinCall.debugUnbindException
}
