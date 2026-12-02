// Protected slot selection and confirmation are boot-state services shared by
// tarboot and the running kernel/init path. They live in TarwinBoot because
// tarboot exits before tessera.init can mark a boot successful; this re-export
// preserves the boot loader's selection-facing API without linking loader-only
// firmware code into the runtime boot package.
@_exported import TarwinBoot
