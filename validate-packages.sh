#!/usr/bin/env bash
# Check pacman-packages.txt before `docker build`, so a bad list fails here
# in seconds instead of minutes into the build.
#
# Runs on any machine with bash (Linux, macOS, WSL, Git Bash); no Arch needed.
#
#   1. Lint (always, no dependencies): file format and package-name syntax,
#      duplicates, and overlap with core-packages.txt.
#   2. Resolve (needs Docker): in a throwaway container from the Dockerfile's
#      base image, pacman resolves core + your packages in ONE transaction,
#      with the same flags as the build. Missing packages, unsatisfiable
#      dependencies, and conflicts (with each other or with core) are caught.
#      Nothing is downloaded or installed: the downloader is set to
#      /bin/false, and pacman does all its checks before it downloads.
#   2b. Without Docker: falls back to the archlinux.org web API, which can
#      confirm names and groups exist but cannot check dependencies or
#      conflicts.
#
# Usage: ./validate-packages.sh [--lint-only] [--no-docker] [FILE]
#   FILE defaults to pacman-packages.txt, or the .example if that's missing.
# Exit status: 0 valid, 1 invalid, 2 usage/environment error.

set -u

here="$(cd "$(dirname "$0")" && pwd)"
core_file="$here/core-packages.txt"
dockerfile="$here/Dockerfile"
lint_only=0
use_docker=1
file=""

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --lint-only) lint_only=1 ;;
        --no-docker) use_docker=0 ;;
        -h|--help) usage ;;
        -*) echo "Unknown option: $1" >&2; usage ;;
        *) [ -z "$file" ] || usage; file="$1" ;;
    esac
    shift
done

if [ -z "$file" ]; then
    if [ -f "$here/pacman-packages.txt" ]; then
        file="$here/pacman-packages.txt"
    else
        file="$here/pacman-packages.txt.example"
        echo "note: pacman-packages.txt not found; checking the example the build would use."
    fi
fi

if [ -t 1 ]; then red=$'\033[31m'; yel=$'\033[33m'; grn=$'\033[32m'; off=$'\033[0m'
else red=; yel=; grn=; off=; fi
err()  { echo "${red}error:${off} $*"; }
warn() { echo "${yel}warning:${off} $*"; }

[ -f "$file" ] || { err "no such file: $file"; exit 2; }
[ -f "$core_file" ] || { err "missing $core_file"; exit 2; }

# Same parse as the Dockerfile: strip CR and comments, split on whitespace.
# This variant prints "line<TAB>name" so errors can point at a line.
parse_numbered() { awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print NR "\t" $i}' "$1"; }
parse()          { awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print $i}' "$1"; }

name="$(basename "$file")"
errors=0

# ---- 1. lint --------------------------------------------------------------
# Arch package names: lowercase alphanumerics and @ . _ + -, not starting with
# '-' or '.'. Optionally prefixed by a repo, as in extra/firefox.
bad="$(parse_numbered "$file" | awk -F'\t' '
    $2 !~ /^([a-z0-9][a-z0-9._-]*\/)?[a-z0-9@_+][a-z0-9@._+-]*$/ { print }')"
if [ -n "$bad" ]; then
    while IFS="$(printf '\t')" read -r line pkg; do
        err "$name:$line: '$pkg' is not a valid package name"
        case "$pkg" in
            *[A-Z]*) echo "       package names are lowercase" ;;
            -*)      echo "       options like '$pkg' can't go in the list" ;;
            *[\;\&\|\$\`\(\)\<\>\"\'\\]*) echo "       shell characters aren't allowed" ;;
        esac
        errors=$((errors + 1))
    done <<EOF
$bad
EOF
fi

dups="$(parse_numbered "$file" | awk -F'\t' '{ n=$2; sub(/^.*\//,"",n) }
    seen[n] { print $1 "\t" $2 "\t" seen[n]; next } { seen[n]=$1 }')"
if [ -n "$dups" ]; then
    while IFS="$(printf '\t')" read -r line pkg first; do
        warn "$name:$line: '$pkg' is already listed on line $first"
    done <<EOF
$dups
EOF
fi

overlap="$(parse "$core_file" | awk 'NR==FNR { core[$1]=1; next }
    { n=$2; sub(/^.*\//,"",n) } core[n] { print $1 "\t" $2 }' - <(parse_numbered "$file") 2>/dev/null)"
if [ -n "$overlap" ]; then
    while IFS="$(printf '\t')" read -r line pkg; do
        warn "$name:$line: '$pkg' is already in core-packages.txt (harmless)"
    done <<EOF
$overlap
EOF
fi

user_pkgs="$(parse "$file" | tr '\n' ' ')"
core_pkgs="$(parse "$core_file" | tr '\n' ' ')"
count="$(parse "$file" | wc -l | tr -d ' ')"

if [ "$errors" -gt 0 ]; then
    echo "${red}$name: $errors error(s); fix these first.${off}"
    exit 1
fi
if [ "$count" -eq 0 ]; then
    echo "${grn}$name has no packages; the build will install only core.${off}"
    exit 0
fi
echo "lint: $count package(s) in $name look well-formed."
[ "$lint_only" -eq 1 ] && exit 0

# ---- 2. resolve with pacman in Docker --------------------------------------
base_image="$(awk 'toupper($1)=="FROM" { print $2; exit }' "$dockerfile")"
base_image="${base_image:-archlinux:latest}"

have_docker() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

if [ "$use_docker" -eq 1 ] && have_docker; then
    echo "resolve: checking core + $name against the Arch repos in $base_image ..."
    # The container script prints pacman's output, then a final RESULT line.
    out="$(docker run --rm -i "$base_image" bash -s -- $core_pkgs -- $user_pkgs 2>&1 <<'EOS'
core=(); user=(); seen_sep=0
for a in "$@"; do
    if [ "$a" = "--" ]; then seen_sep=1; continue; fi
    if [ "$seen_sep" = 1 ]; then user+=("$a"); else core+=("$a"); fi
done
if ! pacman -Sy --noconfirm >/tmp/sync.log 2>&1; then
    cat /tmp/sync.log; echo "RESULT sync-failed"; exit 0
fi
sed '/^\[options\]/a XferCommand = /bin/false %u %o' /etc/pacman.conf > /tmp/pacman.conf
# Same flags as the build. --noconfirm also picks the same defaults for
# group members and providers that the build will.
pacman --config /tmp/pacman.conf -Su --noconfirm --needed "${core[@]}" "${user[@]}" >/tmp/tx.log 2>&1
if grep -q -e '^:: Retrieving packages' -e 'there is nothing to do' /tmp/tx.log; then
    echo "RESULT ok"
else
    grep -E '^(error|warning|::)' /tmp/tx.log | grep -v -e 'external downloader' -e 'up to date -- skipping' -e 'providers available' -e '^:: Repository ' -e 'Starting full system upgrade'
    # Pinpoint which of the user's names don't exist (pacman stops at the first).
    for p in "${user[@]}"; do
        pacman -Sp --noconfirm --print-format '' "$p" >/dev/null 2>&1 || echo "NOTFOUND $p"
    done
    echo "RESULT fail"
fi
EOS
)"
    result="$(printf '%s\n' "$out" | awk '/^RESULT /{ print $2 }' | tail -n 1)"
    case "$result" in
        ok)
            echo "${grn}OK: the build's package install will succeed with $name.${off}"
            echo "(Against today's repos. Arch updates constantly, so check again if you build much later.)"
            exit 0 ;;
        fail)
            missing="$(printf '%s\n' "$out" | awk '/^NOTFOUND /{ print $2 }')"
            printf '%s\n' "$out" | grep -v -e '^RESULT ' -e '^NOTFOUND ' | sed 's/^/  pacman: /'
            for p in $missing; do
                line="$(parse_numbered "$file" | awk -F'\t' -v p="$p" '$2==p { print $1; exit }')"
                err "$name:${line:-?}: '$p' was not found in the official repos (AUR packages can't be installed)"
            done
            if printf '%s\n' "$out" | grep -q 'conflict'; then
                err "packages conflict (see the pacman output above). Remove one of each conflicting pair."
            fi
            echo "${red}FAILED: docker build would fail installing packages from $name.${off}"
            exit 1 ;;
        sync-failed)
            printf '%s\n' "$out" | grep -v '^RESULT ' | sed 's/^/  pacman: /'
            err "couldn't download the package databases (network?)."
            exit 2 ;;
        *)
            printf '%s\n' "$out" | tail -n 20 | sed 's/^/  docker: /'
            err "the Docker check didn't complete."
            exit 2 ;;
    esac
fi

# ---- 2b. fallback: archlinux.org API ---------------------------------------
[ "$use_docker" -eq 1 ] && warn "Docker isn't available; checking names on archlinux.org (no dependency or conflict check)."
if ! command -v curl >/dev/null 2>&1; then
    err "neither Docker nor curl is available; only the lint check ran."
    exit 2
fi
missing=0
for p in $user_pkgs; do
    n="${p##*/}"
    # Exact package name?
    json="$(curl -fsS --max-time 15 "https://archlinux.org/packages/search/json/?name=$n" 2>/dev/null)" || {
        err "couldn't reach archlinux.org"; exit 2; }
    case "$json" in *'"pkgname"'*) continue ;; esac
    # Package group?
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://archlinux.org/groups/x86_64/$n/")"
    [ "$code" = 200 ] && continue
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://archlinux.org/groups/any/$n/")"
    [ "$code" = 200 ] && continue
    line="$(parse_numbered "$file" | awk -F'\t' -v p="$p" '$2==p { print $1; exit }')"
    warn "$name:${line:-?}: '$p' isn't a package or group in the official repos (could still be a virtual package like ttf-font; only the Docker check can tell)"
    missing=$((missing + 1))
done
if [ "$missing" -gt 0 ]; then
    echo "${red}$missing name(s) not found. Run with Docker for a definitive answer.${off}"
    exit 1
fi
echo "${grn}Names OK.${off} Dependencies and conflicts were NOT checked (needs Docker)."
exit 0
