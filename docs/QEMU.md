# Try Kyaotik in QEMU

You can boot Kyaotik in a virtual machine without spare hardware. The VM uses UEFI firmware (OVMF),
an emulated Intel e1000 network card, and QEMU user-mode networking.

## Requirements

- Linux or WSL2 (Windows), x86_64.
- `qemu-system-x86_64`, OVMF and mtools. On Debian or Ubuntu: `sudo apt install qemu-system-x86 ovmf mtools`.
- **KVM is strongly recommended.** Check with `ls -l /dev/kvm`. Your user must be in the `kvm` group
  (`sudo usermod -aG kvm $USER`, then log in again; on WSL2 run `wsl --shutdown` from Windows).
- Zig 0.16 to build the image.

## Boot

```sh
zig build uefi -Doptimize=ReleaseSmall
scripts/qemu_run.sh zig-out/bin/BOOTX64.efi 8G
```

The node's HTTP and MCP server is forwarded to `http://127.0.0.1:18080`:

```sh
curl http://127.0.0.1:18080/health
curl http://127.0.0.1:18080/v1/models
```

The serial console log is in `qemu-kyaotik/serial.log`. Stop the VM with Ctrl-C.

A default image boots **open**: every route answers without a token until you enroll one with
`kyaotik_auth_enroll` (see [AUTH_AGENT_TOKEN.md](AUTH_AGENT_TOKEN.md)). Enrollment needs a Kyaotik-owned disk.
The QEMU port forward listens on all host interfaces, so other machines on your LAN can reach port 18080.

## Add a chat model

Pass a GGUF file as the third argument. The script copies it to `\EFI\KYAOTIK\tier2.gguf`, which the
Tier-2 chat lane loads at boot. Raw GGUF architectures: `qwen2`, `qwen3`, `llama`, `mistral`, `lfm2moe`, `lfm3`.
A `.ksf` from `tools/gguf_to_ksf.py` also works; pass it the same way.
The image is FAT32, so the file must be under 4 GiB.

```sh
scripts/qemu_run.sh zig-out/bin/BOOTX64.efi 8G qwen2.5-0.5b-instruct-q8_0.gguf
curl http://127.0.0.1:18080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"reese","messages":[{"role":"user","content":"Hello"}]}'
```

## Measured (2026-11-30)

| Setup | Result |
|---|---|
| No model, software emulation (no KVM) | `/health` answers about 12 s after start |
| Qwen2.5-0.5B q8_0, software emulation (no KVM) | Model load did not finish in 48 min. Use KVM for chat. |

Without KVM, QEMU emulates the AVX2 and AVX-512 instructions that the model code uses, which is too slow
for inference.

## Installer test gates (Windows or Linux)

`tools/qemu_install_test.py` boots a FAT32 USB image (`\EFI\BOOT\BOOTX64.EFI`) on q35 + OVMF with a blank
2 GiB NVMe target, user-mode networking (`127.0.0.1:18080` only) and an e1000 NIC. On Windows install QEMU with
`winget install --id SoftwareFreedomConservancy.QEMU -e`; the script uses its `share/edk2-x86_64-code.fd`.

```sh
python -I tools/qemu_install_test.py               # build, then gates 0-3
python -I tools/qemu_install_test.py --gates 0 --no-build
```

Gate 0 boots and checks `/storage`; gates 1-3 test install, detach-USB boot, empty-NVRAM fallback and the
host-GPT consent refusal. A gate whose API is missing prints SKIP. Logs: `zig-out/qemu-install-test/serial-*.log`.
In WSL, run it from the Linux file system (for example a copy in `/tmp`), not from `/mnt/c`: with the
test disks on `/mnt/c`, gate 1 fails with "Failed to format physical block device".
