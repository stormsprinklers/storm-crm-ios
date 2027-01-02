#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/radar-library.XXXXXX")
trap 'rm -rf "$CHECK_DIR"' EXIT
swiftc -module-cache-path "$CHECK_DIR/cache" StormCRM/Core/UserRoles.swift StormCRM/Core/Networking/APIPath.swift StormCRM/Core/Networking/APIError.swift StormCRM/Core/Networking/JSONCoding.swift StormCRM/Core/Offline/OfflineLibrary.swift StormCRM/Features/Inbox/RecordingTime.swift NativeTests/OfflineLibraryChecks.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
