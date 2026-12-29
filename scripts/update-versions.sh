#!/bin/bash
set -euo pipefail

sources="$(dirname "$0")/sources.txt"
out="$1"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$out"

auth=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
    auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

warn() { echo "::warning::$*"; }

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1"
    else shasum -a 256 "$1"
    fi | cut -d ' ' -f 1
}

update_tool() {

    local name="$1" repo="$2"
    local manifest="$out/$name.txt"
    touch "$manifest"
    : > "$tmp/assets"

    page=1
    while :; do
        response=$(
            curl -fsSL \
                -H "Accept: application/vnd.github+json" \
                ${auth[@]+"${auth[@]}"} \
                "https://api.github.com/repos/$repo/releases?per_page=100&page=$page"
        ) || exit 1

        grep -q '"tag_name":' <<< "$response" || break

        awk '
            function value(s) {
                sub(/^ *"[^"]*": *"?/, "", s); sub(/"?,? *$/, "", s); return s
            }
            /^ *"tag_name":/                 { tag = value($0); skip = 0 }
            /^ *"(draft|prerelease)": *true/ { skip = 1 }
            /^ *"name":/                     { file = value($0); digest = "-" }
            /^ *"digest": *"sha256:/         { digest = value($0); sub(/^sha256:/, "", digest) }
            /^ *"browser_download_url":/     {
                if (!skip) print tag "|" file "|" value($0) "|" digest
            }
        ' <<<"$response" >>"$tmp/assets"

        ((page++))
    done

    [ -s "$tmp/assets" ] || { echo "No assets found for $repo" >&2; exit 1; }

    # 2. Validate and record each new version/platform
    while IFS='|' read -r tag file url digest; do
        case "$file" in
            *_macOS_arm64.zip)    platform="darwin-arm64" ;;
            *_macOS_amd64.zip)    platform="darwin-x64" ;;
            *_linux_arm64.tar.gz) platform="linux-arm64" ;;
            *_linux_amd64.tar.gz) platform="linux-x64" ;;
            *) continue ;;
        esac
        version="${tag#v}"

        # Already recorded: never overwrite, only report changes
        old=$(awk -v v="$version" -v p="$platform" \
            '$1 "" == v "" && $2 == p { print $4 }' "$manifest")
        if [ -n "$old" ]; then
            if [ "$digest" != "-" ] && [ "$digest" != "$old" ]; then
                warn "Checksum CHANGED for $file, keeping the recorded one"
            fi
            continue
        fi

        # Publisher's checksum file
        published=$(
            curl -fsSL "${url%/*}/${name}_${version}_checksums.txt" </dev/null |
                awk -v f="$file" '$2 == f || $2 == "*" f { print $1 }'
        ) || published=""

        if [ "$digest" != "-" ] && [ -n "$published" ] && [ "$digest" != "$published" ]; then
            warn "Checksum sources disagree for $file, skipping"
            continue
        fi

        sum="$published"
        [ -n "$sum" ] || sum="$digest"

        # Nothing published: download and compute it
        if [ "$sum" = "-" ]; then
            curl -fsSL "$url" -o "$tmp/download" </dev/null ||
                { warn "Could not download $file"; continue; }
            sum=$(sha256 "$tmp/download")
        fi

        [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || { warn "Invalid checksum for $file"; continue; }

        printf '%s %s %s %s\n' "$version" "$platform" "$url" "$sum" >>"$manifest"
        echo "Added $version $platform"
    done <"$tmp/assets"

    sort -k1,1Vr -k2,2 -o "$manifest" "$manifest"

}

while read -r name repo <&3 || [ -n "$name" ]; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    ( update_tool "$name" "$repo" ) || warn "Could not update $name"
done 3<"$sources"