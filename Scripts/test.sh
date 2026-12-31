#!/bin/sh
# Only local fixtures. No connections to remote machines or credential lookups.
set -eu
cd "$(dirname "$0")/.."
ulimit -c 0
umask 077
./Scripts/build.sh
bin=$(swift build -c release --show-bin-path)
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
export TIANSHU_CONFIG="$temp/environments.json"
cp Examples/environments.example.json "$TIANSHU_CONFIG"
dist/tianshu validate
dist/tianshu list --json | grep -q '"name":"dev-apps"'
expect_code() {
    expected=$1
    shift
    rc=0
    dist/tianshu "$@" >/dev/null 2>&1 || rc=$?
    test "$rc" = "$expected" || { echo "Expected $expected, got $rc" >&2; exit 1; }
}
expect_code 64 exec dev-shell
expect_code 66 check missing
expect_code 78 kube dev-shell -- get pods
printf '%s\n' '[{"name":"bad","host":"-invalid"}]' > "$TIANSHU_CONFIG"
expect_code 78 validate
rm "$TIANSHU_CONFIG"
echo 'PASS: CLI list, validate, unknown environment and invalid options'

# The smoke test compiles the actual view classes without the application entry point.
# Replace the PTY executable in the throwaway test copy only.
for file in Sources/Desktop/*.swift; do
    case "$file" in */main.swift) continue ;; esac
    sed -e '/window.setFrameAutosaveName/d' -e 's|executable = "/usr/bin/ssh"|executable = "/bin/bash"|' "$file"
    printf '\n'
done > "$temp/main.swift"
grep -q 'executable = "/bin/bash"' "$temp/main.swift"
cat Tests/Workspace.swift >> "$temp/main.swift"
cp Artwork/TianshuStar.icns "$temp/"
swiftc -I "$bin/Modules" "$temp/main.swift" "$bin/TianshuCore.build/"*.o "$bin/SwiftTerm.build/"*.o -o "$temp/check"
unset PREVIEW_DESTINATION
if [ "${1:-}" = "--preview" ]; then export PREVIEW_DESTINATION="$PWD/Artwork/Workspace.png"; fi
export HOME="$temp"
export BASH_SILENCE_DEPRECATION_WARNING=1
cd "$temp"
./check
