import Foundation
import QemuMatrix

let args = Array(CommandLine.arguments.dropFirst())
if args.count != 2 {
  print("usage: tarwin-qemu-matrix <tarwin-root> <new-output-directory>")
  exit(2)
}
exit(runQemuMatrix(tarwinRoot: args[0], output: args[1]))
