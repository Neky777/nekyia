#!/bin/bash
set -euo pipefail
out=$1
diff=$2
source_root=$3
shift 3
mkdir -p "$out"
cd "$out"
/usr/bin/swiftc -parse-as-library -module-cache-path "$out/modules" \
    "$source_root"/Sources/SwiftTermBuildInfoGenerator/*.swift -o "$out/metadata"
"$out/metadata" "$source_root" "$out/SwiftTermBuildInfo.swift" "$out/SwiftTermTerminfo.swift"
for file in "$@"; do
    sed 's/SwiftTerm\.mapColor(/LabTerm.mapColor(/g' "$file" > "${file##*/}"
done
if [[ -s "$diff" ]]; then
    /usr/bin/patch -s -f -F 0 -p1 < "$diff"
fi
