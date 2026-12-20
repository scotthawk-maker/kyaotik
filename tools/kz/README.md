# Kyaotik-Z Hardware Driver Suite

This directory contains the Kyaotik-Z hardware driver specifications and compiler tooling.

## Files

- `kaos_micro_kernel.kz`: Upstream source file that defines hardware peripheral registers and memory mappings.
- `kz_compiler.py`: Transpiler that compiles `.kz` source files into Zig code.
- `check_drivers.py`: Drift guard script that verifies synchronization between source and output files.

## Generated Artifact

The compiler outputs this file:
- `src/kernel/kz_drivers.zig`: Auto-generated Zig hardware driver suite (Ring 0).

## Regeneration Procedure

To regenerate the hardware driver file, run this command:

```powershell
zig build gen-drivers
```

You can also run the compiler script directly:

```powershell
python tools/kz/kz_compiler.py tools/kz/kaos_micro_kernel.kz src/kernel/kz_drivers.zig --target module
```

## Drift Guard Verification

To verify that the committed driver matches the source specification, run this command:

```powershell
zig build check-drivers
```

The command returns exit code 0 when both files match.
The command returns an error if the files diverge.
