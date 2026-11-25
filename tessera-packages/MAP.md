# tessera-packages

Tessera OS: an operating system on the Linux kernel with its own userland,
written as Kira packages. `tessera/` builds the system; the rest are its
services, drivers, tools and apps.

## The system

| Folder | What it is |
| --- | --- |
| `tessera/` | The OS build: `kernel/`, `patches/`, `sysroot/`, `scripts/`, `build/`, `roadmap/` and `ROADMAP.md`. `HANDOFF.md` tracks work in progress |
| `tarwin/` | Native Swift Tarwin kernel and boot loader under development, separate from the Linux build. Platform packages: `kcore`, `tarboot`, `tarwin-block`, `tarwin-boot`, `tarwin-device`, `tarwin-gpu` (with `tarwin-gpu/gpu-kernel`, the fence objects, doorbell grants, device-local memory and the footprint ledger with its GPU term over the native call context, device slots and job tree, `tarwin-gpu/gpu-donation`, fence-wait QoS for a driver's completion threads over the wait-donation graph, `tarwin-gpu/gpu-memory`, the pinned words of fence timelines over the memory manager, and `tarwin-gpu/kmetal-driver`, the Tarwin side of the KMetal driver contract: contexts, textures, shared events and presentation queues with the paravirtual-GPU (`tessera.tvgpu`) backend, and in `kmetal-driver/tarwin-fence` the Tarwin fence an exported shared event is), `tarwin-ipc` (with `tarwin-ipc/ring-memory`, a port's rings pinned and mapped over the memory manager), `tarwin-loader` (with `tarwin-loader/loader-memory`, an image instance's code and data over the memory manager), `tarwin-mm` (with `tarwin-mm/calls`, the Memory system calls and the channel page transfers over it, `tarwin-mm/memory-kernel`, `TarwinMemoryKernel`: the Memory objects, the address spaces of processes, their page faults and user translations, and the Memory system calls over the native call context behind the memory lock, and `tarwin-mm/ports`, `TarwinMMPorts`: the user page-table formats of the three architecture packages the tagged kernel heap over aarch64 memory tagging, and the unmapped guard pages of large kernel allocations over each architecture's kernel tables), `tarwin-power` (with `tarwin-power/power-kernel`, the WakeLock objects and the power system calls over the native call context, `tarwin-power/hosted-clocks`, the hosted suspend platform over the hosted timekeeper, `tarwin-power/power-ports`, `TarwinPowerPorts`: the idle-state entry ports and the cluster frequency ports over the three architecture packages, and `tarwin-power/net-wake`, `TarwinPowerNetWake`: wake-pattern matching of received packets behind the network worker's ingress filter site for the length of a sleep), `tarwin-security` (with `tarwin-security/ports`, the protected-data ports over the three architecture packages), `tarwin-sched` (with `tarwin-sched/hosted`, the scheduler composed over the hosted machine and with the power package's thermal governor, `tarwin-sched/ports`, the scheduler's lazy vector units over aarch64's SVE and SME and x64's AMX, and `tarwin-sched/sched-kernel`, `TarwinSchedKernel`: every processor's run queue and timers, placement and the deadline ledger behind the scheduler lock, over the boundary an architecture fills in), `tarwin-syscall` (with `tarwin-syscall/arch-copy`, `TarwinUserCopy`: the call layer's user-copy accessors over each architecture's unprivileged copy routines, and `tarwin-syscall/wait-donation`, `TarwinWaitDonation`: priority donation from the wait tables to the scheduler's propagation graph, and `tarwin-syscall/streams`, `TarwinStreamKernel`: the Stream objects of device streams, the kernel-mediated rings between a producing service or driver and its client, and `tarwin-syscall/diagnostics`, `TarwinDiagnosticsKernel`: the per-CPU rings `Log.write` and the `Trace` calls write for the logger and trace services, over the native call machine, and `tarwin-syscall/launch`, `TarwinLaunchKernel`: `Process.launch`, whose requests and startup handles the kernel carries to the Launcher and whose answer it carries back), `tarwin-time` (with `tarwin-time/hosted`, boot calibration and the clocks over the hosted machine's time hardware), `tarwin-update` (train install, live system-image activation, soft reboot and versioning), `trfs` (with `trfs/kernel`, `TRFSKernel`: the Node, File and Watch objects of mounted volumes over the native call context), `tarwin-arch-{aarch64,x64,rv64}`, and `tarwin-arch-hosted` (hosted layer 0: the `TarwinArchHosted` host services and `TarwinArchHostedMachine`, the hosted architecture port that kernel packages run their tests on). `tarwin-probe` holds verified probe runtime, maps, signing and its `compiler` (probe kit, verifier front end over the Swift compiler's output, linker, the `tarwin-probe-build` tool, verification/ELF pipeline) and `probe-kernel` (`TarwinProbeKernel`: Probe objects and the `Probe.attach` system call over the native call context) and the per-ISA entry trampoline; `tarwin-trace` holds kernel observability, diagnostics and its `export` Perfetto, `debug-image`, `observe` (kernel observation points: trace rings plus probe hook points, with adapters for the scheduler, block, file-system and power events and the network packet and endpoint filters) and `counters` (CPU performance counters: the session table, per-CPU counter scheduling and the PMUv3, Intel/AMD and SBI units, with `counters/hosted`, `TarwinCountersHosted`: the counters composed over the hosted machine's performance monitoring unit, and `counters/session-kernel`, `TarwinCounterKernel`: the PerformanceSession objects and the four performance-session system calls over the native call context) packages. `tarwin/tarwin-device/kernel/` (`TarwinDeviceKernel`) owns the native kernel's device slot objects over the system call context. `tarwin/tarwin-device/restart-paths/` (`TarwinDeviceRestartPaths`) joins transparent driver restart to the block layer's and the network stack's queues. `tarwin/tarwin-device/device-memory/` (`TarwinDeviceMemory`) pins the pages of DMA buffers in the memory manager. `tarwin/libtessera/` is LibTessera's native surface over the kernel's system calls (typed calls, wire format, startup message, no-trap paths). `tarwin/libtessera/namespace-tests/` runs its namespace and file calls against the kernel's file objects over a mounted TRFS volume. `tarwin/tvmm/` is the virtual machine monitor — virtio device models, the `tvmm run` binary (Virtualization.framework on macOS hosts) and the Android window bridge. `tarwin/conformance/fuzz/` holds the coverage-guided malformed-input harnesses (`tarwin-fuzz`) for image loading, system-call entry, rings, file systems, packets, hypervisor calls, hostile virtio, USB and NVMe devices, the hardening gates and the panic, watchdog and recovery paths |
| `tarwin/tarwin-image/` | The kernel image and kernel address randomization (Tarwin §7.5, §7.6): the kernel code model and its 2^18 positions, the image protection map, separately randomized startup ranges, and `tarwin-image-link`, which turns the kernel's static position-independent link into the unsigned Tessera-profile kernel image |
| `tarwin/tarwin-panic/` | Kernel panics, watchdogs and recovery (Tarwin §30): panic causes and their encoding, per-CPU capture and backtraces, the stop/record/reset sequence, soft- and hard-lockup detectors, hardware watchdog servicing and the Arm generic, chipset (ACPI WDAT) and SoC (DesignWare) watchdog drivers, system-critical service supervision and the recovery boot set's repair, reinstall, erase and diagnostics rules; `TarwinPanicEntry` holds the linked kernel's panic entries (`tarwin_stack_check_failed`, `tarwin_panic_stop`) over the composition's `tarwin_panic_platform_*` symbols; the nested package `record/` (`TarwinPanicRecord`) joins the capture area to `tarwin-trace`'s record writer, kernel log and trace rings for a composition's panic platform; the nested package `faults/` (`TarwinPanicFaults`) turns a kernel fault in the aarch64, x64 or rv64 port's trap frame into the panic's cause and the faulting CPU's capture; the nested package `recovery/` (`TarwinPanicRecovery`) performs recovery's operations over `tarwin-update`, `tarwin-boot` and `trfs`: slot repair with a full system-image scrub, session-gated reinstall, erase and diagnostics export |
| `tessera/build/tarwin/` | Tarwin bootstrap composition: boot CPU run queue and deadlines, image preflight, W1 authorized-init PCR 10 measurement and paired process/library address reservations |
| `tessera/build/tarwin-profile/` | Hosted KLF Swift kernel-profile preflight; rejects app-profile output instead of relabeling it |
| `tessera/build/tarwin-stage0/` | Non-allocating Embedded Swift W0 kernel and hosted A12 image packaging; unsigned signing input, not a release |
| `tessera/build/tarwin-kernel/` | The kernel image composition (Tarwin §7.5, §7.6): `build-kernel.sh` compiles the `tarwin-*` packages as Embedded Swift for aarch64, x64 and rv64 and links them with `kernel.ld` and `tarwin-image-link` into one kernel image; `TarwinKernel` is the bootstrap from the §6.6 entry state to the randomized virtual base; `boot-check.sh` boots the image under QEMU |
| `system/` | The system volume's package: the init Tessera runs from its read-only system volume |
| `init/` | Init |
| `bootstrap/` | The service broker every named service checks in with |
| `libtessera/` | LibTessera, the services library apps link against |
| `apps/tessera-mac/` | Tessera.app, the tarwind XPC service, and the hosted TRFS system image packer and boot tests |
| `recovery/` | Recovery: install Tessera, Disk Utility, Startup Disk and Terminal |
| `installer/` | Installs a system onto a volume |
| `devroot/` | Installs a component's build over a running development machine |

## Display and UI

| Folder | What it is |
| --- | --- |
| `mosaicdisplay/` | MosaicDisplay, the compositor |
| `kcore-surface/` | The types the display protocol is spoken in |
| `display-client/` | The display client |
| `display-check/` | The display check the boot tests use |
| `tessera-ui/` | TesseraUI: how a Kira UI program runs on Tessera's display |
| `appkit/` | AppKit: the bridge between an application and the platform |
| `platform-kit/` | PlatformKit: the contract every Dynamic Platform builds on |
| `platform-ui/` | PlatformUI: the components every Dynamic Platform draws with |
| `adaptive-desktop/`, `adaptive-mobile/`, `media/` | The desktop, mobile (phone, tablet, fold) and TV platforms |
| `core-icon/` | CoreIcon, the icon pipeline for `.tessicon` documents |

## Services

| Folder | What it is |
| --- | --- |
| `settingsd/` | The settings service, `tessera.settings` |
| `devicekit/` | DeviceKit, the driver interface |
| `devicekitd/` | The device manager, the one process that opens device nodes |
| `devices/` | Device lists and streams: audio, cameras and more |
| `power/` | Power: the power page, wake locks and scheduled wakes |
| `volume/` | Volumes, as diskarbitrationd does on macOS |
| `pasteboard/` | The pasteboard |
| `presence/` | Verifies that an interaction came from a person |
| `trash/` | The Trash |
| `reportcrash/` | The crash reporter |
| `tessera-auth/` | Cognito sign-in for Tessera-owned apps |
| `app-registry/` | Application identity, staged installation and permissions |
| `app-catalog/` | The App Store catalog and filtering |
| `calculation/` | The arithmetic behind Calculator and system search |

## Drivers

| Folder | What it is |
| --- | --- |
| `ccid-driver/` | A sample user-space smart-card driver |
| `tablet-driver/` | A sample user-space driver for QEMU's tablet |
| `tarwin/drivers/virtio/` | Virtio guest drivers and their QEMU protocol fixtures: block, network, console/entropy byte streams, input, 2D GPU scanout and balloon ownership |
| `tarwin/drivers/tvgpu/` | The paravirtual GPU guest driver and hosted/portable MosaicDisplay presentation providers |
| `tarwin/drivers/input/` | The bus-independent HID input driver: report descriptor parsing, report checking, and the Input family's ring records |
| `tarwin/drivers/rtc/` | Real-time clock drivers for the time service: PL031, Goldfish RTC, the PC CMOS clock and the ACPI Time and Alarm device (`ACPI000E`: firmware's clock and wake timers through its control methods) |
| `tarwin/drivers/usb/` | The xHCI host controller driver with the USB core (enumeration, configuration, hubs, alternate settings, control, bulk, interrupt and isochronous transfers), the `UsbDevice` ring transport for class drivers in other processes, the USB HID bindings to the input driver and the sensor hub driver, and `UsbSimulation`, a register-level Swift model of an xHCI controller and USB devices for simulation tests and fuzzing |
| `tarwin/drivers/platform/` | Platform device enumeration: device-tree and ACPI namespace (AML interpreter) composition into DeviceKit platform nodes with their resources, `PlatformClocks`, which gives the clock driver the control methods of firmware's Time and Alarm device, and `PlatformBuses`, which serves firmware's GPIO pin and I2C serial-bus fields from the controllers' drivers |
| `tarwin/drivers/ps2/` | The PC keyboard controller (8042) driver: PS/2 keyboards and mice translated to HID for the input driver, with hot-plug, lights and wake from sleep |
| `tarwin/drivers/i2c-hid/` | The generic HID over I2C class driver (touchpads, touch screens, keyboards and sensor hubs behind `PNP0C50` / `hid-over-i2c`) on the input driver and the HID sensor hub driver, the `I2C` family (`I2CBus`) for device and controller drivers, and `I2CHIDSimulation`, a transaction-level Swift model of such a device for simulation tests and fuzzing |
| `tarwin/drivers/i2c-designware/` | The Synopsys DesignWare I2C controller driver (ACPI, device-tree and Intel chipset PCI functions), which provides the `I2C` family, and `DesignWareI2CSimulation`, a register-level Swift model of the controller and devices on its wire for simulation tests |
| `tarwin/drivers/gpio/` | The `GPIO` family (`GPIOBus`: lines and their interrupts, for controller and device drivers), the ARM PL061 GPIO controller driver, which provides it, and `PL061Simulation`, a register-level Swift model of the controller and its pins, held to QEMU's by the tests |
| `tarwin/drivers/acpi-ec/` | The ACPI embedded controller driver (`PNP0C09`: the laptop microcontroller behind battery, lid, fan and hot-key firmware methods), its `EmbeddedController` family, `EmbeddedControllerFirmware`, which gives the platform's AML interpreter the controller's operation regions and runs `_REG` and the `_Qxx` event methods, and `EmbeddedControllerSimulation`, a register-level Swift model of a controller for simulation tests and fuzzing |
| `tarwin/drivers/acpi-power/` | The drivers of the standard ACPI power devices: the control-method battery (`PNP0C0A`, `Battery` family: `_BIX`/`_BIF`, `_BST`, `_BTP`), the power adapter (`ACPI0003`, `Charger` family), the lid (`PNP0C0D`) and the power and sleep buttons (`PNP0C0C`, `PNP0C0E`, HID System Control reports on the `Input` family), `PowerSupplySummary`, which turns their readings into the machine's battery figures, and `ACPIPowerFirmware`, which evaluates their control methods on the platform's AML interpreter and routes firmware's notifications to them |
| `tarwin/drivers/acpi-thermal/` | The drivers of ACPI thermal zones and fans (`PNP0C0B`) under the `Thermal` family: zone temperatures and trip points (`_TMP`, `_CRT`, `_HOT`, `_PSV`, `_ACx`/`_ALx`, `_TZP`), fan information, curves and control (`_FIF`, `_FPS`, `_FST`, `_FSL`, or power for a fan without them), and `ACPIThermalFirmware`, which finds the zones in the platform's namespace and carries what each zone's temperature asks to its fans |
| `tarwin/drivers/scmi/` | The platform service families of the power plane (`PlatformServices`: `Clock`, `Regulator`, `Reset`, `PowerDomain`, `PinControl`), the Arm SCMI driver, which provides the first four from firmware over the shared memory transport (base, clock, voltage, reset and power domain protocols; `arm,scmi`, `arm,scmi-smc`), and `SCMISimulation`, a channel-level Swift model of an SCMI platform with fault injection for simulation tests |
| `tarwin/drivers/pinctrl/` | The generic device-tree pin controller driver (`pinctrl-single`, `pinconf-single`), which provides the `PinControl` family from one multiplexer register per pin or bit field, a reader of the binding from a flattened device tree, and `PinctrlSingleSimulation`, a register-level Swift model with a device-tree writer for tests |
| `tarwin/drivers/usb-net/` | The generic USB network class driver: CDC ECM and CDC NCM functions (USB Ethernet adapters, docks, tethered phones) served to the network stack over a network ring pair through a `UsbDevice` ring session, `UsbNetworkNodeDriver`, the DeviceKit driver of the function's node, the `NetworkInterface` family it registers, and `UsbNetworkSimulation`, a Swift model of such an adapter |
| `tarwin/drivers/hid-sensors/` | The bus-independent HID sensor hub driver (Sensors usage page: accelerometer, gyroscope, magnetometer, barometer, ambient light, proximity, gravity, orientation, temperature, humidity) on the input driver's HID parser, with the `Sensors` family's control interface and sample ring records, and `HIDSensorsSimulation`, a hub's descriptor and reports for tests of bus bindings |
| `tarwin/drivers/usb-serial/` | The generic USB serial class driver: CDC ACM functions (development boards, modems, USB-to-serial adapters) served to a client over a ring pair through a `UsbDevice` ring session, `UsbSerialNodeDriver`, the DeviceKit driver of the function's node, the `Serial` family it registers with its stream wire (`SerialPort`), and `UsbSerialSimulation`, a Swift model of such an adapter |
| `tarwin/drivers/usb-audio/` | The generic USB audio class driver (USB Audio 1.0 and 2.0): `UsbAudioFunction` reads terminals, units, clocks and streaming settings from the descriptors, `UsbAudioDriver` runs playback and capture over a `UsbDevice` ring session (isochronous transfers, feedback endpoints, volume, mute, jack and status changes, positions stamped from the controller's frame counter), `UsbAudioNodeDriver`, the DeviceKit driver that publishes a node with `Audio` for each stream, the `Audio` family (`AudioDevice`: endpoint descriptions, stream records, the shared sample buffer) and a simulated headset for tests |
| `tarwin/drivers/usb-bluetooth/` | The generic USB Bluetooth transport driver: controllers of class E0/01/01 (dongles, the radios of laptops) served to the Bluetooth service as whole HCI packets over a ring pair through a `UsbDevice` ring session, `UsbBluetoothNodeDriver`, the DeviceKit driver of the controller's node, the `Bluetooth` family it registers with its stream wire (`BluetoothTransport`), and `UsbBluetoothSimulation`, a Swift model of such a controller |
| `tarwin/drivers/usb-typec/` | The USB Type-C port controller driver and its family: `UsbTypeC` (`UsbTypeCEndpoint`: each port's roles, partner, Power Delivery offers and contract, cable and alternate modes, and requests for role swaps, alternate modes and resets), `UCSIDriver`, the DeviceKit driver of the UCSI controller ACPI firmware describes (`PNP0CA0`), run by the policy manager's notifications and deadlines, `UsbTypeCFirmware`, the mailbox over the platform's AML interpreter (the UCSI `_DSM`), and a simulated policy manager for tests |
| `tarwin/drivers/usb-video/` | The generic USB video class driver (USB Video Class 1.0, 1.1 and 1.5): `UsbVideoFunction` reads terminals, units, formats, frames and streaming settings from the descriptors, `UsbVideoDriver` runs a camera over a `UsbDevice` ring session (probe and commit negotiation, isochronous or bulk payloads assembled into whole YUY2, NV12 or MJPEG frames, controls with their ranges, privacy shutter, button and status changes), `UsbVideoNodeDriver`, the DeviceKit driver that publishes a node with `Camera` for each stream, the `Camera` family (`CameraDevice`: camera descriptions, stream records, the shared frame buffer) and a simulated camera for tests |
| `tarwin/drivers/usb-printer/` | The generic USB printer driver: IPP over USB interfaces (printer class, protocol 4) served to the print service as byte channels over a ring pair through a `UsbDevice` ring session (port status, abort with a soft reset), `UsbPrinterNodeDriver`, the DeviceKit driver of the interface's node, the `Printer` family it registers with its stream wire (`PrinterDevice`: the parsed IEEE 1284 device ID), and `UsbPrinterSimulation`, a Swift model of such a printer |
| `tarwin/drivers/usb-dfu/` | The USB Device Firmware Upgrade class driver (DFU 1.1): a device's run-time DFU interface is asked into update mode (detach, then a `reset` over the `UsbDevice` ring), and its update-mode interface takes and gives firmware images block by block, honouring the device's poll times and recovering it from refusals; `UsbDfuNodeDriver`, the DeviceKit driver of the interface's node, the `FirmwareUpdate` family it registers for the update service (`FirmwareUpdateDevice`: prepare, write, read, cancel, state), and a simulated DFU device for tests (`UsbDfuSimulation`). |
| `tarwin/drivers/usb-ccid/` | The USB smart card reader class driver (CCID 1.1): a reader's slots are watched for cards, a card is powered at the lowest voltage that wakes it and brought to its protocol from its answer to reset, and command APDUs are carried at the level the reader works at (whole APDUs, in pieces when long, or T=0 commands and T=1 blocks with chaining, repeats, waiting time extensions and resynchronization); `UsbCcidNodeDriver`, the DeviceKit driver of the interface's node, the `SmartCard` family it registers for the security service (`SmartCardDevice`: state, power on and off, transmit, take response, cancel), and a simulated reader and cards for tests (`UsbCcidSimulation`). |

## Command-line tools

| Folder | What it is |
| --- | --- |
| `caffeinate/`, `date/`, `diskutil/`, `ioreg/`, `pmset/` | After the macOS tools of the same names |
| `debugserver/` | The debug server |

## Apps

| Folder | What it is |
| --- | --- |
| `desktop/` | The desktop: the surface under every app, and the app launcher |
| `settings/` | Settings |
| `inlay/` | Inlay, the file manager |
| `disk-utility/` | Disk Utility |
| `about/` | About: the system version and the machine |
| `welcome/` | Welcome, shown at first start |
| `calculator/`, `clock/`, `notes/` | Calculator, Clock, Notes |
| `tessera-browser/` | A minimal web browser |
| `tessera-sign-in/` | The first-party sign-in UI |
