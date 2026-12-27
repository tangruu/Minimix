#!/bin/bash
# Run from the repository root after testing, before committing.
set -euo pipefail
queue=build/.test-permissions
[[ -d "$queue" ]] || exit 0
if [[ -L build || -L "$queue" ]]; then
    echo "Refusing a symlinked test queue." >&2
    exit 1
fi

reset_test_copy() {
    local record=$1 domain info app actual
    domain=${record##*/}
    domain=${domain%.ready}
    [[ "$domain" != local.tangru.minimix && "$domain" != "$production" ]] || return 1
    [[ "$domain" =~ ^local\.minimix\.(tests|measure)\.[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]] || return 1
    [[ -f "$record" && ! -L "$record" ]] || return 1
    IFS= read -r info < "$record" || return 1
    [[ "$info" == build/*.app/Contents/Info.plist && "$info" != */../* && ! -L "$info" ]] || return 1
    app=${info%/Contents/Info.plist}
    [[ "$(cd "$app/Contents" && pwd -P)" == "$(pwd -P)/$app/Contents" ]] || return 1
    actual=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$info") || return 1
    [[ "$actual" == "$domain" ]] || return 1
    /usr/bin/codesign --verify --strict "$app" || return 1
    /usr/bin/tccutil reset All "$domain" || return 1
    /bin/rm "$record"
}

production=$(/usr/bin/plutil -extract CFBundleIdentifier raw Resources/Info.plist)
result=0
shopt -s nullglob
for record in "$queue"/*.ready; do
    if ! reset_test_copy "$record"; then
        echo "Test permission cleanup incomplete. Check $record" >&2
        result=1
    fi
done
exit "$result"
