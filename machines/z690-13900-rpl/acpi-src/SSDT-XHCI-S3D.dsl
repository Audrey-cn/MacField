/*
 * SSDT-XHCI-S3D.dsl — Keep Z690 XHCI USB controller in D2 standby during S3 sleep
 *
 * Purpose:
 *   On ASRock Z690-C/ac (and similar 600/700-series boards), XHCI defaults to D3cold
 *   during S3 sleep, cutting 5V standby power to USB ports and causing 2.4GHz wireless
 *   mouse/keyboard dongles to cold-reset (5-7s re-enumeration lag on wake).
 *   Returning 0x02 (D2) from _S3D tells macOS ACPI power management to keep XHCI
 *   in D2 low-power standby while preserving USB receiver link state.
 *
 * Prerequisites:
 *   - BIOS: Deep Sleep = Disabled; USB Keyboard/Mouse Power On = Enabled
 *   - Verify XHCI ACPI path in DSDT (typically \_SB.PC00.XHCI on 600/700 series)
 *
 * Compile:
 *   iasl -tc SSDT-XHCI-S3D.dsl
 *   Copy SSDT-XHCI-S3D.aml to EFI/OC/ACPI/ and enable it in config.plist -> ACPI -> Add.
 */
DefinitionBlock ("", "SSDT", 2, "BEYOND", "XHCIS3D", 0x00001000)
{
    External (_SB_.PC00.XHCI, DeviceObj)

    Scope (\_SB.PC00.XHCI)
    {
        Method (_S3D, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                Return (0x02) // D2 standby instead of D3cold
            }
            Return (0x03)     // Native Windows/Linux behavior unchanged
        }

        Method (_S4D, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                Return (0x02)
            }
            Return (0x03)
        }
    }
}
