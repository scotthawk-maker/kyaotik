#!/usr/bin/env python3
"""Kyaotik first-run setup: find the node, give it a disk, enroll a token, add a chat model.

    python tools/kyaotik_setup.py                 # node at kyaotik.local
    python tools/kyaotik_setup.py 192.168.1.50    # or its IP
    python tools/kyaotik_setup.py --check         # read-only: show status, change nothing
    python tools/kyaotik_setup.py --reformat      # also offer to re-format a disk that is already Kyaotik's

Plain Python 3.8+, no packages. Every destructive step asks first and says what it erases.
Set KYAOTIK_TOKEN if you already enrolled a token.
"""
import argparse
import hashlib
import http.server
import json
import os
import socket
import sys
import threading
import urllib.error
import urllib.request

TOKEN = os.environ.get("KYAOTIK_TOKEN") or os.environ.get("KAOS_TOKEN") or None
BASE = ""


def call(method, path, body=None, timeout=60):
    h = {"Content-Type": "application/json"}
    if TOKEN:
        h["Authorization"] = "Bearer " + TOKEN
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(BASE + path, data, h, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read().decode("utf-8", "replace") or "{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode("utf-8", "replace") or "{}")
        except ValueError:
            return e.code, {}


def tool(name, args=None, timeout=120):
    _, d = call("POST", "/mcp", {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                 "params": {"name": name, "arguments": args or {}}}, timeout)
    if "error" in d:
        return {"_error": d["error"].get("message", "error")}
    try:
        return json.loads(d["result"]["content"][0]["text"])
    except (KeyError, IndexError, ValueError):
        return {"_error": "unexpected reply"}


def ask(prompt):
    try:
        return input(prompt).strip()
    except EOFError:
        return ""


def yes(prompt):
    return ask(prompt + " [y/N] ").lower() in ("y", "yes")


def step(n, title):
    print(f"\n== Step {n}: {title} ==")


def find_node(host):
    global BASE
    BASE = f"http://{host}:8080"
    try:
        code, st = call("GET", "/status", timeout=8)
    except OSError as e:
        sys.exit(f"Cannot reach {BASE} ({e}). Check that the node booted and pass its IP: kyaotik_setup.py <ip>")
    if code != 200:
        sys.exit(f"{BASE}/status answered {code}; is this a Kyaotik node?")
    print(f"Node:      {BASE}  ({st.get('os', 'Kyaotik')})")
    print(f"Access:    {st.get('security_posture')}  (open_unpaired = anyone on your LAN can use it)")
    return st


def disk_status():
    code, s = call("GET", "/storage", timeout=10)
    wal = tool("kaos_wal_status")
    if code == 401:
        sys.exit("The node needs a token. Set KYAOTIK_TOKEN and run again.")
    print(f"Disk:      {s.get('model')}  {s.get('capacity_gb')} GB  ({s.get('controller_type')})"
          + ("  [the disk this node booted from]" if s.get("boot_disk") else "")
          + ("  [removable/USB]" if s.get("removable") else "")
          + ("  [cannot tell if this is the boot disk]" if s.get("boot_disk_unknown") else ""))
    owned = bool(wal.get("disk_owned"))
    print("Format:    " + ("formatted for Kyaotik - files persist across reboots" if owned
                           else "NOT formatted for Kyaotik - files, tokens and smart folders are lost at reboot"))
    return s, owned


def verify_persistence():
    p = "/kos/notes/kyaotik_setup_check.txt"
    w = tool("kaos_write_file", {"path": p, "content": "setup ok"})
    r = tool("kaos_read_file", {"path": p})
    tool("kaos_exec", {"command": "rm " + p})
    ok = bool(w.get("success")) and r.get("content") == "setup ok"
    print("Check:     write + read back " + ("OK" if ok else f"FAILED ({w.get('_error') or r.get('_error')})"))
    return ok


def format_disk(s):
    print(f"""
Formatting gives the disk to Kyaotik. It ERASES what the disk holds:
  - the partition table and every partition on it (Windows, Linux, Proxmox, data);
  - nothing is copied anywhere first.
Kyaotik picks a fixed internal disk (a disk that already holds Kyaotik first, else the largest
one up to 2 TiB; never USB or the boot stick when another disk exists). The disk above is:
  {s.get('model')}, {s.get('capacity_gb')} GB.
If that is not the disk you want to give away, stop now (Ctrl+C) and unplug the other disk.""")
    cap = str(s.get("capacity_gb"))
    if ask(f"Type the disk size in GB ({cap}) to format it, or anything else to skip: ") != cap:
        print("Skipped. Nothing was changed.")
        return False
    body = {}
    for _ in range(3):
        code, d = call("POST", "/api/storage/format", body, timeout=180)
        if code == 200:
            print("Formatted:", d.get("status", "FORMATTED_ONLINE"))
            return True
        err = str(d.get("error", d))
        if code == 409 and "ConsentRequired" in err and not body.get("confirm_wipe_legacy"):
            print("\nThis disk is not blank: it has a partition table or other data (an OS, LUKS, ZFS, LVM, ...).")
            if ask("Type ERASE to wipe the partition table and everything on the disk: ") != "ERASE":
                print("Skipped. Nothing was changed.")
                return False
            body["confirm_wipe_legacy"] = True
            continue
        if code == 403 and "LAYA" in err and not body.get("sovereign_override"):
            print("\nThe node's safety model (Laya) flagged this wipe as high-risk:\n  " + err[:200])
            if ask("Type OVERRIDE only if you are sure this is the right disk: ") != "OVERRIDE":
                print("Skipped. Nothing was changed.")
                return False
            body["sovereign_override"] = True
            continue
        print(f"Format failed ({code}): {err[:200]}")
        return False
    return False


def enroll_token():
    global TOKEN
    print("""
A new node is open: anyone on your LAN can use it. A token locks writes and admin calls to you.
The token is shown ONCE. Save it (password manager); the node keeps only its hash.""")
    if not yes("Enroll a token now?"):
        print("Skipped. You can run kyaotik_auth_enroll later.")
        return
    d = tool("kaos_auth_enroll")
    tok = d.get("token") or d.get("agent_token")
    if not tok:
        print("Enroll failed:", d.get("_error", d))
        return
    TOKEN = tok
    print("\n  YOUR TOKEN (shown once):", tok)
    print("  Use it as:  Authorization: Bearer <token>   (or set KYAOTIK_TOKEN for this script and the MCP bridge)")
    if not d.get("persisted"):
        print("  Note: the disk is not formatted for Kyaotik, so this token is lost at the next reboot.")


def local_ip_for(host):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect((socket.gethostbyname(host), 8080))
        return s.getsockname()[0]
    finally:
        s.close()


def gguf_arch(path):
    """general.architecture from a GGUF header (it is near the start), or "" for KSF / unknown."""
    with open(path, "rb") as f:
        head = f.read(1 << 16)
    if head[:4] != b"GGUF":
        return ""
    i = head.find(b"general.architecture")
    if i < 0:
        return ""
    j = i + len("general.architecture") + 4  # skip the u32 value type (8 = string)
    n = int.from_bytes(head[j:j + 8], "little")
    return head[j + 8:j + 8 + n].decode("ascii", "replace") if 0 < n < 64 else ""


# Models we have run on Kyaotik. Pinned to a Hugging Face revision and checked by SHA-256 after download.
# (label, repo, revision, file, bytes, sha256, license)
RECOMMENDED = [
    ("LFM2.5-8B-A1B Q4_K_M: main chat model, ~29 tok/s on a Ryzen 9 7945HX, 16 GB RAM or more",
     "LiquidAI/LFM2.5-8B-A1B-GGUF", "49c14831707011e64d70b2ebd8462ba08d608434", "LFM2.5-8B-A1B-Q4_K_M.gguf",
     5155564768, "4923ec14f06b968b74d663e5949867d2d9c3bf13a20b8be1a9f9af39989b2bb0",
     "LFM Open License v1.0 (https://huggingface.co/LiquidAI/LFM2.5-8B-A1B-GGUF)"),
    ("LFM3-1.7B Q4_K_M: small and fast, ~38 tok/s, 8 GB RAM or more",
     "LiquidAI/LFM3-1.7B-GGUF", "cd0c74c575b5c416f3011b5b4c298077f26ca8c2", "LFM3-1.7B-Q4_K_M.gguf",
     1099627808, "3793e1e6e2266919d6e015287221b41100175a98eddaba92e111aed3b05c93c4",
     "LFM Open License v1.0 (https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF)"),
    ("Qwen2.5-0.5B-Instruct Q8_0: tiny, for testing, 4 GB RAM or more",
     "Qwen/Qwen2.5-0.5B-Instruct-GGUF", "9217f5db79a29953eb74d5343926648285ec7e67", "qwen2.5-0.5b-instruct-q8_0.gguf",
     675710816, "ca59ca7f13d0e15a8cfa77bd17e65d24f6844b554a7b6c12e07a5f89ff76844e",
     "Apache License 2.0"),
]


def download_model(entry):
    """Download a RECOMMENDED model into ~/.kyaotik/models and verify its SHA-256. Returns the path or None."""
    label, repo, rev, fname, size, sha, lic = entry
    print(f"\n{label}\n  {size / 1e9:.2f} GB from huggingface.co/{repo}\n  License: {lic}")
    print("  Kyaotik does not ship this model. You download it and accept its license yourself.")
    if ask("Type ACCEPT to accept the license and download: ") != "ACCEPT":
        return None
    folder = os.path.join(os.path.expanduser("~"), ".kyaotik", "models")
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, fname)
    if os.path.isfile(path) and os.path.getsize(path) == size:
        print("  Already downloaded; checking it ...")
    else:
        url = f"https://huggingface.co/{repo}/resolve/{rev}/{fname}"
        tmp = path + ".part"
        with urllib.request.urlopen(url, timeout=60) as r, open(tmp, "wb") as f:
            done = 0
            while chunk := r.read(1 << 20):
                f.write(chunk)
                done += len(chunk)
                print(f"\r  {done / 1e9:.2f} / {size / 1e9:.2f} GB", end="", flush=True)
        print()
        os.replace(tmp, path)
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    if h.hexdigest() != sha:
        os.remove(path)
        print("  SHA-256 mismatch: the file was deleted. Try again.")
        return None
    print("  SHA-256 OK.")
    return path


def add_model(host):
    print("""
The chat model loads at every boot from NVMe slot 3. The node pulls the file from this PC over HTTP.
Raw GGUF works for Qwen, Llama, Mistral and LFM (lfm2, lfm2moe, lfm3); a .ksf from tools/gguf_to_ksf.py also works.""")
    if not yes("Stage a chat model now?"):
        print("Skipped. See docs/GETTING_STARTED.md step 5.")
        return
    for i, e in enumerate(RECOMMENDED, 1):
        print(f"  {i}. {e[0]}  ({e[4] / 1e9:.1f} GB, {e[6].split(' (')[0]})")
    print(f"  {len(RECOMMENDED) + 1}. A .gguf or .ksf file I already have")
    pick = ask("Choose: ")
    if pick.isdigit() and 1 <= int(pick) <= len(RECOMMENDED):
        path = download_model(RECOMMENDED[int(pick) - 1])
        if not path:
            print("Skipped.")
            return
    else:
        path = ask("Path to the .gguf or .ksf file: ").strip('"')
    if not os.path.isfile(path):
        print("No such file. Skipped.")
        return
    size = os.path.getsize(path)
    if size > 32 * 1024 ** 3:
        print("Larger than a 32 GiB slot. Skipped.")
        return
    folder, name = os.path.split(os.path.abspath(path))
    ip = local_ip_for(host)
    class Quiet(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kw):
            super().__init__(*args, directory=folder, **kw)

        def log_message(self, *args):
            pass

    srv = http.server.ThreadingHTTPServer((ip, 0), Quiet)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    url = f"http://{ip}:{srv.server_address[1]}/{name}"
    print(f"Serving {name} ({size / 1e9:.2f} GB) at {url}; the node is downloading it now ...")
    try:
        meta = {"slot": "3", "url": url, "name": os.path.splitext(name)[0], "role": "tactical"}
        arch = gguf_arch(path)
        if arch:
            meta["arch"] = arch
        code, d = call("POST", "/api/models/stage", meta, timeout=3600)
        if code != 200 or d.get("status") != "STAGED":
            print(f"Stage failed ({code}): {str(d)[:200]}")
            return
        code, d = call("POST", "/api/v1/models/load", {"slot": "3"}, timeout=900)
        print("Loaded:" if code == 200 else f"Load failed ({code}):", str(d.get("instance_id") or d)[:160])
    finally:
        srv.shutdown()


def main():
    ap = argparse.ArgumentParser(description="Kyaotik first-run setup")
    ap.add_argument("host", nargs="?", default="kyaotik.local", help="node IP or name (default kyaotik.local)")
    ap.add_argument("--check", action="store_true", help="read-only: show status and change nothing")
    ap.add_argument("--reformat", action="store_true",
                    help="offer to format even a disk already formatted for Kyaotik (erases its files)")
    a = ap.parse_args()

    step(1, "Find the node")
    st = find_node(a.host)

    step(2, "Disk")
    s, owned = disk_status()
    if a.check:
        if owned:
            verify_persistence()
        print("\n--check: nothing was changed.")
        return
    if (not owned or a.reformat) and s.get("capacity_gb") and unsafe_target(s):
        print("Format skipped: " + unsafe_target(s))
    elif (not owned or a.reformat) and s.get("capacity_gb"):
        if owned:
            print("\n--reformat: this disk is already Kyaotik's. Formatting starts a fresh journal; the files the node")
            print("holds in memory right now are written into it, and the model slots are not touched.")
        if format_disk(s):
            _, owned = disk_status()
            if owned:
                verify_persistence()
    elif owned:
        verify_persistence()

    step(3, "Token")
    if st.get("security_posture") == "open_unpaired":
        enroll_token()
    else:
        print("A token is already enrolled." + ("" if TOKEN else " Set KYAOTIK_TOKEN to use it with this script."))

    step(4, "Chat model")
    add_model(a.host)

    step(5, "Install to disk (boot without the USB stick)")
    install_to_disk(a.host, owned, s)
    print("\nDone. Chat at http://%s:8080/chat  - Getting Started: docs/GETTING_STARTED.md" % a.host)


def unsafe_target(s):
    """Why the node refuses to format/install the selected disk, or "" (mirrors the kernel gate)."""
    if s.get("boot_disk_unknown"):
        return "the node cannot tell which disk it booted from (e.g. after a kexec). Boot from the USB stick to install/format."
    if s.get("boot_disk"):
        return "the selected disk is the one this node booted from. Boot from the USB stick with a fixed internal disk attached."
    if s.get("removable"):
        return "the selected disk is removable/USB. Attach a fixed internal disk and boot from the USB stick."
    return ""


def install_to_disk(host, owned, s):
    print("""
Right now the node boots from your USB stick (or the network). Installing copies the boot file onto the
Kyaotik disk so the machine boots by itself: it writes sector 0 (a partition table) and a small boot partition
in a gap Kyaotik keeps free. Your files, token and model slots are NOT touched.""")
    if not owned:
        print("The disk is not formatted for Kyaotik yet (step 2). Skipped.")
        return
    if unsafe_target(s):
        print("Install skipped: " + unsafe_target(s))
        return
    if not yes("Install Kyaotik to the disk?"):
        print("Skipped. You can run this script again later.")
        return
    code, d = call("POST", "/api/storage/install", {"source": "boot"}, timeout=300)
    if code != 200 or d.get("status") != "INSTALLED":
        print(f"Install failed ({code}): {str(d.get('error', d))[:240]}")
        if "NoBootImage" in str(d):
            print("This node was booted over the network (PXE). Boot it from the USB stick once to install.")
        return
    be = d.get("boot_entry") or {}
    print(f"Installed: boot partition at sector {d.get('esp_start_lba')}, verified read-back, "
          f"disk signature {d.get('mbr_signature')}.")
    print("Boot entry: " + (f"{be.get('slot')} added to the firmware boot order" if be.get("slot")
                            else f"not added ({be.get('error')}); the disk still boots via the default path"))
    print("""
Next: shut the node down, remove the USB stick, and power it on. If it does not boot from the disk, open the
firmware boot menu (often F7, F8, F11 or F12) and pick the disk, or set it first in the boot order.""")
    if yes("Reboot the node now (remove the USB stick while it restarts)?"):
        call("POST", "/api/reboot", {}, timeout=10)
        print("Rebooting. Run this script with --check in a minute to confirm it came back.")


if __name__ == "__main__":
    main()
