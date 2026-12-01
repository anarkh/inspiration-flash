#!/usr/bin/env bash
set -euo pipefail
project_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$project_directory"
mkdir -p .build/clang-cache .build/swift-cache
export CLANG_MODULE_CACHE_PATH="$project_directory/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_directory/.build/swift-cache"
exec swift test --disable-sandbox --build-system native --cache-path "$project_directory/.build/shared-cache" "$@"
