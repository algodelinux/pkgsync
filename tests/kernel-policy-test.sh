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
    BOOT_DIR="$CASE/boot"
    CONFIG_FILE="$CASE/pkgsync"
    KERNEL_COUNT_FILE="$CASE/99kernel-count"
    PURGE_BIN="$CASE/purge-old-kernels"
    CALL_LOG="$CASE/calls.log"
    mkdir -p "$BOOT_DIR"
    : > "$CONFIG_FILE"
    : > "$CALL_LOG"
    cat > "$PURGE_BIN" <<'EOF'
#!/bin/bash
printf 'purge' >> "$CALL_LOG"
printf ' %s' "$@" >> "$CALL_LOG"
printf '\n' >> "$CALL_LOG"
EOF
    chmod 755 "$PURGE_BIN"
}

run_helper() {
    env -u PKGSYNC_PURGE_OLD_KERNELS_OVERRIDE -u PKGSYNC_KEEP_LAST_KERNELS_OVERRIDE \
        CALL_LOG="$CALL_LOG" \
        PKGSYNC_CONFIG_FILE="$CONFIG_FILE" \
        PKGSYNC_BOOT_DIR="$BOOT_DIR" \
        PKGSYNC_KERNEL_COUNT_FILE="$KERNEL_COUNT_FILE" \
        PKGSYNC_PURGE_OLD_KERNELS_BIN="$PURGE_BIN" \
        "$@" "$HELPER"
}

add_kernels() {
    local count="$1"
    local flavor="${2:-generic}"
    local i
    for ((i = 1; i <= count; i++)); do
        touch "$BOOT_DIR/vmlinuz-6.$i.0-$flavor"
    done
}

test_missing_config_disables_purge() {
    setup_case
    rm -f "$CONFIG_FILE"
    add_kernels 3
    run_helper > "$CASE/output.log" 2>&1 &&
        [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_disabled_config_disables_purge() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="no"
KEEP_LAST_KERNELS="2"
EOF
    add_kernels 3
    run_helper > "$CASE/output.log" 2>&1 &&
        [ ! -e "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_unset_and_empty_values_use_defaults() {
    setup_case
    printf 'PURGE_OLD_KERNELS="yes"\n' > "$CONFIG_FILE"
    add_kernels 3
    run_helper > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "2";' "$KERNEL_COUNT_FILE" &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG" || return 1

    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="yes"
KEEP_LAST_KERNELS=""
EOF
    add_kernels 3
    run_helper > "$CASE/output.log" 2>&1 &&
        grep -qxF 'APT::NeverAutoRemove::KernelCount "2";' "$KERNEL_COUNT_FILE" &&
        grep -qxF 'purge -s --keep 2 -qy' "$CALL_LOG" || return 1

    setup_case
    printf 'KEEP_LAST_KERNELS="2"\n' > "$CONFIG_FILE"
    add_kernels 3
    run_helper > "$CASE/output.log" 2>&1 &&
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
        if run_helper > "$CASE/output.log" 2>&1; then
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
    run_helper > "$CASE/output.log" 2>&1 &&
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
    run_helper > "$CASE/output.log" 2>&1 &&
        [ -f "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ] || return 1

    touch "$BOOT_DIR/vmlinuz-6.3.0-generic"
    run_helper > "$CASE/output.log" 2>&1 &&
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
    run_helper > "$CASE/output.log" 2>&1 &&
        [ -f "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_caller_overrides_take_precedence() {
    setup_case
    cat > "$CONFIG_FILE" <<'EOF'
PURGE_OLD_KERNELS="no"
KEEP_LAST_KERNELS="3"
EOF
    add_kernels 3
    run_helper \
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
    run_helper > "$CASE/output.log" 2>&1 &&
        [ -f "$KERNEL_COUNT_FILE" ] && [ ! -s "$CALL_LOG" ]
}

test_softwareupdate_runs_policy_after_upgrade_and_locks() {
    local script="$PROJECT_ROOT/usr/sbin/softwareupdate"
    local upgrade_line policy_line clean_line
    upgrade_line=$(grep -n 'dist-upgrade' "$script" | head -n 1 | cut -d: -f1)
    policy_line=$(grep -nF 'wait_while_locked; /usr/lib/pkgsync/ensure-kernels' "$script" | head -n 1 | cut -d: -f1)
    clean_line=$(grep -nF "wait_while_locked; \$APT_COMMAND -y clean" "$script" | head -n 1 | cut -d: -f1)
    [ -n "$upgrade_line" ] && [ -n "$policy_line" ] && [ -n "$clean_line" ] &&
        [ "$upgrade_line" -lt "$policy_line" ] && [ "$policy_line" -lt "$clean_line" ]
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
run_test 'softwareupdate runs the policy after upgrading and waiting for locks' test_softwareupdate_runs_policy_after_upgrade_and_locks
run_test 'pkgsync passes its processed configuration' test_pkgsync_passes_processed_configuration

printf '1..%d\n' "$TESTS"
printf '%d tests, %d failures\n' "$TESTS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
