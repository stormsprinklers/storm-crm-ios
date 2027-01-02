#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/radar-estimates.XXXXXX")
trap 'rm -rf "$CHECK_DIR"' EXIT
sed '/^struct EstimateDetailDTO:/,$d' StormCRM/Core/Models/EstimateModels.swift >"$CHECK_DIR/Option.swift"
swiftc -module-cache-path "$CHECK_DIR/cache" StormCRM/Core/Networking/JSONCoding.swift \
  StormCRM/Features/Estimates/EstimateRecommendation.swift StormCRM/Features/ServicePlans/ServicePlanModels.swift \
  "$CHECK_DIR/Option.swift" NativeTests/EstimateChecks.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
