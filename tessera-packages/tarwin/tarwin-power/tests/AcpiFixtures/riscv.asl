// A RISC-V machine: SBI hart-suspend types under the FFH type code 1.
DefinitionBlock ("", "DSDT", 2, "TARWIN", "PWRRV", 1)
{
    Scope (\_SB)
    {
        Device (C000)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 0)
            Name (_LPI, Package ()
            {
                0, 0, 4,
                Package () { 10, 5, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x1000000000000000, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "Retentive" },
                Package () { 3000, 600, 1, 1, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x1000000080000000, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "NonRetentive" },
                // A type code that is not SBI, and reserved bits set.
                Package () { 4000, 700, 1, 1, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x2000000080000001, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "Other" },
                Package () { 5000, 800, 1, 1, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x1000000180000002, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "Reserved" }
            })
        }
    }
}
