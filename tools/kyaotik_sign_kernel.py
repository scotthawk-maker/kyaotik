"""Kyaotik kexec kernel signing (Epoch 76h).

Kyaotik only hands over to a live-staged kernel (kyaotik_stage_kernel + kyaotik_kexec_handover / /api/kexec)
whose Ed25519 signature verifies against the public key compiled into the running kernel
(src/keys/kexec_ed25519.pub).

  python tools/kyaotik_sign_kernel.py keygen          # once: private key -> ~/.kyaotik, public key -> src/keys
  python tools/kyaotik_sign_kernel.py sign <file.efi>  # writes <file.efi>.sig (128 hex chars)
  python tools/kyaotik_sign_kernel.py verify <file.efi>

The private key never leaves ~/.kyaotik/kexec_ed25519.key (or ~/.kaos/ from older setups) and is never printed or committed.
"""
import os
import sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives import serialization

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_OLD_KEY_DIR = os.path.join(os.path.expanduser("~"), ".kaos")
KEY_DIR = os.path.join(os.path.expanduser("~"), ".kyaotik")
if not os.path.exists(os.path.join(KEY_DIR, "kexec_ed25519.key")) and os.path.exists(os.path.join(_OLD_KEY_DIR, "kexec_ed25519.key")):
    KEY_DIR = _OLD_KEY_DIR  # setups from before the rename keep their key where it is
PRIV = os.path.join(KEY_DIR, "kexec_ed25519.key")
PUB = os.path.join(REPO, "src", "keys", "kexec_ed25519.pub")


def raw_pub(pk) -> bytes:
    return pk.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def load_priv() -> Ed25519PrivateKey:
    with open(PRIV) as f:
        return Ed25519PrivateKey.from_private_bytes(bytes.fromhex(f.read().strip()))


def keygen():
    if os.path.exists(PRIV):
        sys.exit(f"refusing to overwrite existing private key {PRIV}")
    os.makedirs(KEY_DIR, exist_ok=True)
    sk = Ed25519PrivateKey.generate()
    seed = sk.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw,
                            serialization.NoEncryption())
    fd = os.open(PRIV, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(seed.hex() + "\n")
    os.makedirs(os.path.dirname(PUB), exist_ok=True)
    with open(PUB, "w", newline="\n") as f:
        f.write(raw_pub(sk.public_key()).hex() + "\n")
    print("private key written to", PRIV, "(keep it safe; never commit)")
    print("public key written to", PUB, "fingerprint", raw_pub(sk.public_key()).hex()[:16])


def sign(path):
    sk = load_priv()
    pub_committed = bytes.fromhex(open(PUB).read().strip())
    if raw_pub(sk.public_key()) != pub_committed:
        sys.exit("private key does not match src/keys/kexec_ed25519.pub")
    sig = sk.sign(open(path, "rb").read())
    with open(path + ".sig", "w", newline="\n") as f:
        f.write(sig.hex() + "\n")
    print("signed", path, "->", path + ".sig")


def verify(path):
    pk = Ed25519PublicKey.from_public_bytes(bytes.fromhex(open(PUB).read().strip()))
    sig = bytes.fromhex(open(path + ".sig").read().strip())
    pk.verify(sig, open(path, "rb").read())  # raises InvalidSignature on mismatch
    print("signature OK for", path)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "keygen":
        keygen()
    elif cmd in ("sign", "verify") and len(sys.argv) == 3:
        (sign if cmd == "sign" else verify)(sys.argv[2])
    else:
        sys.exit(__doc__)
