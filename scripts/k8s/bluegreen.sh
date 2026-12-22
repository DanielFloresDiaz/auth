#!/usr/bin/env bash
# Blue/green deployments for kustomize-managed workloads on GKE.
#
# Canonical copy: solomon/scripts/k8s/bluegreen.sh. Every repository that deploys to the cluster vendors a
# byte-identical copy at scripts/k8s/bluegreen.sh (`make check-bluegreen-sync` in solomon verifies it).
# Change the canonical copy, run `make test-bluegreen`, then copy it to every repository.
# Design and runbook: solomon/docs/blue-green-deployment.md.
#
# Usage (from the repository root):
#   scripts/k8s/bluegreen.sh <env> <command> [args...]
#
# Commands:
#   status                         Print the active/previous color and every color's release and replicas.
#   prepare                        Repair a half-finished switch, adopt a legacy (pre blue/green) workload,
#                                  refresh the stable Services, and print target_color/old_color/old_release
#                                  (also written to $GITHUB_OUTPUT).
#   deploy <color> <tag>           Render kustomize/colors/<env>-<color> with <tag>, apply it, size it to the
#                                  active color, wait for the rollout and check the image tags.
#   smoke <color>                  Port-forward to every ready pod of <color> and run the BG_SMOKE checks.
#   switch <color> [tag]           Point the stable Services at <color> (widen, overlap, narrow).
#   verify <color> <previous>      Check endpoints and health after a switch. On failure, switch back to
#                                  <previous> and exit 1.
#   apply-shared <tag>             Apply the shared (uncolored) resources with <tag>, after a switch.
#   rollback                       Scale the previous color back up if needed and switch to it.
#   retire <color> <release|*> [--force]
#                                  Scale <color> to 0 (delete it for `legacy`) when it is idle, still runs
#                                  <release> and its retire-after time has passed.
#   idle-color <tag>               Find the idle color that runs <tag> with ready pods, for a switch that runs
#                                  apart from the deploy (the manual prod switch). Prints target_color,
#                                  old_color and old_release (also written to $GITHUB_OUTPUT); target_color
#                                  is `none` when the env has no colored workloads.
#   retire-delay                   Print the retire window in minutes (needs no cluster access).
#   manual-check <color>           Print kubectl port-forward commands for testing <color> by hand.
#
# Configuration: kustomize/bluegreen/<env>.env (or the file in $BG_CONFIG). See docs/blue-green-deployment.md.
# State lives in the cluster only:
#   Service selector `color`                    which color receives traffic
#   Service annotation bluegreen/active-color    last color a switch completed to
#   Service annotation bluegreen/previous-color  rollback target
#   Workload annotation bluegreen/release        release tag running in that color
#   Workload annotation bluegreen/replicas       replica count saved before a scale-down
#   Workload annotation bluegreen/retire-after   epoch seconds after which retire may scale it down
set -euo pipefail

readonly A_ACTIVE=bluegreen/active-color
readonly A_PREVIOUS=bluegreen/previous-color
readonly A_RELEASE=bluegreen/release
readonly A_REPLICAS=bluegreen/replicas
readonly A_RETIRE=bluegreen/retire-after
readonly A_SWITCHED=bluegreen/switched-at

KUBECTL=${KUBECTL:-kubectl}
KUSTOMIZE=${KUSTOMIZE:-kustomize}
PF_PID=""
PF_LOG=""

log() { printf '[bluegreen] %s\n' "$*" >&2; }
die() {
    printf '[bluegreen] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 2
}

cleanup() {
    if [ -n "$PF_PID" ]; then
        kill "$PF_PID" 2>/dev/null || true
        wait "$PF_PID" 2>/dev/null || true
        PF_PID=""
    fi
    if [ -n "$PF_LOG" ]; then
        rm -f "$PF_LOG"
        PF_LOG=""
    fi
}
trap cleanup EXIT

is_uint() { [[ "$1" =~ ^[0-9]+$ ]]; }

load_config() {
    BG_ROOT=${BG_ROOT:-$PWD}
    local config=${BG_CONFIG:-$BG_ROOT/kustomize/bluegreen/$ENV_NAME.env}
    [ -f "$config" ] || die "config not found: $config"
    local retire_override=${BG_RETIRE_AFTER_MINUTES_OVERRIDE:-}

    BG_NAMESPACE=""
    BG_WORKLOADS=""
    BG_SERVICES=""
    BG_SERVICE_FILES=""
    BG_IMAGES=""
    BG_SHARED_DIR=""
    BG_SHARED_IMAGES=""
    BG_SHARED_ROLLOUTS=""
    BG_SWITCH_OVERLAP_SECONDS=0
    BG_SMOKE=""
    BG_VERIFY_URLS=""
    BG_VERIFY_ATTEMPTS=10
    BG_VERIFY_INTERVAL_SECONDS=12
    BG_RETIRE_AFTER_MINUTES=15
    BG_LEGACY_EXTRAS=""
    BG_ROLLOUT_TIMEOUT=600s
    # shellcheck source=/dev/null
    . "$config"

    if [ -n "$retire_override" ]; then
        BG_RETIRE_AFTER_MINUTES=$retire_override
    fi
    [ -n "$BG_NAMESPACE" ] || die "BG_NAMESPACE is not set in $config"
    is_uint "$BG_SWITCH_OVERLAP_SECONDS" || die "BG_SWITCH_OVERLAP_SECONDS must be an integer"
    is_uint "$BG_VERIFY_ATTEMPTS" || die "BG_VERIFY_ATTEMPTS must be an integer"
    is_uint "$BG_VERIFY_INTERVAL_SECONDS" || die "BG_VERIFY_INTERVAL_SECONDS must be an integer"
    is_uint "$BG_RETIRE_AFTER_MINUTES" || die "BG_RETIRE_AFTER_MINUTES must be an integer"
    if [ -n "$BG_WORKLOADS" ] && [ -z "$BG_SERVICES" ]; then
        die "BG_WORKLOADS is set but BG_SERVICES is empty"
    fi
    local wl
    for wl in $BG_WORKLOADS; do
        case "$wl" in
            deployment/* | statefulset/*) ;;
            *) die "unsupported workload '$wl' (use deployment/<name> or statefulset/<name>)" ;;
        esac
    done
}

k() { "$KUBECTL" -n "$BG_NAMESPACE" "$@"; }

output() {
    printf '%s=%s\n' "$1" "$2"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
    fi
}

check_color() {
    case "$1" in
        blue | green) ;;
        legacy) [ "${2:-}" = allow-legacy ] || die "color must be blue or green, got '$1'" ;;
        *) die "color must be blue or green, got '$1'" ;;
    esac
}

other_color() {
    case "$1" in
        blue) echo green ;;
        *) echo blue ;;
    esac
}

# deployment/x + blue -> deployment/x-blue; the legacy workload keeps its original name.
colored() {
    if [ "$2" = legacy ]; then
        echo "$1"
    else
        echo "$1-$2"
    fi
}

exists() { k get "$1" -o name >/dev/null 2>&1; }

annotation() { k get "$1" -o json | jq -r --arg a "$2" '.metadata.annotations[$a] // ""'; }

primary_service() {
    local svc
    for svc in $BG_SERVICES; do
        echo "$svc"
        return
    done
}

selector_color() { k get "service/$1" -o json | jq -r '.spec.selector.color // ""'; }

# none     no colored workloads configured
# fresh    the primary Service does not exist yet
# legacy   the Services select pods without a color and no switch ever completed
# drifted  a switch stopped halfway (widened or partly narrowed Services)
# colored  every Service selects the color recorded in bluegreen/active-color
detect_state() {
    if [ -z "$BG_WORKLOADS" ]; then
        echo none
        return
    fi
    local primary active svc color
    primary=$(primary_service)
    if ! exists "service/$primary"; then
        echo fresh
        return
    fi
    active=$(annotation "service/$primary" "$A_ACTIVE")
    if [ -z "$active" ]; then
        if [ -n "$(selector_color "$primary")" ]; then
            die "service/$primary selects a color but has no $A_ACTIVE annotation; fix it by hand"
        fi
        echo legacy
        return
    fi
    for svc in $BG_SERVICES; do
        if ! exists "service/$svc"; then
            echo drifted
            return
        fi
        color=$(selector_color "$svc")
        if [ "$color" != "$active" ]; then
            echo drifted
            return
        fi
    done
    echo colored
}

active_color() {
    local primary
    primary=$(primary_service)
    if [ -z "$primary" ] || ! exists "service/$primary"; then
        echo ""
        return
    fi
    selector_color "$primary"
}

repair_drift() {
    local primary active
    primary=$(primary_service)
    active=$(annotation "service/$primary" "$A_ACTIVE")
    log "a previous switch did not finish; pointing every Service back at the last completed color '$active'"
    apply_services "$active"
    wait_all_endpoints_exact "$active"
}

ensure_consistent() {
    local state
    state=$(detect_state)
    if [ "$state" = drifted ]; then
        repair_drift
    fi
}

apply_services() {
    local color=$1 file
    [ -n "$BG_SERVICE_FILES" ] || die "BG_SERVICE_FILES is empty"
    for file in $BG_SERVICE_FILES; do
        [ -f "$BG_ROOT/$file" ] || die "service file not found: $file"
        # shellcheck disable=SC2016
        grep -q '\${BG_ACTIVE_COLOR}' "$BG_ROOT/$file" ||
            die "$file must select 'color: \${BG_ACTIVE_COLOR}'"
        # shellcheck disable=SC2016
        BG_ACTIVE_COLOR=$color envsubst '${BG_ACTIVE_COLOR}' <"$BG_ROOT/$file" | k apply -f - >&2
    done
    local svc
    for svc in $BG_SERVICES; do
        exists "service/$svc" || die "service/$svc is not defined in BG_SERVICE_FILES"
        [ "$(selector_color "$svc")" = "$color" ] || die "service/$svc does not select color=$color after apply"
    done
}

spec_replicas() { k get "$1" -o jsonpath='{.spec.replicas}'; }
ready_replicas() {
    local n
    n=$(k get "$1" -o jsonpath='{.status.readyReplicas}')
    echo "${n:-0}"
}

# Label selector (k=v,...) of a workload's pods restricted to one color.
pod_selector() {
    k get "$1" -o json |
        jq -r --arg c "$2" '(.spec.selector.matchLabels + {color: $c}) | to_entries | map("\(.key)=\(.value)") | join(",")'
}

ready_pod_names() {
    k get pods -l "$1" -o json |
        jq -r '.items[] | select(.metadata.deletionTimestamp == null)
            | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .metadata.name'
}

# Pod IPs behind a Service for one color: the Service selector without `color`, plus color=<color>.
service_pod_ips() {
    local svc=$1 color=$2 mode=$3 sel
    sel=$(k get "service/$svc" -o json |
        jq -r --arg c "$color" '((.spec.selector // {}) | del(.color)) + {color: $c} | to_entries | map("\(.key)=\(.value)") | join(",")')
    if [ "$mode" = ready ]; then
        k get pods -l "$sel" -o json |
            jq -r '.items[] | select(.metadata.deletionTimestamp == null)
                | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .status.podIP // empty' | sort -u
    else
        k get pods -l "$sel" -o json | jq -r '.items[] | .status.podIP // empty' | sort -u
    fi
}

endpoint_ips() {
    k get endpointslices -l "kubernetes.io/service-name=$1" -o json |
        jq -r '.items[].endpoints[]? | select(.conditions.ready != false) | .addresses[]' | sort -u
}

# True when every line of $1 is also a line of $2.
is_subset() { [ -z "$(comm -23 <(printf '%s\n' "$1" | sed '/^$/d' | sort -u) <(printf '%s\n' "$2" | sed '/^$/d' | sort -u))" ]; }

# Wait until the Service routes to every ready pod of <color> (other colors may still be there).
wait_endpoints_contain() {
    local svc=$1 color=$2 timeout=${3:-300} start want have
    start=$(date +%s)
    while :; do
        want=$(service_pod_ips "$svc" "$color" ready)
        have=$(endpoint_ips "$svc")
        if [ -n "$want" ] && is_subset "$want" "$have"; then
            return 0
        fi
        if [ $(($(date +%s) - start)) -ge "$timeout" ]; then
            log "service/$svc endpoints [$(echo "$have" | xargs)] do not contain the $color pods [$(echo "$want" | xargs)]"
            return 1
        fi
        sleep 3
    done
}

# Wait until the Service routes to <color> pods only, and to every ready one of them.
wait_endpoints_exact() {
    local svc=$1 color=$2 timeout=${3:-180} start ready all have
    start=$(date +%s)
    while :; do
        ready=$(service_pod_ips "$svc" "$color" ready)
        all=$(service_pod_ips "$svc" "$color" all)
        have=$(endpoint_ips "$svc")
        if [ -n "$have" ] && is_subset "$have" "$all" && is_subset "$ready" "$have"; then
            return 0
        fi
        if [ $(($(date +%s) - start)) -ge "$timeout" ]; then
            log "service/$svc endpoints [$(echo "$have" | xargs)] are not exactly the $color pods [$(echo "$all" | xargs)]"
            return 1
        fi
        sleep 3
    done
}

wait_all_endpoints_exact() {
    local svc
    for svc in $BG_SERVICES; do
        wait_endpoints_exact "$svc" "$1" || die "service/$svc did not converge on color=$1"
    done
}

workload_ready() {
    local obj=$1 spec ready
    spec=$(spec_replicas "$obj")
    ready=$(ready_replicas "$obj")
    [ "${spec:-0}" -ge 1 ] && [ "$ready" -ge "$spec" ]
}

# Starts `kubectl port-forward` in the background (never call it in a subshell: PF_PID must reach cleanup)
# and sets PF_PORT to the local port.
start_port_forward() {
    local target=$1 remote=$2 i
    PF_PORT=""
    PF_LOG=$(mktemp)
    # Call kubectl directly, not through k(): a backgrounded function runs in a subshell, so $! would be
    # the subshell and kill would leave kubectl running.
    "$KUBECTL" -n "$BG_NAMESPACE" port-forward "$target" ":$remote" >"$PF_LOG" 2>&1 &
    PF_PID=$!
    for i in $(seq 1 30); do
        PF_PORT=$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9][0-9]*\) .*/\1/p' "$PF_LOG" | head -n 1)
        if [ -n "$PF_PORT" ]; then
            return 0
        fi
        if ! kill -0 "$PF_PID" 2>/dev/null; then
            break
        fi
        sleep 1
        : "$i"
    done
    log "port-forward to $target:$remote failed: $(cat "$PF_LOG")"
    cleanup
    return 1
}

# One check against one pod. Modes: http (2xx/3xx on <path>), grpc (any HTTP/2 answer).
check_pod() {
    local pod=$1 remote=$2 mode=$3 path=$4 port code attempt
    start_port_forward "pod/$pod" "$remote" || return 1
    port=$PF_PORT
    for attempt in 1 2 3 4 5; do
        case "$mode" in
            http*) code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:$port$path" || true) ;;
            grpc*) code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --http2-prior-knowledge "http://127.0.0.1:$port/" || true) ;;
            *) die "unknown smoke mode '$mode'" ;;
        esac
        case "$mode" in
            http*) [[ "$code" =~ ^[23] ]] && break ;;
            grpc*) [ "$code" != 000 ] && [ -n "$code" ] && break ;;
        esac
        log "  $pod:$remote$path -> ${code:-none} (attempt $attempt/5)"
        code=""
        sleep 3
    done
    cleanup
    [ -n "$code" ]
}

cmd_smoke() {
    local color=$1 entry wl remote mode path obj sel pods pod passed failed
    [ -n "$BG_WORKLOADS" ] || {
        log "no colored workloads configured; nothing to smoke-test"
        return 0
    }
    check_color "$color" allow-legacy
    [ -n "$BG_SMOKE" ] || die "BG_SMOKE is empty"
    for entry in $BG_SMOKE; do
        IFS=: read -r wl remote mode path <<<"$entry"
        [ -n "$wl" ] && is_uint "${remote:-x}" && [ -n "$mode" ] || die "bad BG_SMOKE entry '$entry'"
        path=${path:-/}
        obj=$(colored "$wl" "$color")
        exists "$obj" || die "$obj does not exist"
        sel=$(pod_selector "$obj" "$color")
        pods=$(ready_pod_names "$sel")
        [ -n "$pods" ] || die "$obj has no ready pods"
        passed=0
        failed=0
        for pod in $pods; do
            if check_pod "$pod" "$remote" "$mode" "$path"; then
                log "  ok   $pod:$remote $mode $path"
                passed=$((passed + 1))
            else
                log "  FAIL $pod:$remote $mode $path"
                failed=$((failed + 1))
            fi
        done
        case "$mode" in
            *-any) [ "$passed" -ge 1 ] || die "smoke failed for $obj: no pod answered" ;;
            *) [ "$failed" -eq 0 ] || die "smoke failed for $obj: $failed pod(s) failed" ;;
        esac
    done
    log "smoke tests passed for color=$color"
}

check_images() {
    local obj=$1 tag=$2 image img matched=0
    for image in $(k get "$obj" -o json | jq -r '.spec.template.spec.containers[].image'); do
        for img in $BG_IMAGES; do
            if [ "$image" = "$img" ] || [[ "$image" == "$img:"* ]] || [[ "$image" == "$img@"* ]]; then
                matched=1
                [ "$image" = "$img:$tag" ] || die "$obj runs $image, expected $img:$tag"
            fi
        done
    done
    [ "$matched" = 1 ] || die "no container of $obj uses any image in BG_IMAGES ($BG_IMAGES)"
}

cmd_deploy() {
    local color=$1 tag=$2 state active dir img wl obj want cur
    [ -n "$BG_WORKLOADS" ] || {
        log "no colored workloads configured; nothing to deploy"
        return 0
    }
    check_color "$color"
    [ -n "$tag" ] || die "deploy needs a tag"
    ensure_consistent
    state=$(detect_state)
    # Legacy Services select {app, environment} only, so new pods would take traffic before any smoke test.
    [ "$state" != legacy ] || die "the Services still select legacy pods without a color; run prepare first"
    active=$(active_color)
    [ "$color" != "$active" ] || die "refusing to deploy to the active color '$color'"
    dir="$BG_ROOT/kustomize/colors/$ENV_NAME-$color"
    [ -f "$dir/kustomization.yaml" ] || die "missing $dir/kustomization.yaml"
    [ -n "$BG_IMAGES" ] || die "BG_IMAGES is empty"
    for img in $BG_IMAGES; do
        (cd "$dir" && "$KUSTOMIZE" edit set image "$img=$img:$tag")
    done
    # Remember each pod template, so a redeploy of an unchanged template (a moving tag such as `dev`)
    # still restarts the pods and pulls the image again.
    local -A template_before=()
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$color")
        if exists "$obj" && [ "$(spec_replicas "$obj")" -gt 0 ]; then
            template_before[$obj]=$(k get "$obj" -o json | jq -cS '.spec.template')
        fi
    done
    log "applying kustomize/colors/$ENV_NAME-$color with tag $tag"
    "$KUSTOMIZE" build "$dir" | k apply -f - >&2
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$color")
        exists "$obj" || die "$obj was not rendered by kustomize/colors/$ENV_NAME-$color"
        if [ -n "${template_before[$obj]:-}" ] &&
            [ "${template_before[$obj]}" = "$(k get "$obj" -o json | jq -cS '.spec.template')" ]; then
            log "$obj pod template is unchanged; restarting it to pull $tag again"
            k rollout restart "$obj" >&2
        fi
        if [ -n "$active" ] && exists "$(colored "$wl" "$active")"; then
            want=$(spec_replicas "$(colored "$wl" "$active")")
            cur=$(spec_replicas "$obj")
            if [ "${want:-0}" -gt "${cur:-0}" ]; then
                log "scaling $obj to $want replicas to match the active color"
                k scale "$obj" --replicas="$want" >&2
            fi
        fi
        k rollout status "$obj" --timeout="$BG_ROLLOUT_TIMEOUT" >&2
        workload_ready "$obj" || die "$obj is not fully ready after the rollout"
        check_images "$obj" "$tag"
        k annotate --overwrite "$obj" "$A_RELEASE=$tag" "$A_RETIRE=" >&2
    done
    log "color=$color runs $tag and is ready"
}

cmd_switch() {
    local color=$1 tag=${2:-} state active svc wl obj now retire_at
    [ -n "$BG_WORKLOADS" ] || {
        log "no colored workloads configured; nothing to switch"
        return 0
    }
    check_color "$color" allow-legacy
    state=$(detect_state)
    case "$state" in
        legacy) die "the Services still select legacy pods without a color; run prepare first" ;;
        drifted) repair_drift ;;
    esac
    active=$(active_color)
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$color")
        exists "$obj" || die "$obj does not exist"
        workload_ready "$obj" || die "$obj is not ready ($(ready_replicas "$obj")/$(spec_replicas "$obj"))"
        if [ -n "$tag" ] && [ "$(annotation "$obj" "$A_RELEASE")" != "$tag" ]; then
            die "$obj runs '$(annotation "$obj" "$A_RELEASE")', expected '$tag'"
        fi
    done
    if [ "$state" = fresh ]; then
        log "no stable Services yet; creating them on color=$color"
        apply_services "$color"
        wait_all_endpoints_exact "$color"
        for svc in $BG_SERVICES; do
            k annotate --overwrite "service/$svc" "$A_ACTIVE=$color" "$A_PREVIOUS=" "$A_SWITCHED=$(date -u +%FT%TZ)" >&2
        done
        log "traffic now goes to color=$color"
        return 0
    fi
    if [ "$active" = "$color" ]; then
        log "color=$color is already active"
        return 0
    fi

    if [ "$BG_SWITCH_OVERLAP_SECONDS" -gt 0 ]; then
        log "widening the Services to both colors for ${BG_SWITCH_OVERLAP_SECONDS}s"
        for svc in $BG_SERVICES; do
            k patch "service/$svc" --type=json -p '[{"op":"remove","path":"/spec/selector/color"}]' >&2
        done
        for svc in $BG_SERVICES; do
            if ! wait_endpoints_contain "$svc" "$color"; then
                log "new pods never joined service/$svc; restoring color=$active"
                apply_services "$active"
                die "switch to $color aborted"
            fi
        done
        sleep "$BG_SWITCH_OVERLAP_SECONDS"
    fi
    log "narrowing the Services to color=$color"
    for svc in $BG_SERVICES; do
        k patch "service/$svc" --type=merge -p "{\"spec\":{\"selector\":{\"color\":\"$color\"}}}" >&2
    done
    wait_all_endpoints_exact "$color"
    for svc in $BG_SERVICES; do
        k annotate --overwrite "service/$svc" "$A_ACTIVE=$color" "$A_PREVIOUS=$active" "$A_SWITCHED=$(date -u +%FT%TZ)" >&2
    done
    now=$(date +%s)
    retire_at=$((now + BG_RETIRE_AFTER_MINUTES * 60))
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$active")
        if exists "$obj"; then
            k annotate --overwrite "$obj" "$A_RETIRE=$retire_at" >&2
        fi
    done
    log "traffic now goes to color=$color (previous: $active, retire after $(date -u -d "@$retire_at" +%FT%TZ))"
}

cmd_verify() {
    local color=$1 previous=${2:-} failed=0 svc i url wl obj restorable=1
    [ -n "$BG_WORKLOADS" ] || {
        log "no colored workloads configured; nothing to verify"
        return 0
    }
    check_color "$color" allow-legacy
    [ "$previous" != none ] || previous=""
    [ "$(active_color)" = "$color" ] || die "color=$color is not active; nothing to verify"
    for svc in $BG_SERVICES; do
        if ! wait_endpoints_exact "$svc" "$color" 90; then
            failed=1
        fi
    done
    i=1
    while [ "$failed" = 0 ] && [ "$i" -le "$BG_VERIFY_ATTEMPTS" ]; do
        if [ -n "$BG_VERIFY_URLS" ]; then
            for url in $BG_VERIFY_URLS; do
                if ! curl -fsS -o /dev/null --max-time 10 --retry 2 --retry-all-errors --retry-delay 2 "$url"; then
                    log "verify $i/$BG_VERIFY_ATTEMPTS: $url failed"
                    failed=1
                fi
            done
        else
            if ! (cmd_smoke "$color"); then
                log "verify $i/$BG_VERIFY_ATTEMPTS: smoke checks failed"
                failed=1
            fi
        fi
        [ "$failed" = 0 ] && log "verify $i/$BG_VERIFY_ATTEMPTS ok"
        i=$((i + 1))
        if [ "$failed" = 0 ] && [ "$i" -le "$BG_VERIFY_ATTEMPTS" ]; then
            sleep "$BG_VERIFY_INTERVAL_SECONDS"
        fi
    done
    if [ "$failed" = 0 ]; then
        log "color=$color verified"
        return 0
    fi
    if [ -z "$previous" ] || [ "$previous" = "$color" ]; then
        die "verification of color=$color failed and there is no previous color to restore"
    fi
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$previous")
        if ! exists "$obj" || ! workload_ready "$obj"; then
            restorable=0
        fi
    done
    [ "$restorable" = 1 ] || die "verification of color=$color failed and color=$previous is not running; run rollback"
    log "verification failed; switching traffic back to color=$previous"
    cmd_switch "$previous"
    die "verification of color=$color failed; traffic restored to color=$previous"
}

cmd_apply_shared() {
    local tag=$1 img obj
    if [ -z "$BG_SHARED_DIR" ]; then
        log "no shared resources configured"
        return 0
    fi
    [ -f "$BG_ROOT/$BG_SHARED_DIR/kustomization.yaml" ] || die "missing $BG_SHARED_DIR/kustomization.yaml"
    for img in $BG_SHARED_IMAGES; do
        [ -n "$tag" ] || die "apply-shared needs a tag when BG_SHARED_IMAGES is set"
        (cd "$BG_ROOT/$BG_SHARED_DIR" && "$KUSTOMIZE" edit set image "$img=$img:$tag")
    done
    log "applying $BG_SHARED_DIR"
    "$KUSTOMIZE" build "$BG_ROOT/$BG_SHARED_DIR" | k apply -f - >&2
    for obj in $BG_SHARED_ROLLOUTS; do
        k rollout status "$obj" --timeout="$BG_ROLLOUT_TIMEOUT" >&2
    done
}

adopt_legacy() {
    local wl svc current
    log "adopting the legacy workloads as color=legacy"
    for wl in $BG_WORKLOADS; do
        if ! exists "$wl"; then
            log "legacy $wl does not exist; skipping it"
            continue
        fi
        current=$(k get "$wl" -o json | jq -r '.spec.template.metadata.labels.color // ""')
        if [ "$current" != legacy ]; then
            k patch "$wl" --type=merge -p '{"spec":{"template":{"metadata":{"labels":{"color":"legacy"}}}}}' >&2
        fi
        k rollout status "$wl" --timeout="$BG_ROLLOUT_TIMEOUT" >&2
        k annotate --overwrite "$wl" "$A_RELEASE=legacy" >&2
    done
    apply_services legacy
    wait_all_endpoints_exact legacy
    for svc in $BG_SERVICES; do
        k annotate --overwrite "service/$svc" "$A_ACTIVE=legacy" "$A_PREVIOUS=" >&2
    done
}

cmd_prepare() {
    local state active="" target old_release="" wl
    state=$(detect_state)
    log "state: $state"
    case "$state" in
        none)
            output target_color none
            output old_color none
            output old_release none
            return 0
            ;;
        drifted) repair_drift ;;
        legacy) adopt_legacy ;;
    esac
    if [ "$state" != fresh ]; then
        active=$(active_color)
        apply_services "$active"
        for wl in $BG_WORKLOADS; do
            if exists "$(colored "$wl" "$active")"; then
                old_release=$(annotation "$(colored "$wl" "$active")" "$A_RELEASE")
                break
            fi
        done
    fi
    target=$(other_color "$active")
    output target_color "$target"
    output old_color "${active:-none}"
    output old_release "${old_release:-none}"
}

cmd_rollback() {
    local active previous wl obj spec saved
    [ -n "$BG_WORKLOADS" ] || die "no colored workloads configured"
    ensure_consistent
    [ "$(detect_state)" = colored ] || die "nothing to roll back (state: $(detect_state))"
    active=$(active_color)
    previous=$(annotation "service/$(primary_service)" "$A_PREVIOUS")
    [ -n "$previous" ] && [ "$previous" != "$active" ] || die "no previous color recorded"
    log "rolling back from color=$active to color=$previous"
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$previous")
        exists "$obj" || die "$obj no longer exists; deploy the previous release instead"
        spec=$(spec_replicas "$obj")
        if [ "${spec:-0}" -eq 0 ]; then
            saved=$(annotation "$obj" "$A_REPLICAS")
            is_uint "${saved:-x}" && [ "$saved" -ge 1 ] || saved=1
            log "scaling $obj back to $saved replicas"
            k scale "$obj" --replicas="$saved" >&2
        fi
        k rollout status "$obj" --timeout="$BG_ROLLOUT_TIMEOUT" >&2
        workload_ready "$obj" || die "$obj is not ready"
        k annotate --overwrite "$obj" "$A_RETIRE=" >&2
    done
    cmd_smoke "$previous"
    cmd_switch "$previous"
    cmd_verify "$previous" "$active"
}

cmd_retire() {
    local color=$1 release=$2 force=${3:-} state active wl obj rel retire_at now spec extra
    [ -n "$BG_WORKLOADS" ] || {
        log "no colored workloads configured; nothing to retire"
        return 0
    }
    if [ "$color" = none ] || [ -z "$color" ]; then
        log "skip: no previous color to retire"
        return 0
    fi
    check_color "$color" allow-legacy
    [ -n "$release" ] || die "retire needs the expected release (or '*')"
    state=$(detect_state)
    if [ "$state" != colored ]; then
        log "skip: state is '$state', not retiring anything"
        return 0
    fi
    active=$(active_color)
    if [ "$color" = "$active" ]; then
        log "skip: color=$color is active"
        return 0
    fi
    now=$(date +%s)
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$color")
        exists "$obj" || continue
        rel=$(annotation "$obj" "$A_RELEASE")
        if [ "$release" != '*' ] && [ "$rel" != "$release" ]; then
            log "skip: $obj now runs '$rel', not '$release' (a newer deploy owns it)"
            return 0
        fi
        retire_at=$(annotation "$obj" "$A_RETIRE")
        if [ "$force" != --force ]; then
            if ! is_uint "${retire_at:-x}"; then
                log "skip: $obj is not marked for retirement"
                return 0
            fi
            if [ "$now" -lt $((retire_at - 60)) ]; then
                log "skip: $obj may not be retired before $(date -u -d "@$retire_at" +%FT%TZ)"
                return 0
            fi
        fi
    done
    for wl in $BG_WORKLOADS; do
        obj=$(colored "$wl" "$color")
        exists "$obj" || continue
        if [ "$color" = legacy ]; then
            log "deleting legacy $obj"
            k delete "$obj" --wait=true >&2
        else
            spec=$(spec_replicas "$obj")
            if [ "${spec:-0}" -gt 0 ]; then
                k annotate --overwrite "$obj" "$A_REPLICAS=$spec" >&2
            fi
            log "scaling $obj to 0"
            k scale "$obj" --replicas=0 >&2
        fi
    done
    if [ "$color" = legacy ]; then
        for extra in $BG_LEGACY_EXTRAS; do
            log "deleting legacy $extra"
            k delete "$extra" --ignore-not-found=true >&2
        done
    fi
    log "color=$color retired"
}

cmd_status() {
    local state primary color wl obj
    state=$(detect_state)
    echo "env=$ENV_NAME namespace=$BG_NAMESPACE state=$state"
    [ "$state" = none ] && return 0
    primary=$(primary_service)
    if exists "service/$primary"; then
        echo "active=$(active_color) previous=$(annotation "service/$primary" "$A_PREVIOUS") switched-at=$(annotation "service/$primary" "$A_SWITCHED")"
    fi
    for color in legacy blue green; do
        for wl in $BG_WORKLOADS; do
            obj=$(colored "$wl" "$color")
            exists "$obj" || continue
            if [ "$color" = legacy ] && [ "$(k get "$obj" -o json | jq -r '.spec.template.metadata.labels.color // ""')" != legacy ]; then
                continue
            fi
            echo "$color $obj replicas=$(spec_replicas "$obj") ready=$(ready_replicas "$obj") release=$(annotation "$obj" "$A_RELEASE") retire-after=$(annotation "$obj" "$A_RETIRE")"
        done
    done
}

cmd_idle_color() {
    local tag=$1 state active color wl obj found="" old_release=""
    [ -n "$tag" ] || die "idle-color needs a tag"
    state=$(detect_state)
    case "$state" in
        none)
            output target_color none
            output old_color none
            output old_release none
            return 0
            ;;
        fresh) die "no Service exists yet in $ENV_NAME; deploy first" ;;
        legacy) die "the Services still select legacy pods without a color; run a deploy first" ;;
        drifted) die "a previous switch did not finish; run '$0 $ENV_NAME prepare' to repair it, then retry" ;;
    esac
    active=$(active_color)
    for color in blue green; do
        [ "$color" = "$active" ] && continue
        local ok=1
        for wl in $BG_WORKLOADS; do
            obj=$(colored "$wl" "$color")
            if ! exists "$obj" || [ "$(annotation "$obj" "$A_RELEASE")" != "$tag" ] || [ "$(ready_replicas "$obj")" -lt 1 ]; then
                ok=0
                break
            fi
        done
        if [ "$ok" = 1 ]; then
            found=$color
            break
        fi
    done
    [ -n "$found" ] || die "no idle color runs release '$tag' with ready pods in $ENV_NAME (active=$active); deploy it first"
    for wl in $BG_WORKLOADS; do
        if [ -n "$active" ] && exists "$(colored "$wl" "$active")"; then
            old_release=$(annotation "$(colored "$wl" "$active")" "$A_RELEASE")
        fi
        break
    done
    output target_color "$found"
    output old_color "${active:-none}"
    output old_release "${old_release:-none}"
}

cmd_manual_check() {
    local color=$1 entry wl remote mode path
    [ -n "$BG_WORKLOADS" ] || {
        echo "No colored workloads in $ENV_NAME."
        return 0
    }
    check_color "$color" allow-legacy
    for entry in $BG_SMOKE; do
        IFS=: read -r wl remote mode path <<<"$entry"
        echo "kubectl -n $BG_NAMESPACE port-forward $(colored "$wl" "$color") 8080:$remote   # then: curl http://127.0.0.1:8080${path:-/}  ($mode)"
    done
}

main() {
    [ $# -ge 2 ] || usage
    ENV_NAME=$1
    local cmd=$2
    shift 2
    case "$ENV_NAME" in
        dev | prod) ;;
        *) die "env must be dev or prod, got '$ENV_NAME'" ;;
    esac
    load_config
    case "$cmd" in
        status) cmd_status ;;
        prepare) cmd_prepare ;;
        deploy) cmd_deploy "${1:-}" "${2:-}" ;;
        smoke) cmd_smoke "${1:-}" ;;
        switch) cmd_switch "${1:-}" "${2:-}" ;;
        verify) cmd_verify "${1:-}" "${2:-}" ;;
        apply-shared) cmd_apply_shared "${1:-}" ;;
        rollback) cmd_rollback ;;
        retire) cmd_retire "${1:-}" "${2:-}" "${3:-}" ;;
        idle-color) cmd_idle_color "${1:-}" ;;
        retire-delay) echo "$BG_RETIRE_AFTER_MINUTES" ;;
        manual-check) cmd_manual_check "${1:-}" ;;
        *) usage ;;
    esac
}

main "$@"
