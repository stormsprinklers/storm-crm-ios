#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/radar-api-check.XXXXXX")
trap 'rm -rf "$CHECK_DIR"' EXIT
python3 - "$CHECK_DIR/AuthDTOs.swift" <<'PY'
from pathlib import Path
import sys
source = Path('StormCRM/Core/Auth/AuthManager.swift').read_text()
Path(sys.argv[1]).write_text('import Foundation\n' + source[source.index('struct RefreshRequest:'):])
models = Path('StormCRM/Core/Models/Models.swift').read_text()
Path(sys.argv[1]).write_text(Path(sys.argv[1]).read_text() + models[models.index('/// Current CRM wraps visit checklists;'):models.index('struct PartsRunGetResponse')])
with Path(sys.argv[1]).open("a") as output:
    output.write(models[models.index("struct CustomerDTO:"):models.index("struct CustomerCreateBody:")])
    start = models.index("struct CustomerPropertyDTO:")
    output.write(models[start:models.index("    var propertySummary:", start)] + "}\n")
PY
SWIFTC=${SWIFTC:-/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc}
"$SWIFTC" -sdk /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk -module-cache-path "$CHECK_DIR/cache" "$CHECK_DIR/AuthDTOs.swift" StormCRM/Core/AppConfig.swift StormCRM/Core/Networking/APIPath.swift StormCRM/Core/Networking/APIError.swift StormCRM/Core/Networking/JSONCoding.swift StormCRM/Core/Networking/APIClient.swift StormCRM/Features/Voice/VoiceRegistrationTokenSource.swift StormCRM/Core/Models/ServiceAddress.swift NativeTests/ServiceAddressChecks.swift NativeTests/APIClientChecks.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
