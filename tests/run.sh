#!/bin/bash
#
# Runs drydock against stub docker and df binaries in a throwaway HOME. macOS
# only: the script relies on BSD stat and on du reporting a sparse file's real
# allocation.

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/drydock"
BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"

current=""

setup() {
    T="$(mktemp -d "${TMPDIR:-/tmp}/drydock-test.XXXXXX")"
    export HOME="$T/h"
    mkdir -p "$HOME" "$T/bin" "$T/stub"
    STATE="$HOME/Library/Application Support/drydock"
    CALLS="$T/stub/calls"
    : >"$CALLS"
    unset DOCKER_HOST DOCKER_CONTEXT
    export PATH="$T/bin:$BASE_PATH"
    set_free_gb 500

    cat >"$T/bin/docker" <<EOF
#!/bin/bash
stub="$T/stub"
printf '%s\n' "\$*" >>"\$stub/calls"
case "\$1" in
    context)
        if [ "\$2" = show ]; then
            cat "\$stub/context" 2>/dev/null || echo desktop-linux
        else
            case "\$3" in
                --format) cat "\$stub/endpoint" 2>/dev/null || echo unix:///tmp/docker.sock ;;
                remote-ctx) echo ssh://builder.example ;;
                *) echo unix:///tmp/docker.sock ;;
            esac
        fi
        ;;
    info)
        [ ! -f "\$stub/docker-down" ] || exit 1
        printf '%s\n' "\${DOCKER_HOST:-}" >"\$stub/info-docker-host"
        ;;
    system)
        if [ -f "\$stub/fail-system" ]; then
            echo "Error response from daemon: a prune operation is already running"
            exit 1
        fi
        printf 'Deleted Containers:\nc0ffee\n\nDeleted Networks:\nbuild_net\n\nDeleted Images:\ndeleted: sha256:0123\n\nDeleted build cache objects:\nab1\ncd2\n\nTotal reclaimed space: 1.5GB\n'
        ;;
    volume) printf 'Deleted Volumes:\npgdata\n\nTotal reclaimed space: 200MB\n' ;;
    buildx)
        case "\$2" in
            ls) cat "\$stub/builders.json" 2>/dev/null ;;
            prune)
                [ ! -f "\$stub/fail-builder" ] || exit 1
                printf 'ID\tRECLAIMABLE\tSIZE\tLAST ACCESSED\nTotal:\t300MB\n'
                ;;
        esac
        ;;
esac
EOF
    cat >"$T/bin/df" <<EOF
#!/bin/bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf '/dev/disk3s5 1000000000 1 %s 50%% /System/Volumes/Data\n' "\$(cat "$T/stub/free-kb")"
EOF
    chmod +x "$T/bin/docker" "$T/bin/df"
}

teardown() { rm -rf "$T"; }

set_free_gb() { echo $(($1 * 1048576)) >"$T/stub/free-kb"; }
stamp() { mkdir -p "$STATE" && echo $(($(date +%s) - $2)) >"$STATE/$1"; }
config() { mkdir -p "$HOME/.config/drydock" && printf '%s\n' "$@" >"$HOME/.config/drydock/config"; }

desktop_socket() {
    mkdir -p "$HOME/.docker/run"
    /usr/bin/python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$HOME/.docker/run/docker.sock"
}

run() {
    OUT="$("$SCRIPT" "$@" 2>&1)"
    RC=$?
}

fail() {
    printf 'FAIL %s: %s\n' "$current" "$1"
    printf '  output: %s\n' "$OUT"
    printf '  docker calls:\n'
    sed 's/^/    /' "$CALLS"
    failures=$((failures + 1))
}

expect_rc() { [ "$RC" -eq "$1" ] || fail "exit status $RC, wanted $1"; }
expect_out() { [[ "$OUT" == *"$1"* ]] || fail "output lacks '$1'"; }
expect_no_docker() { [ ! -s "$CALLS" ] || fail "docker was called"; }
expect_call() { grep -qxF -- "$1" "$CALLS" || fail "no docker call '$1'"; }
# A whole log line: time, level, source, event, then the fields given.
expect_line() {
    printf '%s\n' "$OUT" | grep -Eq "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{4} $1 +$2 +$3 +.*$4" ||
        fail "no '$1 $2 $3' line with '$4'"
}
expect_no_call() { ! grep -qF -- "$1" "$CALLS" || fail "unexpected docker call matching '$1'"; }
expect_fresh() {
    local value
    value="$(cat "$STATE/$1" 2>/dev/null || echo 0)"
    [ $(($(date +%s) - value)) -lt 60 ] || fail "$1 wasn't written"
}
expect_age_over() {
    local value
    value="$(cat "$STATE/$1" 2>/dev/null || echo 0)"
    [ $(($(date +%s) - value)) -gt "$2" ] || fail "$1 was rewritten"
}

expect_pruned() {
    expect_call "system prune --all --force"
    expect_call "volume prune --all --force"
    expect_fresh last-prune
}

test_not_due_makes_no_docker_call() {
    stamp last-prune 3600
    run
    expect_rc 0
    expect_no_docker
    expect_line INFO manual check "result=nothing-due next_prune=[0-9T:+-]+ free_gb=500"
}

test_log_levels() {
    stamp last-prune 3600
    config "log_level=quiet"
    run
    [ -z "$OUT" ] || fail "log_level=quiet logged a check with nothing due"

    config "log_level=debug"
    run --force
    expect_line DEBUG manual prune "endpoint=unix://"
    expect_line DEBUG manual prune 'msg="running docker system prune --all --force"'
    expect_line INFO manual prune "system=1.5GB system_removed="

    config "log_level=loud"
    run
    expect_out "log_level must be quiet, normal or debug"
}

test_status_reports_without_docker() {
    stamp last-prune 3600
    run status
    expect_rc 0
    expect_no_docker
    local last
    last="$(cat "$STATE/last-prune")"
    expect_out "next prune:  about $(date -r $((last + 6 * 3600)) '+%Y-%m-%d %H:%M')"
    expect_out "last prune:  $(date -r "$last" '+%Y-%m-%d %H:%M')"
    [ ! -e "$HOME/.config/drydock/config" ] || fail "status created the config"
}

test_first_run_prunes() {
    run
    expect_rc 0
    expect_pruned
    expect_line INFO manual prune 'reason=interval duration=[0-9]+s system=1.5GB system_removed="1 container, 1 network, 2 cache objects" volumes=200MB volumes_removed="1 volume" builders='
    expect_out "next_prune="
}

test_interval_elapsed_prunes() {
    # A tick a couple of seconds early still counts as six hours.
    stamp last-prune $((6 * 3600 - 2))
    run
    expect_rc 0
    expect_pruned
}

test_interval_not_yet_elapsed() {
    stamp last-prune $((6 * 3600 - 600))
    run
    expect_no_docker
}

test_future_stamp_counts_as_elapsed() {
    stamp last-prune -86400
    run
    expect_pruned
}

test_low_disk_prunes_then_waits_two_hours() {
    stamp last-prune 60
    set_free_gb 10
    run
    expect_rc 0
    expect_pruned
    expect_line INFO manual prune "reason=low-disk "
    expect_line WARN manual prune "free_gb=10 msg="
    expect_fresh last-disk-prune

    : >"$CALLS"
    stamp last-disk-prune $((2 * 3600 - 600))
    run
    expect_no_docker

    stamp last-disk-prune $((2 * 3600 + 60))
    run
    expect_pruned
}

test_docker_disk_trigger() {
    stamp last-prune 60
    local image="$T/Docker.raw"
    dd if=/dev/urandom of="$image" bs=1048576 count=9 2>/dev/null
    dd if=/dev/zero of="$image" bs=1 count=0 seek=10485760 2>/dev/null
    desktop_socket
    echo "unix://$HOME/.docker/run/docker.sock" >"$T/stub/endpoint"
    config "docker_disk=\"$image\""
    run
    expect_pruned
    expect_line INFO manual prune "reason=docker-disk "
    expect_fresh last-disk-prune

    : >"$CALLS"
    config "docker_disk=$image" "max_docker_disk_percent=95"
    stamp last-disk-prune $((3 * 3600))
    run
    expect_no_docker

    # The same full image under another engine is a leftover, not Docker's disk.
    : >"$CALLS"
    config "docker_disk=$image"
    echo "unix://$HOME/.colima/default/docker.sock" >"$T/stub/endpoint"
    run
    expect_no_call "prune"
    [[ "$OUT" != *" WARN "* && "$OUT" != *" prune "* ]] || fail "a leftover Docker.raw caused a prune or warning"

    : >"$CALLS"
    config "docker_disk=$T/missing/Docker.raw"
    run
    expect_no_docker
    expect_out "doesn't exist"
}

test_refuses_an_endpoint_off_this_mac() {
    stamp last-prune $((7 * 3600))
    echo "ssh://builder@prod.example" >"$T/stub/endpoint"
    run
    expect_rc 0
    expect_out "not a socket on this Mac; nothing pruned"
    expect_no_call "prune"
    expect_no_call "info"
    expect_age_over last-prune $((7 * 3600 - 60))

    run --force
    expect_rc 1
}

test_docker_down_retries_without_stamp() {
    stamp last-prune $((7 * 3600))
    touch "$T/stub/docker-down"
    run
    expect_rc 0
    expect_out "Docker isn't running; will retry"
    expect_no_call "prune"
    expect_age_over last-prune $((7 * 3600 - 60))

    run --force
    expect_rc 1
}

test_failed_prune_still_stamps() {
    stamp last-prune $((7 * 3600))
    touch "$T/stub/fail-system"
    run
    expect_rc 1
    expect_out "a prune operation is already running"
    expect_call "volume prune --all --force"
    expect_fresh last-prune
}

test_only_running_local_container_builders_are_pruned() {
    if ! command -v jq >/dev/null; then
        echo "skip $current: jq not found"
        return
    fi
    stamp last-prune $((7 * 3600))
    local n='"Nodes":[{"Endpoint":"desktop-linux","Status":"running"}]'
    cat >"$T/stub/builders.json" <<EOF
{"Name":"default","Driver":"docker",$n}
{"Name":"local-running","Driver":"docker-container",$n}
{"Name":"local-stopped","Driver":"docker-container","Nodes":[{"Endpoint":"desktop-linux","Status":"inactive"}]}
{"Name":"over-ssh","Driver":"docker-container","Nodes":[{"Endpoint":"remote-ctx","Status":"running"}]}
{"Name":"k8s","Driver":"kubernetes","Nodes":[{"Endpoint":"kubernetes:///k8s","Status":"running"}]}
{"Name":"shared","Driver":"remote","Nodes":[{"Endpoint":"tcp://buildkit.example:1234","Status":"running"}]}
{"Name":"mixed","Driver":"docker-container","Nodes":[{"Endpoint":"desktop-linux","Status":"running"},{"Endpoint":"remote-ctx","Status":"running"}]}
{"Name":"half-stopped","Driver":"docker-container","Nodes":[{"Endpoint":"desktop-linux","Status":"running"},{"Endpoint":"desktop-linux","Status":"inactive"}]}
EOF
    run
    expect_rc 0
    expect_call "buildx prune --all --force --builder local-running"
    [ "$(grep -c '^buildx prune' "$CALLS")" -eq 1 ] || fail "pruned a builder it shouldn't have"
    expect_out "builders=local-running:300MB"

    touch "$T/stub/fail-builder"
    stamp last-prune $((7 * 3600))
    run
    expect_rc 0
    expect_line ERROR manual prune 'builder=local-running msg="docker buildx prune failed'
    expect_out "builders=local-running:failed"
    expect_fresh last-prune
}

test_default_context_falls_back_to_desktop_socket() {
    if [ -e /var/run/docker.sock ]; then
        echo "skip $current: /var/run/docker.sock exists here"
        return
    fi
    echo default >"$T/stub/context"
    desktop_socket
    run --force
    [ "$(cat "$T/stub/info-docker-host")" = "unix://$HOME/.docker/run/docker.sock" ] ||
        fail "DOCKER_HOST wasn't pointed at ~/.docker/run/docker.sock"

    rm -f "$T/stub/context"
    run --force
    [ -z "$(cat "$T/stub/info-docker-host")" ] || fail "DOCKER_HOST was set despite a current context"
}

test_log_rotates_past_the_limit() {
    local log="$T/drydock.log"
    dd if=/dev/zero of="$log" bs=1024 count=1100 2>/dev/null
    stamp last-prune $((7 * 3600))
    # As brew services runs it: DRYDOCK_LOG set, and output already in the log.
    # shellcheck disable=SC2094 # the script appends to the file it was handed
    DRYDOCK_LOG="$log" "$SCRIPT" >>"$log" 2>&1
    [ "$(stat -f %z "$log.1")" -eq $((1100 * 1024)) ] || fail "the full log wasn't moved to .1"
    [ "$(grep -cE " INFO  launchd prune  reason=interval " "$log")" -eq 1 ] ||
        fail "the launchd run's line isn't in the new log exactly once"

    # As the formula installs it, run from a terminal: printed and appended.
    sed "s|^LOG_FILE_DEFAULT=\"\"\$|LOG_FILE_DEFAULT=\"$log\"|" "$SCRIPT" >"$T/installed"
    chmod +x "$T/installed"
    grep -qx "LOG_FILE_DEFAULT=\"$log\"" "$T/installed" || fail "the formula's LOG_FILE_DEFAULT pattern no longer matches"
    OUT="$("$T/installed" --force 2>&1)"
    expect_line INFO manual prune "reason=forced "
    grep -qE " INFO  manual  prune  reason=forced " "$log" || fail "a manual run wasn't appended to the log"
    [ "$(stat -f %z "$log.1")" -eq $((1100 * 1024)) ] || fail "a log under the limit was rotated"
}

test_first_run_writes_a_commented_config() {
    stamp last-prune 60
    local file="$HOME/.config/drydock/config"
    run
    [ -f "$file" ] || fail "the first run didn't create the config"
    [[ "$OUT" != *" WARN "* ]] || fail "creating the config warned"
    if grep -v '^#' "$file" | grep -q '[^[:space:]]'; then
        fail "the default config sets something"
    fi
    local key
    for key in interval_hours min_free_gb max_docker_disk_percent docker_disk log_level; do
        grep -q "^# $key=" "$file" || fail "the default config doesn't show $key"
    done

    sed -E 's/^# ((interval_hours|min_free_gb|max_docker_disk_percent|log_level)=)/\1/' "$file" >"$file.new"
    mv "$file.new" "$file"
    run
    [[ "$OUT" != *" WARN "* ]] || fail "the documented defaults don't parse cleanly"

    printf 'interval_hours=1\n' >"$file"
    run
    [ "$(cat "$file")" = "interval_hours=1" ] || fail "an existing config was rewritten"
}

test_config_overrides_and_bad_values() {
    stamp last-prune 5400
    config "# build laptop" "interval_hours = 1"
    run
    expect_pruned

    : >"$CALLS"
    stamp last-prune 5400
    config "interval_hours=1h" "min_free_gbs=5" "nonsense"
    run
    expect_no_docker
    expect_out "interval_hours must be a whole number from 1 to 8760; using 6"
    expect_out "unknown setting 'min_free_gbs'"
    expect_out "expected key=value"
}

test_watchdog_stops_a_hung_command() {
    # shellcheck source=/dev/null
    source "$SCRIPT"
    # shellcheck disable=SC2034 # read by the sourced run_with_timeout
    RUN_OUT="$T/run-out"
    local start=$SECONDS
    if run_with_timeout 1 sleep 30; then
        fail "a timed-out command reported success"
    fi
    [ $((SECONDS - start)) -lt 10 ] || fail "the watchdog took $((SECONDS - start))s"

    # A child left behind by the killed command mustn't hold the caller open.
    start=$SECONDS
    local held
    held="$(run_with_timeout 1 /bin/sh -c 'sleep 12 & sleep 12')"
    [ $((SECONDS - start)) -lt 8 ] || fail "a leftover child held the call open for $((SECONDS - start))s"
    [ -z "$held" ] || fail "output went to the caller instead of RUN_OUT"
}

failed_tests=0
tests="$(declare -F | awk '$3 ~ /^test_/ { print $3 }')"
for current in $tests; do
    setup
    OUT=""
    if ! (
        failures=0
        "$current"
        [ "$failures" -eq 0 ]
    ); then
        failed_tests=$((failed_tests + 1))
    fi
    teardown
done

if [ "$failed_tests" -gt 0 ]; then
    echo "$failed_tests test(s) failed"
    exit 1
fi
echo "all tests passed"
