#!/usr/bin/env python3
"""Pack a verified, complete DB-IP Country Lite CSV into the offline map asset.

Input is the uncompressed CSV. This tool performs no downloads. Verify the
publisher's checksum before updating the pinned release and attribution.
"""
import hashlib
import ipaddress
from pathlib import Path
import struct
import sys

CSV_SHA256 = "e6737dffa9fa0b5586ae25ccfebfd8fcc3d81bcc85e842735d414495a1c50fa0"
OUTPUT = (Path(__file__).resolve().parents[1] /
          "Sources/PortPilot/Assets.xcassets/CountryRanges.dataset/countries.bin")


def pack(source):
    raw = source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != CSV_SHA256:
        raise ValueError("Expected the verified December 2026 DB-IP Country Lite CSV")
    tables = {4: bytearray(), 6: bytearray()}
    expected = {4: 0, 6: 0}
    counts = {4: 0, 6: 0}
    for line in raw.splitlines():
        start, end, country = line.split(b",")
        first = ipaddress.ip_address(start.decode("ascii"))
        last = ipaddress.ip_address(end.decode("ascii"))
        family = first.version
        if first.version != last.version or first > last or int(first) != expected[family]:
            raise ValueError("Country ranges must partition each address family in order")
        if len(country) != 2 or not country.isalpha() or not country.isupper():
            raise ValueError("Invalid country code")
        tables[family].extend(first.packed + country)
        expected[family] = int(last) + 1
        counts[family] += 1
    if expected != {4: 1 << 32, 6: 1 << 128}:
        raise ValueError("Missing address ranges")
    # The next start is the exclusive end. The final row runs to the end of its family.
    return struct.pack(">4sII", b"PPC1", counts[4], counts[6]) + tables[4] + tables[6]


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/build_country_index.py path/to/uncompressed.csv")
    index = pack(Path(sys.argv[1]))
    OUTPUT.write_bytes(index)
    print("Wrote", len(index), "bytes. SHA-256", hashlib.sha256(index).hexdigest())
