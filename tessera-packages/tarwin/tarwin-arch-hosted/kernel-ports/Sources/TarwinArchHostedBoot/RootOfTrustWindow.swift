import TarwinArchHostedMachine
import TarwinBoot

// Tarwin.md section 5.2 on the hosted machine: tarwin-boot's FIFO transport
// drives the hosted root of trust through its register window, so measured
// boot and update code tests the real transport against TPM behavior rather
// than a scripted register file.
extension HostedTPMWindow: @retroactive TPMFIFORegisters {}
