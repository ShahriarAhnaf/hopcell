#!/bin/bash
# Fetches the Barlow font from Google's font repository, at one fixed version, and checks each file.
set -e
cd "$(dirname "$0")"
from=https://raw.githubusercontent.com/google/fonts/6d63f9ffb47704699f74fed2aa77f378bd908081/ofl
while read -r hash path name; do
  curl -fsSL --retry 5 "$from/$path" -o "$name"
  [ "$(git hash-object --no-filters "$name")" = "$hash" ] || { echo "$name is not the file we expected"; exit 1; }
done <<'LIST'
2f20cbe667ca5cd871410dc50dc4b1a30c1d6267 barlow/Barlow-Bold.ttf Barlow-Bold.ttf
d546e7a376da63b119bfbf67bc3e8bdee0172316 barlow/Barlow-Medium.ttf Barlow-Medium.ttf
bb3faec4e243e812b288fbfb9235b12ea781eee4 barlow/Barlow-Regular.ttf Barlow-Regular.ttf
7c974a4aa67c689a4b2a844b48f624cb4eeaa6bd barlow/Barlow-SemiBold.ttf Barlow-SemiBold.ttf
ee04b09e31e98d2509354d7003797ec6540e796f barlowsemicondensed/BarlowSemiCondensed-Bold.ttf BarlowSemiCondensed-Bold.ttf
415429b64420872f198e76cbb1d309db5bfb1df4 barlowsemicondensed/BarlowSemiCondensed-Medium.ttf BarlowSemiCondensed-Medium.ttf
473604976bc07e69c0a8e6dca63e159fac54f5fe barlowsemicondensed/BarlowSemiCondensed-Regular.ttf BarlowSemiCondensed-Regular.ttf
082c76327d21d663948c8ccd2271fa527bd0c145 barlowsemicondensed/BarlowSemiCondensed-SemiBold.ttf BarlowSemiCondensed-SemiBold.ttf
2f22ba6ca4dbc12145ae40b14c3368f387cba0e2 barlow/OFL.txt OFL-Barlow.txt
LIST
