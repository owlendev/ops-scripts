#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are code in single quotes, run later (they use rc)
# Docker storage helpers from lib/common.sh, against stand-ins for docker, dockerd and
# systemctl: merging daemon.json (other settings kept, backed up, checked with
# dockerd --validate, nothing on a second run), restarting only when it's safe or
# asked, and docker_tidy never touching volumes or tagged images. Also docker_bytes.
# Nothing outside a temp folder.
#
#   tests/docker-storage.sh     (exit code 0 = all passed)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/sys"

# Only these system tools, so the real docker (if any) is never reached.
for c in bash sh jq awk sed grep cat mktemp install cp mv touch date wc tr head tail cmp rm ls printf env dirname basename; do
  p="$(command -v "$c")" && ln -s "$p" "$T/sys/$c"
done
mock() { printf '#!/usr/bin/env bash\nT=%q\n%s\n' "$T" "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
# State: $T/live (live-restore on), $T/running (containers running), $T/reject (dockerd says no).
mock docker 'echo "docker $*" >> "$T/calls.log"
case "$1" in
  info) [[ "$*" == *LiveRestoreEnabled* ]] && { [[ -e "$T/live" ]] && echo true || echo false; }; exit 0 ;;
  ps) [[ -e "$T/running" ]] && printf "a1\nb2\n"; exit 0 ;;
  builder) echo "Total:	1.5GB"; echo "Total reclaimed space: 1.5GB" ;;
  image) echo "Total reclaimed space: 300MB" ;;
esac; exit 0'
mock dockerd 'case "$1" in
  --help) echo "      --validate   Validate daemon configuration and exit" ;;
  --validate) if [[ -e "$T/reject" ]]; then echo "unable to configure the Docker daemon: bad" >&2; exit 1; fi; echo "configuration OK" ;;
esac'
mock systemctl 'echo "systemctl $*" >> "$T/calls.log"; exit 0'
export PATH="$T/bin:$T/sys" T

FAILS=0
expect() { if eval "$2"; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; FAILS=$((FAILS + 1)); fi; }
F="$T/daemon.json"
apply() { # [max] -> rc, $T/out
  : > "$T/calls.log"
  DOCKER_BUILD_CACHE_MAX="${1-10GB}" bash -c '. "$1/lib/common.sh"; docker_daemon_apply "$2"' _ "$ROOT" "$F" > "$T/out" 2>&1 < /dev/null
  rc=$?
}
j() { jq -r "$1" "$F"; }
restarted() { grep -q "systemctl restart docker" "$T/calls.log"; }
baks() { ls "$T"/daemon.json.bak-* 2>/dev/null | wc -l | tr -d ' '; }

echo "Docker storage helpers against stand-ins in $T"

apply
expect "no file: made, with log limits" '[[ $rc == 0 && "$(j ".\"log-opts\".\"max-size\"")" == 10m ]]'
expect "no file: build cache capped" '[[ "$(j .builder.gc.defaultMaxUsedSpace)" == 10GB && "$(j .builder.gc.enabled)" == true ]]'
expect "no file: live-restore on" '[[ "$(j ".\"live-restore\"")" == true ]]'
expect "no file: no backup (nothing to keep)" '[[ $(baks) == 0 ]]'
expect "no file, nothing running: Docker restarted" 'restarted'

cat > "$F" <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "live-restore": true,
  "dns": ["172.17.0.1"]
}
EOF
cp "$F" "$T/orig.json"; touch "$T/live" "$T/running"
apply
expect "existing file: cap added" '[[ $rc == 0 && "$(j .builder.gc.defaultMaxUsedSpace)" == 10GB ]]'
expect "existing file: other settings kept" '[[ "$(j ".dns[0]")" == 172.17.0.1 && "$(j ".\"log-opts\".\"max-file\"")" == 3 ]]'
expect "existing file: backed up as it was" '[[ $(baks) == 1 ]] && cmp -s "$T/orig.json" "$T"/daemon.json.bak-*'
expect "live-restore on: restarted, containers keep running" 'restarted && grep -q "kept running" "$T/out"'

cp "$F" "$T/after.json"
apply
expect "second run: nothing changes" '[[ $rc == 0 ]] && cmp -s "$F" "$T/after.json" && [[ $(baks) == 1 ]]'
expect "second run: no restart" '! restarted'

printf '{"builder":{"gc":{"enabled":true,"defaultKeepStorage":"20GB"}},"log-driver":"local"}\n' > "$F"; rm -f "$T"/daemon.json.bak-*
apply
expect "defaultKeepStorage alone: kept, cap added next to it" '[[ "$(j .builder.gc.defaultKeepStorage)" == 20GB && "$(j .builder.gc.defaultMaxUsedSpace)" == 10GB ]]'
expect "log driver 'local' (rotates itself): left alone" '[[ "$(j ".\"log-driver\"")" == local && "$(j ".\"log-opts\"")" == null ]]'
expect "existing file: live-restore not added" '[[ "$(j ".\"live-restore\"")" == null ]]'

printf '{"builder":{"gc":{"policy":[{"keepStorage":"5GB"}]}},"log-opts":{"max-size":"50m"}}\n' > "$F"; cp "$F" "$T/orig.json"
apply
expect "own GC policy: left alone, nothing written" '[[ $rc == 0 ]] && cmp -s "$F" "$T/orig.json" && ! restarted'

printf '{"dns": [}\n' > "$F"; cp "$F" "$T/orig.json"
apply
expect "not valid JSON: left as it is, says so" '[[ $rc != 0 ]] && cmp -s "$F" "$T/orig.json" && grep -q "isn.t valid JSON" "$T/out" && ! restarted'

printf '{"dns":["1.1.1.1"]}\n' > "$F"; cp "$F" "$T/orig.json"; rm -f "$T"/daemon.json.bak-*; touch "$T/reject"
apply
expect "dockerd rejects it: the old file stays" '[[ $rc != 0 ]] && cmp -s "$F" "$T/orig.json" && grep -q "old one stays" "$T/out"'
expect "dockerd rejects it: no backup, no restart" '[[ $(baks) == 0 ]] && ! restarted'
rm -f "$T/reject"

rm -f "$T/live"
apply
expect "live-restore off, containers running, no one to ask: not restarted" '[[ $rc == 0 ]] && ! restarted && grep -q "wasn.t restarted" "$T/out"'

printf '{"dns":["1.1.1.1"]}\n' > "$F"; cp "$F" "$T/orig.json"
apply ""
expect "DOCKER_BUILD_CACHE_MAX empty: no cap added" '[[ "$(j .builder)" == null ]]'
printf '{"dns":["1.1.1.1"]}\n' > "$F"
apply "lots"
expect "DOCKER_BUILD_CACHE_MAX not a size: refused, file left" '[[ $rc != 0 ]] && cmp -s "$F" "$T/orig.json"'

mv "$T/bin/docker" "$T/docker.off"
apply
expect "no Docker: nothing done" '[[ $rc == 0 ]] && cmp -s "$F" "$T/orig.json" && grep -q "isn.t installed" "$T/out"'
mv "$T/docker.off" "$T/bin/docker"

: > "$T/calls.log"
bash -c '. "$1/lib/common.sh"; docker_tidy' _ "$ROOT" > "$T/out" 2>&1
expect "tidy: build cache older than 7 days" 'grep -q "docker builder prune -af --filter until=168h" "$T/calls.log"'
expect "tidy: dangling images only (no -a)" 'grep -qx "docker image prune -f" "$T/calls.log"'
expect "tidy: never volumes" '! grep -qE "volume|--volumes" "$T/calls.log"'
expect "tidy: says what it freed" 'grep -q "1.5GB" "$T/out" && grep -q "300MB" "$T/out"'

b() { bash -c '. "$1/lib/common.sh"; docker_bytes "$2"' _ "$ROOT" "$1"; }
expect "docker_bytes: 37.96GB, 512MB, 1.5kB, 0B, 10GiB" '[[ $(b 37.96GB) == 40759239639 && $(b 512MB) == 536870912 && $(b 1.5kB) == 1536 && $(b 0B) == 0 && $(b 10GiB) == 10737418240 ]]'
expect "docker_bytes: nonsense is 0" '[[ $(b lots) == 0 ]]'

echo
if (( FAILS )); then echo "$FAILS check(s) failed"; exit 1; fi
echo "All checks passed"
