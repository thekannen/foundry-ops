#!/usr/bin/env bash
# Offline tests: bin/foundry-ops and stage_foundry against stand-in apps (a tiny Node.js
# web server with a Foundry-like package.json). No Foundry files, root or systemd needed.
# Cases run in parallel. Needs Linux, bash, node, jq, curl, zip, unzip. Run: tests/run.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPS="$REPO/bin/foundry-ops"
REAL_NODE="$(command -v node)"
TOP="$(mktemp -d)" || exit 1
WORK="$TOP"
PORT=$((20000 + RANDOM % 10000)) # each case adds its number
ORIG_PATH="$PATH"
CASE=""
PASS=0
FAIL=0
trap 'rm -rf "${TOP:?}"' EXIT

check() { # check <description> <command...>
  local what="$1"
  shift
  if "$@"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL [$CASE] $what"
    sed 's/^/     | /' "$WORK/out" 2>/dev/null
  fi
}
ops() { "$OPS" "$@" >"$WORK/out" 2>&1 </dev/null; }
fails() { ! "$@"; }
said() { grep -q -- "$1" "$WORK/out"; }
running() { systemctl is-active --quiet foundryvtt; }
serves() { [[ "$(curl -s "http://127.0.0.1:$PORT/")" == "$1" ]]; } # "<version> node<major>"
world() { [[ "$(cat "$DATA/Data/worlds/w.txt")" == "$1" ]]; }
backups() { [[ "$(find "$FOUNDRY_BACKUP_DIR" -name '*.tar.gz' 2>/dev/null | wc -l)" -eq "$1" ]]; }

# A Node.js that reports major $2; the real one runs underneath.
fake_node() {
  cat >"$1" <<NODE
#!/usr/bin/env bash
if [[ "\${1:-}" == --version ]]; then echo v$2.1.0; exit; fi
FAKE_MAJOR=$2 exec "$REAL_NODE" "\$@"
NODE
  chmod +x "$1"
}

# fake_app <dir> <generation> <build> [ok|crash|migrate-crash]
fake_app() {
  mkdir -p "$1"
  jq -n --argjson g "$2" --argjson b "$3" \
    '{version: "\($g).\($b)", release: ({generation: $g, build: $b} + (if $g >= 14 then {node_version: 24} else {} end))}' \
    >"$1/package.json"
  cat >"$1/main.js" <<JS
const fs = require("fs"), major = Number(process.env.FAKE_MAJOR), mode = "${4:-ok}";
const data = process.argv.find((a) => a.startsWith("--dataPath=")).slice(11);
if (($2 >= 14) !== (major >= 24)) process.exit(1); // v13 and v14 exclude each other's Node.js
if (mode === "migrate-crash") fs.writeFileSync(data + "/Data/worlds/w.txt", "migrated");
if (mode !== "ok") process.exit(1);
const port = JSON.parse(fs.readFileSync(data + "/Config/options.json")).port;
require("http").createServer((q, r) => { r.statusCode = 404; r.end("$2.$3 node" + major); }).listen(port, "127.0.0.1");
JS
}

setup() { # setup <case name>: a fresh stand-in container running 13.350 on Node.js 22
  CASE="$1"
  local dir
  dir="$(mktemp -d "$WORK/case.XXXXXX")"
  export FOUNDRY_OPS_ROOT="$dir/root" FOUNDRY_OPS_NODE="$dir/root/usr/bin/node"
  export FOUNDRY_BACKUP_DIR="$dir/root/backups" FOUNDRY_START_TIMEOUT=5
  FOUNDRY_OPS_USER="$(id -un)"
  export FOUNDRY_OPS_USER WORK
  BIN="$dir/bin"
  APP="$FOUNDRY_OPS_ROOT/opt/foundryvtt"
  DATA="$FOUNDRY_OPS_ROOT/var/lib/foundryvtt"
  mkdir -p "$APP" "$DATA/Data/worlds" "$DATA/Config" "$FOUNDRY_OPS_ROOT/usr/bin" "$BIN"
  echo original >"$DATA/Data/worlds/w.txt"
  echo "{\"port\": $PORT}" >"$DATA/Config/options.json"
  fake_node "$FOUNDRY_OPS_NODE" 22
  fake_app "$APP/app" 13 350
  # Stand-in systemctl: runs run.sh as a background process.
  cat >"$BIN/systemctl" <<'CTL'
#!/usr/bin/env bash
# A zombie counts as dead: PID 1 in some containers never reaps.
alive() { [[ -f "$WORK/pid" ]] && grep -q '^State:[[:space:]]*[^Z]' "/proc/$(cat "$WORK/pid")/status" 2>/dev/null; }
case "$1" in
is-active)
  if alive; then state=active rc=0; else state=inactive rc=3; fi
  [[ "$2" == --quiet ]] || echo "$state"
  exit "$rc"
  ;;
start) alive || { "$FOUNDRY_OPS_ROOT/opt/foundryvtt/run.sh" >/dev/null 2>&1 9>&- & echo $! >"$WORK/pid"; } ;;
stop) if alive; then kill "$(cat "$WORK/pid")"; while alive; do sleep 0.05; done; fi ;;
show) if alive; then echo 0; else echo 3; fi ;;
esac
CTL
  chmod +x "$BIN/systemctl"
  PATH="$BIN:$ORIG_PATH"
  ops write-launcher
  systemctl start foundryvtt
  check "stand-in app starts" ops wait
}

stub() { # stub <command> <script line>: replace a command for this case
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$BIN/$1"
  chmod +x "$BIN/$1"
}

# What update_script does around setup_nodejs: update <gen> <build> <node> <backup> [mode]
update() {
  fake_app "$APP/.staging" "$1" "$2" "${5:-ok}"
  ops pin-node || return 1
  fake_node "$FOUNDRY_OPS_NODE" "$3"
  ops apply "$APP/.staging" "$4"
}

case_1() {
  setup "backup and restore"
  check "backup succeeds" ops backup
  check "service is back" ops wait
  check "one backup" backups 1
  FILE="$(find "$FOUNDRY_BACKUP_DIR" -name '*.tar.gz')"
  check "backup is private" test "$(stat -c %a "$FILE")" = 600
  check "backup has no app files" test -z "$(tar -tzf "$FILE" | grep main.js)"
  echo changed >"$DATA/Data/worlds/w.txt"
  check "restore needs --yes without a terminal" fails ops restore "$FILE"
  check "refusal changes nothing" world changed
  check "restore succeeds" ops restore "$FILE" --yes
  check "data is restored" world original
  check "replaced data is kept" grep -rq changed "$DATA"/replaced-*/Data/worlds/w.txt
  check "service is up" serves "13.350 node22"
  check "no temp files left" test -z "$(find "$DATA" "$FOUNDRY_BACKUP_DIR" -name '.restore*' -o -name '*.partial')"
}

case_2() {
  setup "stopped service stays stopped"
  systemctl stop foundryvtt
  check "backup succeeds" ops backup
  check "not started" fails running
}

case_3() {
  setup "failed backup"
  stub tar 'exit 2'
  check "backup fails" fails ops backup
  check "service is back" ops wait
  check "no partial file" test -z "$(ls -A "$FOUNDRY_BACKUP_DIR")"
  check "update fails too" fails update 14 368 24 yes
  check "service is back again" ops wait
  check "old version still runs, on its own Node" serves "13.350 node22"
}

case_4() {
  setup "disk full"
  stub df 'echo "fs 1 1 10 99% /"'
  check "backup refuses" fails ops backup
  check "says why" said "not enough space"
  check "service is back" ops wait
}

case_5() {
  setup "bad archive"
  echo junk >"$WORK/junk.tar.gz"
  check "restore refuses" fails ops restore "$WORK/junk.tar.gz" --yes
  check "data untouched" world original
  check "service never stopped" serves "13.350 node22"
}

case_6() {
  setup "archive from the old update script"
  tar -czf "$WORK/old.tar.gz" -C "$DATA" Data Config
  echo changed >"$DATA/Data/worlds/w.txt"
  check "restore succeeds" ops restore "$WORK/old.tar.gz" --yes
  check "data is restored" world original
}

case_7() {
  setup "symlinked data"
  mv "$DATA/Data" "$FOUNDRY_OPS_ROOT/elsewhere"
  ln -s "$FOUNDRY_OPS_ROOT/elsewhere" "$DATA/Data"
  check "backup refuses" fails ops backup
  check "says why" said symlink
}

case_8() {
  setup "keep"
  for _ in 1 2 3; do ops backup; done
  check "three backups" backups 3
  check "rejects 0" fails ops backup --keep 0
  check "prunes" ops backup --keep 2
  check "two left" backups 2
}

case_9() {
  setup "update and rollback across Node versions"
  check "update succeeds" update 14 368 24 yes
  check "new version runs on the system Node" serves "14.368 node24"
  echo migrated >"$DATA/Data/worlds/w.txt"
  check "rollback asks what to do with data" fails ops rollback --yes
  check "names both options" said "--with-data"
  check "still on the new version" serves "14.368 node24"
  ops backup
  V14="$(find "$FOUNDRY_BACKUP_DIR" -name 'foundryvtt-14*.tar.gz')"
  check "rollback succeeds" ops rollback --with-data --yes
  check "old version runs on old Node" serves "13.350 node22"
  check "old data" world original
  check "newer data kept aside" grep -rq migrated "$DATA"/replaced-*/Data/worlds/w.txt
  check "version file" test "$(cat "$APP/version")" = 13.350
  check "backup from v14 is refused on v13" fails ops restore "$V14" --yes
  check "says why" said "older versions cannot open newer worlds"
  check "status works" ops status
  check "status shows the other version" said "Previous:  14.368"
  check "can update again" update 14 370 24 yes
  check "runs" serves "14.370 node24"
}

case_10() {
  setup "rollback and forward again"
  check "update succeeds" update 14 368 24 yes
  check "rollback succeeds" ops rollback --keep-data --yes
  check "back" serves "13.350 node22"
  check "forward" ops rollback --yes
  check "new version on the system Node" serves "14.368 node24"
}

case_11() {
  setup "rollback within one generation"
  check "update succeeds" update 13 351 22 no
  check "no backup made" backups 0
  echo newer >"$DATA/Data/worlds/w.txt"
  check "rollback succeeds without a data option" ops rollback --yes
  check "old build" serves "13.350 node22"
  check "data kept" world newer
}

case_12() {
  setup "new version does not start"
  check "update fails" fails update 14 368 24 yes migrate-crash
  check "old version is back" serves "13.350 node22"
  check "data is back" world original
  check "broken version is gone" test ! -e "$APP/app.prev"
}

case_13() {
  setup "new version does not start, no backup"
  check "update fails" fails update 14 368 24 no crash
  check "old version is back" serves "13.350 node22"
}

case_14() {
  setup "container updated by the old script"
  cp -R "$APP/app" "$APP/app.prev"
  fake_node "$FOUNDRY_OPS_NODE" 24
  check "refuses without the right Node" fails ops rollback --keep-data --yes
  check "says which" said "needs Node.js 22"
}

case_15() {
  setup "one command at a time"
  exec 8>"$APP/.lock"
  flock 8
  check "second command refuses" fails ops backup
  check "says why" said "another foundry-ops command"
  exec 8>&-
}

package() { # package <systems|modules> <id> <compatibility JSON, merged into the manifest>
  mkdir -p "$DATA/Data/$1/$2"
  jq -n --arg id "$2" --argjson c "$3" '{id: $id, version: "1.0"} + $c' >"$DATA/Data/$1/$2/${1%s}.json"
}

case_16() {
  setup "check"
  package systems good '{"compatibility": {"minimum": "13", "verified": "14.360", "maximum": "14"}}'
  package systems capped '{"compatibility": {"minimum": "11", "verified": "13.350", "maximum": "13"}}'
  package modules untested '{"compatibility": {"minimum": 12, "verified": 13}}'
  package modules toonew '{"compatibility": {"minimum": "14.370", "verified": "14.370"}}'
  package modules ancient '{"minimumCoreVersion": "0.8", "compatibleCoreVersion": "9"}'
  mkdir -p "$DATA/Data/modules/broken" "$DATA/Data/worlds/a"
  echo '{' >"$DATA/Data/modules/broken/module.json"
  echo '{"title": "Alpha", "system": "capped"}' >"$DATA/Data/worlds/a/world.json"
  ops check 14.368
  check "exit code 2 when blocked" test $? -eq 2
  check "supported system is only counted" said "Systems: 1 of 2"
  check "maximum" said "blocked .*capped 1.0 (supports up to 13)"
  check "minimum build" said "blocked .*toonew 1.0 (needs at least 14.370)"
  check "unverified" said "unverified .*untested 1.0 (verified for 13)"
  check "old manifest fields" said "unverified .*ancient 1.0 (verified for 9)"
  check "broken manifest" said "unreadable .*broken"
  check "world" said "Alpha: system capped is blocked"
  ops check
  check "defaults to the next generation" said "against 14\."
  check "rejects nonsense" fails ops check latest
}

old_server() { # old_server <dir> <generation>: user data as another install left it
  mkdir -p "$1/Data/worlds/old" "$1/Config" "$1/Logs"
  echo imported >"$1/Data/worlds/w.txt"
  echo "{\"title\": \"Old\", \"coreVersion\": \"$2.300\"}" >"$1/Data/worlds/old/world.json"
  echo '{"port": 1, "sslCert": "/gone.pem", "sslKey": "/gone.key", "passwordSalt": "s4lt"}' >"$1/Config/options.json"
  echo hash >"$1/Config/admin.txt"
}

case_17() {
  setup "import a folder"
  local old="$WORK/home/foundryuserdata"
  old_server "$old" 12
  mkdir "$old/Config/options.json.lock"
  check "needs --yes without a terminal" fails ops import "$WORK/home"
  check "refusal changes nothing" world original
  check "import succeeds" ops import "$WORK/home" --yes
  check "warns about the lock" said "looks like it is running"
  check "service is up on this server's port" serves "13.350 node22"
  check "data is there" world imported
  check "admin password too" test "$(cat "$DATA/Config/admin.txt")" = hash
  check "with its salt" test "$(jq -r .passwordSalt "$DATA/Config/options.json")" = s4lt
  check "old certificate paths are not" test "$(jq -r .sslCert "$DATA/Config/options.json")" = null
  check "lock is gone" test ! -e "$DATA/Config/options.json.lock"
  check "source is untouched" test -d "$old/Config/options.json.lock"
  check "previous data kept" grep -rq original "$DATA"/replaced-*/Data/worlds/w.txt
  check "no temp files left" test -z "$(find "$DATA" -name '.restore*')"
  check "refuses its own data" fails ops import "$DATA" --yes
}

case_18() {
  setup "import archives"
  old_server "$WORK/a/FoundryVTT" 13
  (cd "$WORK/a" && zip -qr "$WORK/a.zip" .)
  tar -czf "$WORK/a.tar.gz" -C "$WORK/a/FoundryVTT" Data Config
  check "zip" ops import "$WORK/a.zip" --yes
  check "data is there" world imported
  echo changed >"$DATA/Data/worlds/w.txt"
  check "tar.gz" ops import "$WORK/a.tar.gz" --yes
  check "data is there again" world imported
  old_server "$WORK/b" 14
  echo newer >"$WORK/b/Data/worlds/w.txt"
  check "refuses worlds from a newer Foundry" fails ops import "$WORK/b" --yes
  check "says why" said "older versions cannot open it"
  mkdir "$WORK/empty"
  check "refuses a folder without user data" fails ops import "$WORK/empty" --yes
  check "data untouched" world imported
  check "service is up" serves "13.350 node22"
}

# Each case gets its own folder, port and process, so they do not wait for each other.
run_case() {
  WORK="$(mktemp -d "$TOP/work.XXXXXX")"
  PORT=$((PORT + $1))
  "case_$1"
  systemctl stop foundryvtt
  echo "$PASS $FAIL" >"$TOP/result.$1"
}
CASES=18
for ((c = 1; c <= CASES; c++)); do run_case "$c" & done
wait
for ((c = 1; c <= CASES; c++)); do
  # A case that died without a result is a failure.
  read -r p f < <(cat "$TOP/result.$c" 2>/dev/null || echo "0 1")
  PASS=$((PASS + p))
  FAIL=$((FAIL + f))
done

# --- Functions copied into both scripts --------------------------------------

CASE="shared functions"
func() { sed -n "/^$2() {/,/^}/p" "$REPO/$1"; }
for f in fetch_foundry stage_foundry node_for_generation install_foundry_ops; do
  check "$f exists" test -n "$(func ct/foundryvtt.sh "$f")"
  check "$f is the same in ct/ and install/" test "$(func ct/foundryvtt.sh "$f")" = "$(func install/foundryvtt-install.sh "$f")"
done

# shellcheck disable=SC2329 # called by stage_foundry
msg_ok() { :; }
# shellcheck disable=SC2329
msg_error() { :; }
eval "$(func ct/foundryvtt.sh node_for_generation)"
eval "$(func ct/foundryvtt.sh stage_foundry)"
stage() { # stage <app path in zip> <gen> <build>
  local dir
  dir="$(mktemp -d "$WORK/zip.XXXXXX")"
  fake_app "$dir/in/$1" "$2" "$3"
  echo x >"$dir/in/other.txt"
  (cd "$dir/in" && zip -qr "$dir/s.zip" .)
  stage_foundry "$dir/s.zip" "$dir/staging"
}
staged() { [[ "$FVTT_GEN.$FVTT_BUILD node$FVTT_NODE" == "$1" ]]; }
CASE="stage_foundry"
stage . 13 350
check "v13 layout" staged "13.350 node22"
stage . 12 343
check "v12 layout" staged "12.343 node20"
stage resources/app 14 368
check "v14 layout" staged "14.368 node24"
echo nope >"$WORK/bad.zip"
check "rejects a file that is not a zip" fails stage_foundry "$WORK/bad.zip" "$WORK/staging" 2>/dev/null

echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
