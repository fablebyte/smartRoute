#!/bin/zsh
set -eu
cd "$(dirname "$0")"
folder="$(mktemp -d "${TMPDIR:-/tmp}/duallink-tests.XXXXXX")"
flags=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "${MODULE_CACHE:-$folder/modules}")
swiftc "${flags[@]}" -typecheck Sources/*.swift
swiftc "${flags[@]}" Sources/Models.swift Sources/Discovery.swift Sources/ClashStatus.swift Sources/ProxyStatus.swift Sources/Planner.swift Tests/Checks.swift -o "$folder/Checks"
"$folder/Checks"
swiftc "${flags[@]}" Sources/Models.swift Sources/Discovery.swift Sources/ClashStatus.swift Sources/ProxyStatus.swift Sources/Planner.swift Sources/Admin.swift Tests/CommandTests.swift -o "$folder/CommandTests"
"$folder/CommandTests"
swiftc "${flags[@]}" Sources/Models.swift Sources/Discovery.swift Sources/ClashStatus.swift Tests/ClashStatusTests.swift -o "$folder/ClashStatusTests"
"$folder/ClashStatusTests"
swiftc "${flags[@]}" Sources/Models.swift Sources/Discovery.swift Sources/ClashStatus.swift Sources/ProxyStatus.swift Tests/ProxyStatusTests.swift -o "$folder/ProxyStatusTests"
"$folder/ProxyStatusTests"
swiftc "${flags[@]}" Sources/GitHubProbe.swift Tests/GitHubProbeTests.swift -o "$folder/GitHubProbeTests"
"$folder/GitHubProbeTests"
