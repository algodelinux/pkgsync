#!/bin/bash
set -u

PROJECT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELPER="$PROJECT_ROOT/usr/lib/pkgsync/ensure-kernels"
ROOT=$(mktemp -d /tmp/kernel-policy-tests.XXXXXX)
trap 'rm -rf "$ROOT"' EXIT

TESTS=0
FAILURES=0

run_test() {
    local name="$1"
    shift
    TESTS=$((TESTS + 1))
    if "$@"; then
        printf 'ok %d - %s\n' "$TESTS" "$name"
    else
        printf 'not ok %d - %s\n' "$TESTS" "$name"
        FAILURES=$((FAILURES + 1))
    fi
}

setup_case() {
    CASE=$(mktemp -d "$ROOT/case.XXXXXX")
    CONFIG_FILE="$CASE/pkgsync"
    KERNEL_COUNT_FILE="$CASE/99kernel-count"
    PURGE_BIN="$CASE/purge-old-kernels"
    CALL_LOG="$CASE/calls.log"
    DPKG_QUERY_OUTPUT="$CASE/dpkg-query.out"
    MOCK_BIN="$CASE/bin"
    mkdir -p "$MOCK_BIN"
    : > "$CONFIG_FILE"
    : > "$CALL_LOG"
    : > "$DPKG_QUERY_OUTPUT"
    cat > "$PURGE_BIN" <<'EOF'
#!/bin/bash
printf 'purge' >> "$CALL_LOG"
printf ' %s' "$@" >> "$CALL_LOG"
printf '\n' >> "$CALL_LOG"
EOF
    cat > "$MOCK_BIN/dpkg-query" <<'EOF'
#!/bin/bash
cat "$DPKG_QUERY_OUTPUT"
EOF
    chmod 755 "$PURGE_BIN" "$MOCK_BIN/dpkg-query"
}

run_helper() {
    local mode="$1"
    shift
    local mode_args=()
    [ "$mode" = "all" ] || mode_args+=("$mode")
    env -u PKGSYNC_PURGE_OLD_KERNELS_OVERRIDE -u PKGSYNC_KEEP_LAST_KERNELS_OVERRIDE \
        CALL_LOG="$CALL_LOG" \
        DPKG_QUERY_OUTPUT="$DPKG_QUERY_OUTPUT" \
        PATH="$MOCK_BIN:$PATH" \
        PKGSYNC_CONFIG_FILE="$CONFIG_FILE" \
        PKGSYNC_KERNEL_COUNT_FILE="$KERNEL_COUNT_FILE" \
        PKGSYNC_PURGE_OLD_KERNELS_BIN="$PURGE_BIN" \
        "$@" "$HELPER" "${mode_args[@]}"
}

add_dpkg_package() {
    printf '%s\t%s\n' "$1" "${2:-ii }" >> "$DPKG_QUERY_OUTPUT"
}

add_kernel() {
    add_dpkg_package "linux-image-$1-$2" "${3:-ii }"
}

add_kernels() {
    local count="$1"
    local flavor="${2:-generic}"
    local i
    for ((i = 1; i <= count; i++)); do
        add_kernel "6.$i.0" "$flavor"
    done
}

run_softwareupdate_scenario() {
    local dist_status="${1:-0}"
    local repair_status="${2:-0}"
    local configure_status="${3:-0}"
    local helper_configure_status="${4:-0}"
    local helper_purge_status="${5:-0}"
    setup_case
    local apt_mock="$MOCK_BIN/apt-get"
    local kernel_helper_mock="$CASE/kernel-helper"
    local upgrade_block="$CASE/upgrade-block.sh"

    cat > "$kernel_helper_mock" <<'EOF'
#!/bin/bash
printf 'kernel-helper' >> "$CALL_LOG"
printf ' %s' "$@" >> "$CALL_LOG"
printf '\n' >> "$CALL_LOG"
if [ "${1:-}" = "--configure-only" ]; then
    exit "${HELPER_CONFIGURE_STATUS:-0}"
fi
exit "${HELPER_PURGE_STATUS:-0}"
EOF

    cat > "$apt_mock" <<'EOF'
#!/bin/bash
printf 'apt-get' >> "$CALL_LOG"
printf ' %s' "$@" >> "$CALL_LOG"
printf '\n' >> "$CALL_LOG"
case " $* " in
    *" -s upgrade "*)
        printf 'Inst linux-image-generic [6.8.0-3]\n'
        ;;
    *" dist-upgrade "*)
        exit "${DIST_UPGRADE_STATUS:-0}"
        ;;
    *" -fy install "*)
        exit "${REPAIR_STATUS:-0}"
        ;;
esac
exit 0
EOF

    cat > "$MOCK_BIN/dpkg" <<'EOF'
#!/bin/bash
printf 'dpkg' >> "$CALL_LOG"
printf ' %s' "$@" >> "$CALL_LOG"
printf '\n' >> "$CALL_LOG"
if [ "${1:-}" = "--configure" ]; then
    exit "${CONFIGURE_STATUS:-0}"
fi
exit 0
EOF

    chmod 755 "$kernel_helper_mock" "$apt_mock" "$MOCK_BIN/dpkg"

    awk '
        /^\/usr\/lib\/pkgsync\/ensure-kernels --configure-only/ { copy = 1 }
        copy { print }
        /wait_while_locked; \/usr\/lib\/pkgsync\/ensure-kernels --purge-only/ { exit }
    ' "$PROJECT_ROOT/usr/sbin/softwareupdate" |
        sed -e "s|/usr/lib/pkgsync/ensure-kernels|$kernel_helper_mock|g" \
            -e "s|/usr/sbin/launchpad-getkeys|$CASE/launchpad-getkeys-absent|g" \
            -e "s|/usr/bin/flatpak|$CASE/flatpak-absent|g" \
            -e "s|/usr/bin/snap|$CASE/snap-absent|g" \
            > "$upgrade_block"

    grep -qF -- '--configure-only' "$upgrade_block" &&
        grep -qF 'dist-upgrade' "$upgrade_block" &&
        grep -qF -- '--purge-only' "$upgrade_block" &&
        grep -qF "$kernel_helper_mock" "$upgrade_block" || return 1

    PATH="$MOCK_BIN:$PATH" \
        CALL_LOG="$CALL_LOG" \
        APT_COMMAND="$apt_mock" \
        APT_ARGS="--yes --quiet" \
        DIST_UPGRADE_STATUS="$dist_status" \
        REPAIR_STATUS="$repair_status" \
        CONFIGURE_STATUS="$configure_status" \
        HELPER_CONFIGURE_STATUS="$helper_configure_status" \
        HELPER_PURGE_STATUS="$helper_purge_status" \
        bash -c '
            wait_while_locked() { :; }
            check_apt_update() { :; }
            disable_failed_repositories() { :; }
            enable_repositories() { :; }
            solveapterrors() { :; }
            . "$1"
        ' _ "$upgrade_block" > "$CASE/output.log" 2>&1
    SCENARIO_STATUS=$?
    return 0
}

test_missing_config_disables_purge() {
    setup_case
    rm -f "$CONFIG_FILE"
    add_kernels 3
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_disabled_config_disables_purge() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="no"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 3
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_unset_and_empty_values_use_defaults() {
    setup_case
    printf 'PURGE_OLD_KERNELS="yes"\n' > "$CONFIG_FILE"
    add_kernels 3
    run_helper all > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "2";' "$KERNEL_COUNT_FILE" &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG" || return 1

    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS=""
EOF
    add_kernels 3
    run_helper all > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "2";' "$KERNEL_COUNT_FILE" &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG" || return 1

    setup_case
    printf 'KEEP_LAST_KERNELS="2"\n' > "$CONFIG_FILE"
    add_kernels 3
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_invalid_kernel_counts_are_rejected() {
    local value
    for value in 0 -1 abc 1.5; do
        setup_case
        cat > "$CONFIG_FILE" <<EOF
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="$value"
EOF
        add_kernels 3
        if run_helper all > "$CASE/output.log" 2>&1; then
            return 1
        fi
        grep -qF 'KEEP_LAST_KERNELS must be a positive integer' "$CASE/output.log" &&
            [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ] || return 1
    done
}

test_configured_keep_is_propagated() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="3"
EOF
    add_kernels 4
    run_helper all > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "3";' "$KERNEL_COUNT_FILE" &&
        grep -qxF 'purge -s --keep 3 -qy' "$CALL_LOG"
}

test_purge_only_runs_above_the_limit() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 2
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ -f "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ] || return 1

    add_kernel 6.3.0 generic
    run_helper all > "$CASE/output.log" 2>&1 &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG"
}

test_cloud_kernels_are_excluded_from_the_count() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 2 generic
    add_kernels 3 aws
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ -f "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_caller_overrides_take_precedence() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="no"
KEEP_LAST_KERNELS="3"
EOF
    add_kernels 3
    run_helper all \
        PKGSYNC_PURGE_OLD_KERNELS_OVERRIDE=yes \
        PKGSYNC_KEEP_LAST_KERNELS_OVERRIDE=2 \
        > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "2";' "$KERNEL_COUNT_FILE" &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG"
}

test_missing_purge_binary_is_not_an_error() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 3
    chmod 644 "$PURGE_BIN"
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ -f "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_configure_only_writes_policy_without_purging() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 3
    run_helper --configure-only > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "2";' "$KERNEL_COUNT_FILE" &&
        [ ! -s "$CALL_LOG" ]
}

test_purge_only_does_not_write_policy() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 3
    run_helper --purge-only > "$CASE/output.log" 2>&1 &&
        [ ! -e "$KERNEL_COUNT_FILE" ] &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG"
}

test_dpkg_versions_and_states_are_counted() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="1"
EOF
    add_dpkg_package 'linux-image-6.1.0-generic' 'ii '
    add_dpkg_package 'linux-image-unsigned-6.1.0-generic' 'ii '
    run_helper all > "$CASE/output.log" 2>&1 &&
        [ ! -s "$CALL_LOG" ] || return 1

    add_dpkg_package 'linux-image-6.2.0-generic' 'iF '
    run_helper all > "$CASE/output.log" 2>&1 &&
        grep -qxF 'purge -s --keep 1 -qy' "$CALL_LOG"
}

test_unknown_mode_is_rejected() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS="2"
EOF
    run_helper --unknown > "$CASE/output.log" 2>&1
    local status=$?
    [ "$status" -eq 2 ] && [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_softwareupdate_configures_before_and_purges_after_upgrade() {
    local script="$PROJECT_ROOT/usr/sbin/softwareupdate"
    local configure_line upgrade_line purge_line clean_line
    configure_line=$(grep -nF '/usr/lib/pkgsync/ensure-kernels --configure-only || exit 1' "$script" | head -n 1 | cut -d: -f1)
    upgrade_line=$(grep -n 'dist-upgrade' "$script" | head -n 1 | cut -d: -f1)
    purge_line=$(grep -nF 'wait_while_locked; /usr/lib/pkgsync/ensure-kernels --purge-only || exit 1' "$script" | head -n 1 | cut -d: -f1)
    clean_line=$(grep -nF "wait_while_locked; \$APT_COMMAND -y clean" "$script" | head -n 1 | cut -d: -f1)
    [ -n "$configure_line" ] && [ -n "$upgrade_line" ] && [ -n "$purge_line" ] && [ -n "$clean_line" ] &&
        [ "$configure_line" -lt "$upgrade_line" ] && [ "$upgrade_line" -lt "$purge_line" ] && [ "$purge_line" -lt "$clean_line" ]
}

test_softwareupdate_disables_automatic_removal() {
    if sed -n '1,15p' "$PROJECT_ROOT/usr/sbin/softwareupdate" | grep -qF -- '--auto-remove'; then
        return 1
    fi
}

test_failed_upgrade_does_not_purge_kernels() {
    run_softwareupdate_scenario 1 0 0 || return 1
    grep -qF 'dist-upgrade' "$CALL_LOG" &&
        grep -qF -- '-fy install' "$CALL_LOG" &&
        grep -qF -- '--configure -a' "$CALL_LOG" &&
        ! grep -qF -- '--purge-only' "$CALL_LOG"
}

test_successful_upgrade_purges_kernels() {
    run_softwareupdate_scenario 0 0 0 || return 1
    [ "$SCENARIO_STATUS" -eq 0 ] &&
        grep -qF 'dist-upgrade' "$CALL_LOG" &&
        grep -qF -- '--purge-only' "$CALL_LOG"
}

test_failed_repair_does_not_purge_kernels() {
    run_softwareupdate_scenario 0 1 0 || return 1
    grep -qF -- '-fy install' "$CALL_LOG" &&
        ! grep -qF -- '--purge-only' "$CALL_LOG"
}

test_failed_configuration_does_not_purge_kernels() {
    run_softwareupdate_scenario 0 0 1 || return 1
    grep -qF -- '--configure -a' "$CALL_LOG" &&
        ! grep -qF -- '--purge-only' "$CALL_LOG"
}

test_kernel_helper_failures_are_propagated() {
    run_softwareupdate_scenario 0 0 0 1 0 || return 1
    [ "$SCENARIO_STATUS" -ne 0 ] &&
        ! grep -qF 'dist-upgrade' "$CALL_LOG" || return 1

    run_softwareupdate_scenario 0 0 0 0 1 || return 1
    [ "$SCENARIO_STATUS" -ne 0 ] &&
        grep -qF -- '--purge-only' "$CALL_LOG"
}

test_pkgsync_passes_processed_configuration() {
    local script="$PROJECT_ROOT/usr/sbin/pkgsync"
    grep -qF "PKGSYNC_PURGE_OLD_KERNELS_OVERRIDE=\"\$PURGE_OLD_KERNELS\"" "$script" &&
        grep -qF "PKGSYNC_KEEP_LAST_KERNELS_OVERRIDE=\"\$KEEP_LAST_KERNELS\"" "$script" &&
        grep -qF 'log_output_pkgsync ensure_kernels' "$script"
}

run_test 'missing configuration disables purging' test_missing_config_disables_purge
run_test 'disabled configuration disables purging' test_disabled_config_disables_purge
run_test 'unset and empty values use documented defaults' test_unset_and_empty_values_use_defaults
run_test 'invalid kernel counts are rejected' test_invalid_kernel_counts_are_rejected
run_test 'configured keep value is propagated' test_configured_keep_is_propagated
run_test 'purge only runs above the configured limit' test_purge_only_runs_above_the_limit
run_test 'cloud kernels are excluded from the count' test_cloud_kernels_are_excluded_from_the_count
run_test 'caller overrides take precedence' test_caller_overrides_take_precedence
run_test 'missing purge binary is not an error' test_missing_purge_binary_is_not_an_error
run_test 'configure-only writes policy without purging' test_configure_only_writes_policy_without_purging
run_test 'purge-only does not write policy' test_purge_only_does_not_write_policy
run_test 'dpkg versions and states are counted' test_dpkg_versions_and_states_are_counted
run_test 'unknown mode is rejected' test_unknown_mode_is_rejected
run_test 'softwareupdate configures before and purges after upgrading' test_softwareupdate_configures_before_and_purges_after_upgrade
run_test 'softwareupdate disables automatic removal' test_softwareupdate_disables_automatic_removal
run_test 'failed upgrade does not purge kernels' test_failed_upgrade_does_not_purge_kernels
run_test 'successful upgrade purges kernels' test_successful_upgrade_purges_kernels
run_test 'failed repair does not purge kernels' test_failed_repair_does_not_purge_kernels
run_test 'failed configuration does not purge kernels' test_failed_configuration_does_not_purge_kernels
run_test 'kernel helper failures are propagated' test_kernel_helper_failures_are_propagated
run_test 'pkgsync passes its processed configuration' test_pkgsync_passes_processed_configuration

printf '1..%d\n' "$TESTS"
printf '%d tests, %d failures\n' "$TESTS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
