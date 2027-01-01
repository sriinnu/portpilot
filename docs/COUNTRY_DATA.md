# Offline country data

IP geolocation by [DB-IP](https://db-ip.com), © DB-IP, licensed under
[Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/).
The December 2026 edition of [IP to Country Lite](https://db-ip.com/db/download/ip-to-country-lite)
is redistributed in a modified format. DB-IP does not endorse PortPilot.
The data license applies to the country index separately from the app code.

The offline index contains all 711,243 IPv4 and IPv6 ranges. It drops
redundant end addresses after checking that the CSV covers each family
from beginning to end without gaps or overlaps. The header contains the
four bytes `PPC1` and two unsigned big-endian 32-bit row counts for IPv4
then IPv6. Each sorted record contains the network-order start address
and two ASCII country bytes. `ZZ` means unknown. Local and special-use
addresses are filtered separately.

## Reproduce the bundled asset

Download [the original archive](https://download.db-ip.com/free/dbip-country-lite-2026-12.csv.gz)
from the publisher. The published checksum applies to the decompressed CSV.
Run the following from the repository root with the archive in Downloads.

```sh
mkdir -p build
gzip -dc ~/Downloads/dbip-country-lite-2026-12.csv.gz > build/countries.csv
shasum -a 256 build/countries.csv
python3 scripts/build_country_index.py build/countries.csv
swift test --disable-automatic-resolution --skip-update --filter EndpointCountryTests
```

| File | SHA-256 |
| --- | --- |
| Publisher gzip | `903c1c7f052b5a42683c5b81190b4017a1f6356de6950fe7ef6218960684792d` |
| Uncompressed CSV | `e6737dffa9fa0b5586ae25ccfebfd8fcc3d81bcc85e842735d414495a1c50fa0` |
| Bundled index | `9501a8c7bfba4e480f0f35f576eb7f58e25ebd04fc32f0759b14a6da1dfb061a` |

The packer is offline and checks the pinned CSV hash. To refresh a release,
verify the new download against DB-IP, review the data license, update the
pin, metadata, tests and attribution, then rebuild the index. PortPilot
also accepts [local CSV overrides](NETWORK_CONTROLS.md#map-remote-endpoints).
