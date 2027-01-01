#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/radar-schedule.XXXXXX")
trap 'rm -rf "$CHECK_DIR"' EXIT
python3 - "$CHECK_DIR/Views.swift" <<'PY'
from pathlib import Path
import sys
root = Path('StormCRM')
models = (root / 'Core/Models/Models.swift').read_text()
output = 'import Foundation\nimport Combine\n'
for name in ('VisitDTO','CustomerSummary','PropertySummary','NamedColor','CustomerDTO','CustomersListResponse'):
    i=models.index('struct '+name+':')
    output += models[i:models.index('\n}',i)+2]+'\n'
schedule = (root / 'Features/Schedule/ScheduleView.swift').read_text()
customers = (root / 'Features/Customers/CustomersListView.swift').read_text()
output += schedule[schedule.index('@MainActor'):schedule.index('/// Context for')]
output += schedule[schedule.index('private struct ScheduleColumn'):].replace('private struct ScheduleColumn','struct ScheduleColumn')
output += customers[customers.index('@MainActor'):customers.index('struct CustomersListView:')]
Path(sys.argv[1]).write_text(output)
PY
swiftc -module-cache-path "$CHECK_DIR/cache" "$CHECK_DIR/Views.swift" StormCRM/Core/Networking/JSONCoding.swift StormCRM/Core/Networking/APIError.swift StormCRM/Features/Schedule/ScheduleTimelineGeometry.swift NativeTests/ScheduleChecks.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
