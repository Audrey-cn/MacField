# Sourced by build.sh. The GUI uses a single whole-module swift-frontend invocation.
xe_intent_flags() {
    local toolchain="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain"
    python3 -B - "$toolchain/usr/share/swift/SwiftConstantValues/AppIntents.json" > "$1/intent-protocols.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
json.dump(data["constValueProtocols"] if isinstance(data, dict) else data, sys.stdout)
PY
    intent_flags=(
        -const-gather-protocols-file "$1/intent-protocols.json"
        -emit-const-values-path "$1/XeControl.swiftconstvalues"
    )
}

xe_intent_metadata() {
    local work=$1 resources=$2 arch=$3 source build
    local toolchain="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain"
    shift 3
    build=$(xcodebuild -version | awk '/^Build version / {print $3}')
    [[ -n "$build" && -s "$work/XeControl.swiftconstvalues" ]] || return 1
    printf '%s\n' "$work/XeControl.swiftconstvalues" > "$work/intent-values.list"
    for source in "$@"; do
        case "$source" in
            /*.swift) printf '%s\n' "$source" ;;
            *.swift) printf '%s\n' "$PWD/$source" ;;
        esac
    done > "$work/intent-sources.list"
    "$toolchain/usr/bin/appintentsmetadataprocessor" \
        --output "$resources" --toolchain-dir "$toolchain" --module-name XeControl \
        --sdk-root "$SDKROOT" --xcode-version "$build" --platform-family macOS \
        --deployment-target 14.0 --target-triple "$arch-apple-macos14.0" \
        --source-file-list "$work/intent-sources.list" --swift-const-vals-list "$work/intent-values.list" \
        --force || return 1
    [[ -s "$resources/Metadata.appintents/extract.actionsdata" ]]
}
