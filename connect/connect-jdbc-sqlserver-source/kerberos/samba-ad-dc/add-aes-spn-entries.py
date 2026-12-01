#!/usr/bin/env python3
"""Add AES entries for the SQL Server SPNs to a keytab exported by samba-tool.

`samba-tool domain exportkeytab --principal=MSSQLSvc/...` writes **arcfour-hmac only** for a service
principal name that is an alias of a user account: the AES keys of the account are salted with the
account name, so samba cannot derive them for the alias. Modern Kerberos rejects RC4, so SQL Server ends
up with no usable key for its own SPN.

The key the KDC uses to encrypt a service ticket for MSSQLSvc/... is the key of the account that owns the
SPN. The principal name stored in a keytab entry is only a lookup label, it takes no part in the
decryption, so copying the account's AES entries under the SPN names gives SQL Server a working keytab.

Usage: add-aes-spn-entries.py <keytab> <account> <spn> [<spn> ...]
"""
import struct
import sys

AES_ENCTYPES = (17, 18)  # aes128-cts-hmac-sha1-96, aes256-cts-hmac-sha1-96


def read_counted(buf, off):
    (length,) = struct.unpack_from(">H", buf, off)
    off += 2
    return buf[off:off + length], off + length


def write_counted(value):
    return struct.pack(">H", len(value)) + value


def parse_entry(payload):
    off = 0
    (num_components,) = struct.unpack_from(">H", payload, off)
    off += 2
    realm, off = read_counted(payload, off)
    components = []
    for _ in range(num_components):
        component, off = read_counted(payload, off)
        components.append(component)
    name_type, timestamp, vno8 = struct.unpack_from(">IIB", payload, off)
    off += 9
    (enctype,) = struct.unpack_from(">H", payload, off)
    off += 2
    key, off = read_counted(payload, off)
    vno = None
    if off + 4 <= len(payload):
        (vno,) = struct.unpack_from(">I", payload, off)
    return {"realm": realm, "components": components, "name_type": name_type,
            "timestamp": timestamp, "vno8": vno8, "enctype": enctype, "key": key, "vno": vno}


def build_entry(entry):
    payload = struct.pack(">H", len(entry["components"]))
    payload += write_counted(entry["realm"])
    for component in entry["components"]:
        payload += write_counted(component)
    payload += struct.pack(">IIB", entry["name_type"], entry["timestamp"], entry["vno8"])
    payload += struct.pack(">H", entry["enctype"])
    payload += write_counted(entry["key"])
    if entry["vno"] is not None:
        payload += struct.pack(">I", entry["vno"])
    return struct.pack(">i", len(payload)) + payload


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    path, account, spns = sys.argv[1], sys.argv[2].encode(), sys.argv[3:]

    with open(path, "rb") as handle:
        data = handle.read()
    if data[:2] != b"\x05\x02":
        sys.exit(f"{path}: not a version 0x0502 keytab")

    off, entries = 2, []
    while off + 4 <= len(data):
        (size,) = struct.unpack_from(">i", data, off)
        off += 4
        if size <= 0:          # a deleted entry, its payload is still there
            off += abs(size)
            continue
        entries.append(parse_entry(data[off:off + size]))
        off += size

    sources = [e for e in entries
               if e["components"] == [account] and e["enctype"] in AES_ENCTYPES]
    if not sources:
        sys.exit(f"{path}: no AES entry found for {account.decode()}, nothing to copy")

    added = b""
    for spn in spns:
        service, _, instance = spn.partition("/")
        for source in sources:
            copy = dict(source)
            copy["components"] = [service.encode(), instance.encode()]
            added += build_entry(copy)
            print(f"  + {spn}@{source['realm'].decode()} (enctype {source['enctype']}, "
                  f"kvno {source['vno8']}) from {account.decode()}")

    with open(path, "ab") as handle:
        handle.write(added)


if __name__ == "__main__":
    main()
