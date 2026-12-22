#!/usr/bin/env bash
# Choose, for each released version, where it is deployed: dev, prod or both.
#
# Canonical copy: solomon/scripts/k8s/deploy-version.sh. Every repository that deploys to the cluster vendors a
# byte-identical copy at scripts/k8s/deploy-version.sh (`make sync-bluegreen` copies it, `make
# check-bluegreen-sync` verifies it). Change the canonical copy, run `make test-deploy-version`, then sync.
# Design and runbook: solomon/docs/blue-green-deployment.md ("Choosing where a version goes").
#
# Deploys never start on their own. A version reaches an environment only when someone asks for it:
#   - the Deploy workflow, started by hand (GitHub UI, `make deploy`, or `dispatch` below), or
#   - a `Deploy: dev|prod|both` trailer in the annotated release tag, which makes the Release workflow
#     start that same Deploy workflow once the images are pushed (`intent` below).
# Prod deploys stop with the new color idle. Traffic moves only on a separate `switch`.
#
# Usage (from the repository root):
#   scripts/k8s/deploy-version.sh <command> [args...]
#
# Commands used by the workflows:
#   resolve <version> <target>     Deploy workflow, `prepare` job. Normalize <version> (v1.2.3 or 1.2.3), check
#                                  <target> is dev, prod or both, check the tag exists, that its commit has the
#                                  blue/green layout (kustomize/bluegreen/<env>.env) and that every image of
#                                  BG_IMAGES/BG_SHARED_IMAGES exists with the version's tag. Prints tag,
#                                  docker_tag, sha, deploy_dev and deploy_prod (also written to $GITHUB_OUTPUT).
#   intent <tag>                   Release workflow. Print the `Deploy:` trailer of the annotated tag: dev, prod,
#                                  both or none (no trailer, or a lightweight tag). Fails on any other value.
#
# Commands for people (need the GitHub CLI, `gh auth login`):
#   dispatch <version> <target> [--repo owner/name] [--ref branch] [--watch]
#                                  Start the Deploy workflow for <version> on <target>.
#   switch <version> [--env prod|dev] [--repo owner/name] [--ref branch] [--watch]
#                                  Start the "Blue/green operations" workflow with action=switch: send traffic to
#                                  the idle color that runs <version> (default env: prod).
#   status <dev|prod> [--repo owner/name] [--ref branch] [--watch]
#                                  Start the "Blue/green operations" workflow with action=status.
#   runs [--repo owner/name]       List the latest Deploy workflow runs.
#
# --repo defaults to the repository of the current directory, --ref to its default branch (the workflow files
# must be on that branch for GitHub to start them).
#
# Environment:
#   DV_SKIP_FETCH=1         do not fetch the tag from origin (tests)
#   DV_SKIP_IMAGE_CHECK=1   do not check the images in the registry (tests)
#   DV_DISPATCH_WAIT        seconds to wait before looking up a started run (default 5)
set -euo pipefail

readonly DEPLOY_WORKFLOW=deploy.yaml
readonly OPS_WORKFLOW=bluegreen-ops.yaml
readonly RELEASE_WORKFLOW=Release

log() { printf '[deploy-version] %s\n' "$*" >&2; }
die() {
    printf '[deploy-version] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
    exit 2
}

output() {
    printf '%s=%s\n' "$1" "$2"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
    fi
}

summary() {
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        printf '%s\n' "$@" >>"$GITHUB_STEP_SUMMARY"
    fi
}

# v1.2.3 / 1.2.3 / v1.2.3-rc.1 -> v1.2.3 (the git tag). Anything else is refused.
normalize_tag() {
    local v=${1#v}
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]] ||
        die "version must look like v1.2.3 or v1.2.3-rc.1, got '$1'"
    echo "v$v"
}

check_target() {
    case "$1" in
        dev | prod | both) ;;
        *) die "target must be dev, prod or both, got '$1'" ;;
    esac
}

fetch_tag() {
    local tag=$1
    [ "${DV_SKIP_FETCH:-0}" = 1 ] && return 0
    git remote get-url origin >/dev/null 2>&1 || return 0
    # --force replaces a lightweight copy (as some checkouts create) with the annotated tag object.
    git fetch --quiet --force --no-tags origin "refs/tags/$tag:refs/tags/$tag" >&2 ||
        die "tag $tag does not exist on origin"
}

# Images of one env file, read from <sha> (the version being deployed, not the checked-out branch).
images_of() {
    local sha=$1 env=$2
    (
        BG_IMAGES=""
        BG_SHARED_IMAGES=""
        # shellcheck source=/dev/null
        . <(git show "$sha:kustomize/bluegreen/$env.env")
        echo "$BG_IMAGES $BG_SHARED_IMAGES"
    )
}

cmd_resolve() {
    local version=${1:-} target=${2:-} tag docker_tag sha envs env img missing=0
    [ -n "$version" ] || die "resolve needs a version"
    check_target "$target"
    tag=$(normalize_tag "$version")
    docker_tag=${tag#v}
    fetch_tag "$tag"
    sha=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || die "tag $tag does not exist"

    case "$target" in
        both) envs="dev prod" ;;
        *) envs=$target ;;
    esac
    for env in $envs; do
        git cat-file -e "$sha:kustomize/bluegreen/$env.env" 2>/dev/null ||
            die "$tag has no kustomize/bluegreen/$env.env: it predates blue/green and cannot be deployed to $env"
        for img in $(images_of "$sha" "$env"); do
            if [ "${DV_SKIP_IMAGE_CHECK:-0}" = 1 ]; then
                continue
            fi
            if docker manifest inspect "$img:$docker_tag" >/dev/null 2>&1; then
                log "image found: $img:$docker_tag"
            else
                log "image missing: $img:$docker_tag (did the Release workflow of $tag succeed?)"
                missing=1
            fi
        done
    done
    [ "$missing" = 0 ] || die "some images of $tag are missing"

    output tag "$tag"
    output docker_tag "$docker_tag"
    output sha "$sha"
    output deploy_dev "$([[ $target == dev || $target == both ]] && echo true || echo false)"
    output deploy_prod "$([[ $target == prod || $target == both ]] && echo true || echo false)"
    summary "### Deploy $tag → $target" "" "- commit: \`$sha\`" "- image tag: \`$docker_tag\`"
    if [[ $target == prod || $target == both ]]; then
        summary "- prod stops with the new color idle. Switch traffic with \`make deploy-switch VERSION=$tag\` or the \"Blue/green operations\" workflow (action \`switch\`)."
    fi
}

cmd_intent() {
    local tag=${1:-} msg line value=none
    [ -n "$tag" ] || die "intent needs a tag"
    fetch_tag "$tag"
    git rev-parse -q --verify "refs/tags/$tag" >/dev/null || die "tag $tag does not exist"
    if [ "$(git cat-file -t "refs/tags/$tag")" != tag ]; then
        log "$tag is a lightweight tag: no deploy requested"
        echo none
        return 0
    fi
    msg=$(git for-each-ref --format='%(contents)' "refs/tags/$tag")
    while IFS= read -r line; do
        if [[ "$line" =~ ^[[:space:]]*[Dd][Ee][Pp][Ll][Oo][Yy]:[[:space:]]*([^[:space:]]*)[[:space:]]*$ ]]; then
            value=$(tr '[:upper:]' '[:lower:]' <<<"${BASH_REMATCH[1]}")
        fi
    done <<<"$msg"
    case "$value" in
        dev | prod | both | none) ;;
        *) die "the Deploy trailer of $tag must be dev, prod, both or none, got '$value'" ;;
    esac
    log "$tag requests deploy target: $value"
    echo "$value"
}

# Shared option parsing for the gh commands: sets REPO, REF, WATCH, ENV_OPT and the positional ARGS.
parse_opts() {
    REPO=""
    REF=""
    WATCH=0
    ENV_OPT=""
    ARGS=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo) REPO=${2:?--repo needs a value}; shift 2 ;;
            --ref) REF=${2:?--ref needs a value}; shift 2 ;;
            --env) ENV_OPT=${2:?--env needs a value}; shift 2 ;;
            --watch) WATCH=1; shift ;;
            -*) die "unknown option $1" ;;
            *) ARGS+=("$1"); shift ;;
        esac
    done
    command -v gh >/dev/null || die "the GitHub CLI (gh) is required: https://cli.github.com"
    gh auth status >/dev/null 2>&1 || die "gh is not logged in: run 'gh auth login'"
    if [ -z "$REPO" ]; then
        REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner) || die "cannot tell the repository; pass --repo owner/name"
    fi
    if [ -z "$REF" ]; then
        REF=$(gh repo view "$REPO" --json defaultBranchRef -q .defaultBranchRef.name) || die "cannot read the default branch of $REPO"
    fi
}

# Start <workflow> and print (and optionally watch) the run it created.
run_workflow() {
    local workflow=$1 since run_id url
    shift
    since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    log "starting $workflow on $REPO@$REF: $*"
    gh workflow run "$workflow" -R "$REPO" --ref "$REF" "$@" >&2
    sleep "${DV_DISPATCH_WAIT:-5}"
    run_id=$(gh run list -R "$REPO" -w "$workflow" -e workflow_dispatch -L 5 --json databaseId,createdAt \
        -q "[.[] | select(.createdAt >= \"$since\")][0].databaseId // empty" 2>/dev/null || true)
    if [ -z "$run_id" ]; then
        log "started; find the run with: gh run list -R $REPO -w $workflow"
        return 0
    fi
    url=$(gh run view "$run_id" -R "$REPO" --json url -q .url 2>/dev/null || true)
    log "run: ${url:-$run_id}"
    if [ "$WATCH" = 1 ]; then
        gh run watch "$run_id" -R "$REPO" --exit-status
    fi
}

cmd_dispatch() {
    parse_opts "$@"
    [ "${#ARGS[@]}" -eq 2 ] || die "usage: dispatch <version> <dev|prod|both> [--repo owner/name] [--ref branch] [--watch]"
    local tag target=${ARGS[1]} release
    tag=$(normalize_tag "${ARGS[0]}")
    check_target "$target"
    gh api "repos/$REPO/git/ref/tags/$tag" >/dev/null 2>&1 || die "tag $tag does not exist in $REPO"
    release=$(gh run list -R "$REPO" -w "$RELEASE_WORKFLOW" --branch "$tag" -L 1 --json conclusion -q '.[0].conclusion // ""' 2>/dev/null || true)
    if [ "$release" != success ]; then
        log "warning: the Release run of $tag is '${release:-not found}'; the deploy fails if its images are missing"
    fi
    run_workflow "$DEPLOY_WORKFLOW" -f "version=$tag" -f "target=$target"
}

cmd_switch() {
    parse_opts "$@"
    [ "${#ARGS[@]}" -eq 1 ] || die "usage: switch <version> [--env prod|dev] [--repo owner/name] [--ref branch] [--watch]"
    local tag env=${ENV_OPT:-prod}
    tag=$(normalize_tag "${ARGS[0]}")
    case "$env" in dev | prod) ;; *) die "--env must be dev or prod, got '$env'" ;; esac
    run_workflow "$OPS_WORKFLOW" -f "environment=$env" -f action=switch -f "version=$tag"
}

cmd_status() {
    parse_opts "$@"
    [ "${#ARGS[@]}" -eq 1 ] || die "usage: status <dev|prod> [--repo owner/name] [--ref branch] [--watch]"
    case "${ARGS[0]}" in dev | prod) ;; *) die "env must be dev or prod, got '${ARGS[0]}'" ;; esac
    run_workflow "$OPS_WORKFLOW" -f "environment=${ARGS[0]}" -f action=status
}

cmd_runs() {
    parse_opts "$@"
    gh run list -R "$REPO" -w "$DEPLOY_WORKFLOW" -L 10
}

main() {
    [ $# -ge 1 ] || usage
    local cmd=$1
    shift
    case "$cmd" in
        resolve) cmd_resolve "${1:-}" "${2:-}" ;;
        intent) cmd_intent "${1:-}" ;;
        dispatch) cmd_dispatch "$@" ;;
        switch) cmd_switch "$@" ;;
        status) cmd_status "$@" ;;
        runs) cmd_runs "$@" ;;
        -h | --help | help) usage ;;
        *) usage ;;
    esac
}

main "$@"
