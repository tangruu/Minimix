# Source from a test runner before assigning bundle identifiers. Keep registration
# in the parent shell so the EXIT trap also sees parallel test copies.
test_domains=()
test_infos=()
configure_test_preferences() {
    local kind=$1 info=$2 uuid domain
    case "$kind" in tests|measure) ;; *) return 2 ;; esac
    uuid=$(/usr/bin/uuidgen) || return 1
    domain="local.minimix.$kind.$uuid"
    [[ ! -e "$HOME/Library/Preferences/$domain.plist" ]] || return 1
    /usr/bin/plutil -replace CFBundleIdentifier -string "$domain" "$info" || return 1
    test_domains+=("$domain")
    test_infos+=("$info")
}

cleanup_test_preferences() {
    local result=$? domain file index info
    trap - EXIT
    trap '' INT TERM HUP
    # A failed wait in measure.sh can leave sibling tests still writing defaults.
    wait || true
    if (( ${#test_domains[@]} == 0 )); then exit "$result"; fi
    for index in "${!test_domains[@]}"; do
        domain=${test_domains[$index]}
        info=${test_infos[$index]}
        if [[ ! "$domain" =~ ^local\.minimix\.(tests|measure)\.[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
            echo "Refusing unexpected preference domain: $domain" >&2
            if [[ $result == 0 ]]; then result=1; fi
            continue
        fi
        # Publish only finished, signed test copies, never a failed compilation.
        if [[ "$info" == build/*.app/Contents/Info.plist ]] &&
           /usr/bin/codesign --verify "${info%/Contents/Info.plist}" 2>/dev/null; then
            if ! mkdir -p build/.test-permissions ||
               ! printf '%s\n' "$info" > "build/.test-permissions/$domain.pending" ||
               ! mv "build/.test-permissions/$domain.pending" "build/.test-permissions/$domain.ready"; then
                echo "Could not record test permissions: $domain" >&2
                if [[ $result == 0 ]]; then result=1; fi
            fi
        fi
        file="$HOME/Library/Preferences/$domain.plist"
        if [[ ! -e "$file" ]] && ! /usr/bin/defaults read "$domain" >/dev/null 2>&1; then continue; fi
        # defaults delete can leave an empty binary plist on macOS.
        if ! /usr/bin/defaults delete "$domain" || ! /bin/rm -f "$file" || [[ -e "$file" ]]; then
            echo "Test preference cleanup failed: $domain" >&2
            if [[ $result == 0 ]]; then result=1; fi
        fi
    done
    exit "$result"
}

trap cleanup_test_preferences EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
