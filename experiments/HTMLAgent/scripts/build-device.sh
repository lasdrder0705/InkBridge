#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LAB_OUTPUT="${LAB_OUTPUT:-$PWD/build}"
python3 scripts/device-project.py
project="$LAB_OUTPUT/device"
options=(CODE_SIGNING_ALLOWED=NO)
configuration=Release
destination="generic/platform=iOS"
if [[ -n "${DEVICE_ID:-}" && -n "${DEVELOPMENT_TEAM:-}" ]]; then
    options=(-allowProvisioningUpdates DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
    configuration=Debug
    destination="platform=iOS,id=$DEVICE_ID"
fi
xcodebuild -project "$project/InkHTMLLab.xcodeproj" -scheme InkHTMLLab \
    -configuration "$configuration" -destination "$destination" -derivedDataPath "$project/Derived" \
    "${options[@]}" build
echo "构建完成 $project/Derived/Build/Products/$configuration-iphoneos/InkHTMLLab.app"
