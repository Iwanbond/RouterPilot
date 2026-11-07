#!/usr/bin/env python3
"""
scripts/decrypt-backup.py — RouterPilot backup decryptor

Decrypts an AES-GCM encrypted backup archive (.rpbackup) created by RouterPilot.
Format:
  [Magic: "RPBK01" (6B)] + [Salt: 16B] + [Nonce: 12B] + [Ciphertext + Auth Tag: 16B]

Usage:
    python3 scripts/decrypt-backup.py <backup.rpbackup> [output.tar.gz] [--password <secret>]
"""

import argparse
import getpass
import os
import sys

try:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC
    from cryptography.hazmat.primitives import hashes
    from cryptography.exceptions import InvalidTag
except ImportError:
    sys.stderr.write(
        "Error: The 'cryptography' library is required to decrypt RouterPilot backups.\n"
        "Install it with: pip install cryptography\n"
    )
    sys.exit(1)

MAGIC = b"RPBK01"
SALT_LEN = 16
NONCE_LEN = 12
TAG_LEN = 16
HEADER_LEN = len(MAGIC) + SALT_LEN + NONCE_LEN  # 34 bytes
MIN_FILE_LEN = HEADER_LEN + TAG_LEN  # 50 bytes


def decrypt_backup(data: bytes, password: str) -> bytes:
    if not password:
        raise ValueError("Password cannot be empty.")

    if len(data) < MIN_FILE_LEN:
        raise ValueError("File is too small to be a valid RouterPilot backup.")

    magic = data[: len(MAGIC)]
    if magic != MAGIC:
        raise ValueError(
            f"Invalid backup format (magic header mismatch: expected {MAGIC!r}, got {magic!r})."
        )

    salt = data[len(MAGIC) : len(MAGIC) + SALT_LEN]
    nonce = data[len(MAGIC) + SALT_LEN : HEADER_LEN]
    ciphertext_and_tag = data[HEADER_LEN:]

    kdf = PBKDF2HMAC(
        algorithm=hashes.SHA256(),
        length=32,
        salt=salt,
        iterations=100000,
    )
    key = kdf.derive(password.encode("utf-8"))

    aesgcm = AESGCM(key)
    try:
        return aesgcm.decrypt(nonce, ciphertext_and_tag, None)
    except InvalidTag:
        raise ValueError("Decryption failed: Incorrect password or corrupted backup file.")


def main():
    parser = argparse.ArgumentParser(
        description="Decrypt RouterPilot encrypted backup archives (.rpbackup) using AES-256-GCM / PBKDF2."
    )
    parser.add_argument("input", help="Path to encrypted .rpbackup file")
    parser.add_argument(
        "output",
        nargs="?",
        default=None,
        help="Path for decrypted output archive (default: <input>.tar.gz)",
    )
    parser.add_argument(
        "-p", "--password",
        dest="password",
        default=None,
        help="Decryption password (prompts securely if omitted)",
    )

    args = parser.parse_args()

    input_path = args.input
    if not os.path.isfile(input_path):
        sys.stderr.write(f"Error: Input file '{input_path}' not found.\n")
        sys.exit(1)

    output_path = args.output
    if not output_path:
        if input_path.endswith(".rpbackup"):
            output_path = input_path[:-9] + ".tar.gz"
        else:
            output_path = input_path + ".tar.gz"

    password = args.password
    if password is None:
        try:
            password = getpass.getpass("Enter backup password: ")
        except (KeyboardInterrupt, EOFError):
            sys.stderr.write("\nAborted.\n")
            sys.exit(1)

    if not password:
        sys.stderr.write("Error: Password cannot be empty.\n")
        sys.exit(1)

    try:
        with open(input_path, "rb") as f:
            encrypted_data = f.read()
    except Exception as e:
        sys.stderr.write(f"Error reading '{input_path}': {e}\n")
        sys.exit(1)

    try:
        plaintext = decrypt_backup(encrypted_data, password)
    except Exception as e:
        sys.stderr.write(f"Error: {e}\n")
        sys.exit(1)

    try:
        with open(output_path, "wb") as f:
            f.write(plaintext)
        os.chmod(output_path, 0o600)
    except Exception as e:
        sys.stderr.write(f"Error writing '{output_path}': {e}\n")
        sys.exit(1)

    print(f"Successfully decrypted '{input_path}' -> '{output_path}' ({len(plaintext)} bytes).")


if __name__ == "__main__":
    main()
