#!/usr/bin/env bash
# End-to-end check of self-update: an installed copy replaces itself with a newer release signed by
# the same signer, and refuses a newer one signed by anyone else.
# Uses a throwaway signing identity, a local feed and temp directories. It never touches the
# installed BarCut, its history or the login keychain.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release 2>&1 | tail -1
work="$(mktemp -d /tmp/barcut-update.XXXXXX)"
keychain="$work/signing.keychain-db"
install="$work/install/BarCut.app"
feed="$work/feed"
mkdir -p "$work/install" "$feed" "$work/store" "$work/shots"

cleanup() {
    pkill -f "$install/Contents/MacOS/BarCut" 2>/dev/null || true
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
fail() { echo "FAIL: $*"; exit 1; }

# A signer that exists only for this run. Its requirement names the certificate, the way a
# Developer ID requirement names the team.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=BarCut Update Test" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/identity.p12" -passout pass:barcut
security create-keychain -p barcut "$keychain"
security unlock-keychain -p barcut "$keychain"
security import "$work/identity.p12" -k "$keychain" -P barcut -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k barcut "$keychain" >/dev/null

# make_app <folder> <version> <signer>: a bundle with no icon, which the update does not need.
make_app() {
    local app="$1/BarCut.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS"
    cp Info.plist "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $2" "$app/Contents/Info.plist"
    cp .build/release/BarCut "$app/Contents/MacOS/BarCut"
    if [ "$3" = "-" ]; then
        codesign --force --sign - "$app" 2>/dev/null
    else
        codesign --force --keychain "$keychain" --sign "$3" "$app" 2>/dev/null
    fi
}

# publish <version> <signer>: what the feed offers as the latest release.
publish() {
    rm -rf "$work/release"; mkdir -p "$work/release"
    make_app "$work/release" "$1" "$2"
    rm -f "$feed/BarCut.zip"
    ditto -c -k --keepParent "$work/release/BarCut.app" "$feed/BarCut.zip"
    printf '{"tag_name":"v%s","assets":[{"name":"BarCut.zip","browser_download_url":"file://%s/BarCut.zip"}]}' "$1" "$feed" > "$feed/latest.json"
}

launch() {
    BARCUT_UPDATE_FEED="file://$feed/latest.json" BARCUT_STORE_DIR="$work/store" BARCUT_SCREENSHOT_DIR="$work/shots" \
        BARCUT_POLL_CLIPBOARD=0 BARCUT_SHORTCUT=0 "$install/Contents/MacOS/BarCut" >"$work/app.log" 2>&1 &
    echo $!
}
# refusal <pid>: why that copy turned the offered release down, from its log.
refusal() {
    log show --last 30s --style compact --predicate 'subsystem == "com.williamlarsten.BarCut" AND category == "update"' 2>/dev/null \
        | grep "BarCut\[$1:" | grep -o 'update check failed: [A-Za-z]*' | tail -1 || true
}
installed_version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$install/Contents/Info.plist"; }
running_pid() { pgrep -f "$install/Contents/MacOS/BarCut" | head -1 || true; }

[ "$(defaults read com.williamlarsten.BarCut automaticUpdatesEnabled 2>/dev/null || echo 1)" = 1 ] \
    || fail "Update Automatically is off for this user, so the check cannot run"

echo "1. a newer release from the same signer"
make_app "$work/install" 1.0.0 "BarCut Update Test"
publish 2.0.0 "BarCut Update Test"
first=$(launch)
for _ in $(seq 1 60); do
    sleep 0.5
    pid=$(running_pid)
    if [ "$(installed_version)" = 2.0.0 ] && [ -n "$pid" ] && [ "$pid" != "$first" ]; then break; fi
done
[ "$(installed_version)" = 2.0.0 ] || fail "the installed copy is still $(installed_version)"
[ -n "$pid" ] && [ "$pid" != "$first" ] || fail "the new copy did not start"
ps eww -o command= -p "$pid" | grep -q "BARCUT_STORE_DIR=$work/store" || fail "the new copy lost its overrides"
echo "   1.0.0 (pid $first) replaced itself with 2.0.0 (pid $pid)"
sleep 3
[ "$(running_pid)" = "$pid" ] || fail "the new copy restarted again"
echo "   2.0.0 stayed up, with nothing newer to install"
kill "$pid"; sleep 0.5

echo "2. a newer release from another signer"
make_app "$work/install" 1.0.0 "BarCut Update Test"
publish 3.0.0 -
first=$(launch)
sleep 8
[ "$(installed_version)" = 1.0.0 ] || fail "installed a release signed by someone else"
[ "$(running_pid)" = "$first" ] || fail "the running copy went away"
[ "$(refusal "$first")" = "update check failed: signedBySomeoneElse" ] || fail "refused for another reason: $(refusal "$first")"
echo "   1.0.0 (pid $first) kept running and refused 3.0.0"
kill "$first"; sleep 0.5

echo "3. an older release from the same signer"
make_app "$work/install" 2.0.0 "BarCut Update Test"
publish 1.0.0 "BarCut Update Test"
# The feed claims a newer version than the archive holds, the way a replayed old release would.
sed -i '' 's/"v1.0.0"/"v9.0.0"/' "$feed/latest.json"
first=$(launch)
sleep 8
[ "$(installed_version)" = 2.0.0 ] || fail "went back to an older release"
[ "$(running_pid)" = "$first" ] || fail "the running copy went away"
[ "$(refusal "$first")" = "update check failed: notNewer" ] || fail "refused for another reason: $(refusal "$first")"
echo "   2.0.0 (pid $first) kept running and refused 1.0.0 offered as 9.0.0"
kill "$first"

echo "PASS"
