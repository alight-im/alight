DefinitionBlock ("", "DSDT", 2, "TARWIN", "TZTRIP", 1)
{
    Scope (\_TZ)
    {
        ThermalZone (TZ00)
        {
            Name (_TMP, 3000)
            Name (_CRT, 3732)
        }
        ThermalZone (TZ01)
        {
            Name (_TMP, 3000)
            Name (_CRT, 0x100000000)
        }
    }
}
