#!/usr/bin/env bash
# Check your package lists before `docker build`, so a bad list fails here in
# seconds instead of minutes into the build.
#
# Runs on any machine with bash (Linux, macOS, WSL, Git Bash); no Arch needed.
#
# Checks pacman-packages.txt (official repos) and aur-packages.txt (AUR).
# Missing files fall back to the .example the build would use.
#
#   1. Lint (always, no dependencies): name syntax, duplicates, overlap with
#      core-packages.txt and between the two lists.
#   2. Resolve (needs Docker): in a throwaway container from the Dockerfile's
#      base image, with nothing downloaded or installed:
#      - pacman resolves core + your repo packages in ONE transaction, with
#        the build's flags: missing packages, unmet dependencies, conflicts.
#      - every AUR package's dependencies are followed through the repos and
#        the AUR (including "provides"), and its runtime dependencies are
#        checked for conflicts with everything else in the image.
#      An AUR package can still fail to *compile*; only the build can show
#      that.
#   2b. Without Docker: name checks only, via archlinux.org and the AUR API.
#
# Usage: ./validate-packages.sh [--lint-only] [--no-docker]
#                               [--pacman FILE] [--aur FILE] [FILE]
#   A bare FILE is the same as --pacman FILE.
# Exit status: 0 valid, 1 invalid, 2 the check couldn't run.

set -u

here="$(cd "$(dirname "$0")" && pwd)"
core_file="$here/core-packages.txt"
dockerfile="$here/Dockerfile"
lint_only=0
use_docker=1
pac_file=""
aur_file=""

usage() { sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --lint-only) lint_only=1 ;;
        --no-docker) use_docker=0 ;;
        --pacman) [ $# -ge 2 ] || usage; pac_file="$2"; shift ;;
        --aur)    [ $# -ge 2 ] || usage; aur_file="$2"; shift ;;
        -h|--help) usage ;;
        -*) echo "Unknown option: $1" >&2; usage ;;
        *) [ -z "$pac_file" ] || usage; pac_file="$1" ;;
    esac
    shift
done

pick() {  # pick <explicit> <basename>: explicit file, else real file, else example
    if [ -n "$1" ]; then echo "$1"
    elif [ -f "$here/$2" ]; then echo "$here/$2"
    else echo "$here/$2.example"; fi
}
pac_file="$(pick "$pac_file" pacman-packages.txt)"
aur_file="$(pick "$aur_file" aur-packages.txt)"

if [ -t 1 ]; then red=$'\033[31m'; yel=$'\033[33m'; grn=$'\033[32m'; dim=$'\033[2m'; off=$'\033[0m'
else red=; yel=; grn=; dim=; off=; fi
err()  { echo "${red}error:${off} $*"; }
warn() { echo "${yel}warning:${off} $*"; }

for f in "$core_file" "$pac_file" "$aur_file"; do
    [ -f "$f" ] || { err "no such file: $f"; exit 2; }
done
case "$pac_file" in *.example) echo "note: no pacman-packages.txt; checking the example the build would use." ;; esac
case "$aur_file" in *.example) echo "note: no aur-packages.txt; checking the example the build would use." ;; esac

# Same parse as the Dockerfile: strip CR and comments, split on whitespace.
# parse_numbered prints "line<TAB>name" so messages can point at a line.
parse_numbered() { awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print NR "\t" $i}' "$1"; }
parse()          { awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print $i}' "$1"; }
line_of()        { parse_numbered "$1" | awk -F'\t' -v p="$2" '$2==p { print $1; exit }'; }

pac_name="$(basename "$pac_file")"
aur_name="$(basename "$aur_file")"
errors=0

# ---- 1. lint --------------------------------------------------------------
# lint <file> <allow_repo_prefix>
lint() {
    local file="$1" name; name="$(basename "$1")"
    # Arch package names: lowercase alphanumerics and @ . _ + -, not starting
    # with '-' or '.'. Repo packages may be prefixed by a repo (extra/firefox).
    local re='^[a-z0-9@_+][a-z0-9@._+-]*$'
    [ "$2" = 1 ] && re='^([a-z0-9][a-z0-9._-]*[/])?[a-z0-9@_+][a-z0-9@._+-]*$'
    local bad line pkg first
    bad="$(parse_numbered "$file" | awk -F'\t' -v re="$re" '$2 !~ re { print }')"
    if [ -n "$bad" ]; then
        while IFS="$(printf '\t')" read -r line pkg; do
            err "$name:$line: '$pkg' is not a valid package name"
            case "$pkg" in
                *[A-Z]*) echo "       package names are lowercase" ;;
                -*)      echo "       options like '$pkg' can't go in the list" ;;
                */*)     echo "       repo prefixes like '${pkg%%/*}/' only work in pacman-packages.txt" ;;
                *[\;\&\|\$\`\(\)\<\>\"\'\\]*) echo "       shell characters aren't allowed" ;;
            esac
            errors=$((errors + 1))
        done <<EOF
$bad
EOF
    fi
    local dups
    dups="$(parse_numbered "$file" | awk -F'\t' '{ n=$2; sub(/^.*\//,"",n) }
        seen[n] { print $1 "\t" $2 "\t" seen[n]; next } { seen[n]=$1 }')"
    if [ -n "$dups" ]; then
        while IFS="$(printf '\t')" read -r line pkg first; do
            warn "$name:$line: '$pkg' is already listed on line $first"
        done <<EOF
$dups
EOF
    fi
}
# overlap <file> <other-file> <message>: names in file that are also in other
overlap() {
    local line pkg out
    out="$(parse "$2" | sed 's#^.*/##' | awk 'NR==FNR { o[$1]=1; next }
        { n=$2; sub(/^.*\//,"",n) } o[n] { print $1 "\t" $2 }' - <(parse_numbered "$1") 2>/dev/null)"
    [ -n "$out" ] || return 0
    while IFS="$(printf '\t')" read -r line pkg; do
        "$4" "$(basename "$1"):$line: '$pkg' $3"
        [ "$4" = err ] && errors=$((errors + 1))
    done <<EOF
$out
EOF
}

lint "$pac_file" 1
lint "$aur_file" 0
overlap "$pac_file" "$core_file" "is already in core-packages.txt (harmless)" warn
overlap "$aur_file" "$core_file" "is in core-packages.txt, which comes from the official repos; remove it here" err
overlap "$aur_file" "$pac_file" "is also in $pac_name; keep it in one list" err

pac_pkgs="$(parse "$pac_file" | tr '\n' ' ')"
aur_pkgs="$(parse "$aur_file" | tr '\n' ' ')"
core_pkgs="$(parse "$core_file" | tr '\n' ' ')"
pac_count="$(parse "$pac_file" | wc -l | tr -d ' ')"
aur_count="$(parse "$aur_file" | wc -l | tr -d ' ')"

if [ "$errors" -gt 0 ]; then
    echo "${red}$errors error(s); fix these first.${off}"
    exit 1
fi
echo "lint: $pac_count repo package(s) in $pac_name, $aur_count AUR package(s) in $aur_name look well-formed."
[ "$lint_only" -eq 1 ] && exit 0
if [ "$pac_count" -eq 0 ] && [ "$aur_count" -eq 0 ]; then
    echo "${grn}No extra packages; the build will install only core.${off}"
    exit 0
fi

# ---- 2. resolve in Docker ---------------------------------------------------
base_image="$(awk 'toupper($1)=="FROM" { print $2; exit }' "$dockerfile")"
base_image="${base_image:-archlinux:latest}"
have_docker() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

if [ "$use_docker" -eq 1 ] && have_docker; then
    echo "resolve: checking against the Arch repos and the AUR in $base_image ..."
    # The container script prints tagged lines; the host side formats them.
    out="$(docker run --rm -i "$base_image" bash -s -- $core_pkgs --user $pac_pkgs --aur $aur_pkgs 2>&1 <<'EOS'
set -u
core=(); user=(); aur=(); mode=core
for a in "$@"; do
    case "$a" in --user) mode=user; continue ;; --aur) mode=aur; continue ;; esac
    case "$mode" in core) core+=("$a") ;; user) user+=("$a") ;; aur) aur+=("$a") ;; esac
done
say() { printf '%s\n' "$*"; }

if ! pacman -Sy --noconfirm >/tmp/sync.log 2>&1; then
    sed 's/^/LOG /' /tmp/sync.log; say "FATAL couldn't download the package databases (network?)"; exit 0
fi
# Downloader = /bin/false: pacman does every check, then fails to download.
sed '/^\[options\]/a XferCommand = /bin/false %u %o' /etc/pacman.conf > /tmp/pacman.conf
noise='external downloader|up to date -- skipping|providers available|^:: Repository |Starting full system upgrade'
tx() {  # tx <log> pkgs...: same flags as the build; true if it would succeed
    local log="$1"; shift
    pacman --config /tmp/pacman.conf -Su --noconfirm --needed "$@" >"$log" 2>&1
    grep -q -e '^:: Retrieving packages' -e 'there is nothing to do' "$log"
}
# -dd: only ask whether pacman can find the target (name, provides, version).
# Full dependency checks are tx()'s job; the base image may lag the repos.
in_repo() { pacman -Sp -dd --noconfirm --print-format '' "$1" >/dev/null 2>&1; }

# -- repo packages --
if tx /tmp/repo.log "${core[@]}" "${user[@]}"; then
    say "REPO ok"
else
    grep -E '^(error|warning|::)' /tmp/repo.log | grep -Ev "$noise" | sed 's/^/REPOLOG /'
    for p in "${user[@]}"; do in_repo "$p" || say "REPOMISSING $p"; done
    say "REPO fail"
fi

[ ${#aur[@]} -eq 0 ] && { say "AUR none"; exit 0; }

# -- AUR packages --
pacman -S --noconfirm --needed jq >/dev/null 2>&1 || { say "FATAL couldn't install jq for the AUR check"; exit 0; }
rpc="https://aur.archlinux.org/rpc/v5"
enc() { printf '%s' "$1" | sed 's/+/%2B/g; s/@/%40/g'; }
aur_get() { curl -fsS --retry 2 --max-time 30 "$1" 2>/dev/null; }   # JSON, or non-zero
offline() { say "FATAL couldn't reach the AUR (aur.archlinux.org)"; exit 0; }
strip() { printf '%s' "$1" | sed -E 's/[<>=].*$//'; }

declare -A json known kind rdeps_aur rdeps_repo parent
fail=0
queue=()
for p in "${aur[@]}"; do known[$p]=1; kind[$p]=top; parent[$p]=""; queue+=("$p"); done

while [ ${#queue[@]} -gt 0 ]; do
    batch=("${queue[@]}"); queue=()
    q=""; for n in "${batch[@]}"; do q+="arg[]=$(enc "$n")&"; done
    res="$(aur_get "$rpc/info?$q")" || offline
    for n in "${batch[@]}"; do
        r="$(jq -c --arg n "$n" '.results[] | select(.Name == $n)' <<<"$res")"
        if [ -z "$r" ]; then
            if [ "${kind[$n]}" = top ]; then
                if in_repo "$n"; then
                    say "AURERR TOP $n|is in the official repos, not the AUR: move it to pacman-packages.txt"
                else
                    say "AURERR TOP $n|was not found in the AUR"
                fi
            else
                say "AURERR DEP $n|needed by ${parent[$n]}, but not found in the official repos or the AUR"
            fi
            fail=1; continue
        fi
        json[$n]="$r"
        say "AURPKG $(jq -r '[.Name, .Version, (.Maintainer // ""), (.OutOfDate // "" | tostring), (.NumVotes|tostring), (.LastModified|tostring), (.PackageBase)] | join("|")' <<<"$r")|${kind[$n]}|${parent[$n]}"
        # Runtime and build deps. Tests are skipped in the build (--nocheck),
        # so checkdepends don't matter.
        for spec in $(jq -r '((.Depends // []) | map("R " + .)) + ((.MakeDepends // []) | map("M " + .)) | .[]' <<<"$r" | tr ' ' '\034'); do
            spec="${spec//$'\034'/ }"; k="${spec%% *}"; dep="${spec#* }"; dn="$(strip "$dep")"
            if [ -n "${known[$dn]:-}" ]; then                 # another AUR package we track
                [ "$k" = R ] && rdeps_aur[$n]+="$dn "
                continue
            fi
            if in_repo "$dep"; then                           # official repos (incl. provides)
                [ "$k" = R ] && rdeps_repo[$n]+="$dep"$'\n'
                continue
            fi
            # AUR: exact name, else the first package that provides it.
            target="$dn"
            exact="$(aur_get "$rpc/info?arg[]=$(enc "$dn")")" || offline
            if [ "$(jq -r '.resultcount' <<<"$exact")" = 0 ]; then
                prov="$(aur_get "$rpc/search/$(enc "$dn")?by=provides")" || offline
                target="$(jq -r '[.results[] | select(.OutOfDate == null)] + .results | .[0].Name // empty' <<<"$prov")"
                if [ -z "$target" ]; then
                    say "AURERR DEP $dep|needed by $n, but not found in the official repos or the AUR"
                    fail=1; continue
                fi
            fi
            [ "$k" = R ] && rdeps_aur[$n]+="$target "
            if [ -z "${known[$target]:-}" ]; then
                known[$target]=1; parent[$target]="$n"
                [ "$k" = R ] && kind[$target]=dep || kind[$target]=makedep
                queue+=("$target")
            fi
        done
    done
done

# Which AUR packages end up in the image: the listed ones plus their runtime
# AUR dependencies, recursively. (The build removes make-only ones.)
declare -A final
stack=("${aur[@]}")
while [ ${#stack[@]} -gt 0 ]; do
    p="${stack[-1]}"; unset 'stack[-1]'
    [ -n "${final[$p]:-}" ] && continue
    [ -n "${json[$p]:-}" ] || continue
    final[$p]=1
    for d in ${rdeps_aur[$p]:-}; do stack+=("$d"); done
done
for p in "${!final[@]}"; do say "AURFINAL $p"; done

# Everything installed in the image must coexist: core + your repo packages
# + the repo runtime deps of the final AUR packages, in one transaction.
repo_rt=()
for p in "${!final[@]}"; do
    while IFS= read -r d; do [ -n "$d" ] && repo_rt+=("$d"); done <<<"${rdeps_repo[$p]:-}"
done
if [ ${#repo_rt[@]} -gt 0 ]; then
    if ! tx /tmp/final.log "${core[@]}" "${user[@]}" "${repo_rt[@]}"; then
        grep -E '^(error|::)' /tmp/final.log | grep -Ev "$noise" | sed 's/^/FINALLOG /'
        say "AURERR CONFLICT -|the AUR packages' dependencies can't be installed alongside your other packages (see above)"
        fail=1
    fi
fi
# Declared conflicts of AUR packages against everything else in the image.
pacman -Sp --noconfirm --print-format '%n' "${core[@]}" "${user[@]}" "${repo_rt[@]}" 2>/dev/null | sort -u > /tmp/names
pacman -Qq >> /tmp/names
for p in "${!final[@]}"; do echo "$p"; done >> /tmp/names
for p in "${!final[@]}"; do
    for c in $(jq -r '(.Conflicts // [])[]' <<<"${json[$p]}"); do
        cn="$(strip "$c")"
        [ "$cn" = "$p" ] && continue
        if grep -qx -- "$cn" /tmp/names; then
            say "AURERR CONFLICT $p|conflicts with '$cn', which is also in the image"
            fail=1
        fi
    done
done
[ "$fail" = 0 ] && say "AUR ok" || say "AUR fail"
EOS
)"
    tagged() { printf '%s\n' "$out" | awk -v t="$1" 'index($0, t " ") == 1 { print substr($0, length(t) + 2) }'; }

    fatal="$(tagged FATAL)"
    if [ -n "$fatal" ]; then
        tagged LOG | sed 's/^/  /'
        err "$fatal"
        exit 2
    fi
    if ! printf '%s\n' "$out" | grep -q -e '^AUR '; then
        printf '%s\n' "$out" | tail -n 20 | sed 's/^/  docker: /'
        err "the Docker check didn't complete."
        exit 2
    fi

    status=0
    # -- repo result --
    if [ "$(tagged REPO)" = ok ]; then
        [ "$pac_count" -gt 0 ] && echo "${grn}repo: OK${off} - $pac_name installs cleanly with core."
    else
        status=1
        tagged REPOLOG | sed 's/^/  pacman: /'
        aur_names=""
        for p in $(tagged REPOMISSING); do
            if curl -fsS --max-time 15 "https://aur.archlinux.org/rpc/v5/info?arg[]=$p" 2>/dev/null | grep -q '"resultcount":[1-9]'; then
                err "$pac_name:$(line_of "$pac_file" "$p"): '$p' is an AUR package: move it to aur-packages.txt"
            else
                err "$pac_name:$(line_of "$pac_file" "$p"): '$p' was not found in the official repos or the AUR"
            fi
        done
        if tagged REPOLOG | grep -q conflict; then
            err "packages conflict (see the pacman output above). Remove one of each conflicting pair."
        fi
        echo "${red}repo: FAILED${off} - the build would fail installing $pac_name."
    fi

    # -- AUR result --
    aur_status="$(tagged AUR)"
    if [ "$aur_status" != none ]; then
        final_list=" $(tagged AURFINAL | tr '\n' ' ') "
        now="$(date +%s)"
        echo "aur: packages that will be built ${dim}(review PKGBUILDs before trusting them)${off}:"
        tagged AURPKG | while IFS='|' read -r n ver maint ood votes mod base k par; do
            role="listed"
            [ "$k" = dep ] && role="dependency of $par"
            [ "$k" = makedep ] && role="build dependency of $par, not kept in the image"
            case "$final_list" in *" $n "*) ;; *) [ "$k" = top ] || role="build dependency of $par, not kept in the image" ;; esac
            days=$(( (now - mod) / 86400 ))
            echo "  - $n $ver  ($role; ${votes} votes; updated ${days}d ago)"
            echo "    ${dim}https://aur.archlinux.org/packages/$n${off}"
            [ -z "$maint" ] && warn "$n is orphaned (no maintainer)."
            [ -n "$ood" ] && warn "$n is flagged out of date on the AUR."
        done
        tagged FINALLOG | sed 's/^/  pacman: /'
        tagged AURERR | while IFS='|' read -r head msg; do
            what="${head%% *}"; n="${head#* }"
            case "$what" in
                TOP) err "$aur_name:$(line_of "$aur_file" "$n"): '$n' $msg" ;;
                DEP) err "'$n' $msg" ;;
                CONFLICT) [ "$n" = - ] && err "$msg" || err "'$n' $msg" ;;
            esac
        done
        if [ "$aur_status" = ok ]; then
            echo "${grn}aur: OK${off} - dependencies resolve and nothing conflicts."
            echo "     ${dim}An AUR package can still fail to compile; the build is the final test.${off}"
        else
            status=1
            echo "${red}aur: FAILED${off} - the build would fail on $aur_name."
        fi
    fi

    [ "$status" = 0 ] && echo "(Checked against today's repos and AUR, which change constantly. Check again if you build much later.)"
    exit "$status"
fi

# ---- 2b. fallback: web APIs only --------------------------------------------
[ "$use_docker" -eq 1 ] && warn "Docker isn't available; checking names only (no dependency or conflict checks)."
if ! command -v curl >/dev/null 2>&1; then
    err "neither Docker nor curl is available; only the lint check ran."
    exit 2
fi
missing=0
for p in $pac_pkgs; do
    n="${p##*/}"
    json="$(curl -fsS --max-time 15 "https://archlinux.org/packages/search/json/?name=$n" 2>/dev/null)" || {
        err "couldn't reach archlinux.org"; exit 2; }
    case "$json" in *'"pkgname"'*) continue ;; esac
    for arch in x86_64 any; do
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://archlinux.org/groups/$arch/$n/")"
        [ "$code" = 200 ] && continue 2
    done
    warn "$pac_name:$(line_of "$pac_file" "$p"): '$p' isn't a package or group in the official repos (could still be a virtual package like ttf-font; only the Docker check can tell)"
    missing=$((missing + 1))
done
for p in $aur_pkgs; do
    json="$(curl -fsS --max-time 15 "https://aur.archlinux.org/rpc/v5/info?arg[]=$(printf '%s' "$p" | sed 's/+/%2B/g')" 2>/dev/null)" || {
        err "couldn't reach aur.archlinux.org"; exit 2; }
    case "$json" in *'"resultcount":0'*)
        err "$aur_name:$(line_of "$aur_file" "$p"): '$p' was not found in the AUR"
        missing=$((missing + 1)) ;;
    esac
done
if [ "$missing" -gt 0 ]; then
    echo "${red}$missing name(s) not found.${off}"
    exit 1
fi
echo "${grn}Names OK.${off} Dependencies and conflicts were NOT checked (needs Docker)."
exit 0
