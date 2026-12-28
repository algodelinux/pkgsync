#!/bin/bash
set -u

PROJECT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ROOT=$(mktemp -d /tmp/launchpad-getkeys-tests.XXXXXX)
trap 'rm -rf "$ROOT"' EXIT
export GNUPGHOME="$ROOT/gnupg"
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

for name in A B; do
    cat > "$ROOT/key-$name.params" <<EOF
%no-protection
Key-Type: RSA
Key-Length: 2048
Name-Real: Test $name
Name-Email: $name@example.invalid
Expire-Date: 0
%commit
EOF
    if ! gpg --batch --generate-key "$ROOT/key-$name.params" >/dev/null 2>&1; then
        echo "No se pudo generar la clave de prueba $name" >&2
        exit 1
    fi
    gpg --export "Test $name" > "$ROOT/$name.gpg"
done

source <(sed '/^# Initial checks$/,$d' "$PROJECT_ROOT/usr/sbin/launchpad-getkeys")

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
    KEYRING_DIR="$CASE/keyrings"
    TRUSTED_GPG_D="$CASE/trusted.gpg.d"
    APT_KEYRINGS_DIR="$CASE/apt-keyrings"
    SOURCES_LIST_D="$CASE/sources.list.d"
    SOURCES_LIST_MAIN="$CASE/sources.list"
    RUN_KEYRINGS_FILE=""
    PURGE_FORCE="no"
    mkdir -p "$KEYRING_DIR" "$TRUSTED_GPG_D" "$APT_KEYRINGS_DIR" "$SOURCES_LIST_D"
    : > "$SOURCES_LIST_MAIN"
    list_unprotected_repos() { :; }
    find_keyring_for_repo() { return 1; }
    unset -f gpg 2>/dev/null || true
    unset -f wget 2>/dev/null || true
}

test_protected_duplicate_kept() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/ref.gpg"
    cp "$ROOT/A.gpg" "$TRUSTED_GPG_D/duplicate.gpg"
    cat > "$SOURCES_LIST_D/ref.sources" <<EOF
Types: deb
URIs: http://referenced.invalid
Suites: stable
Components: main
Signed-By: $KEYRING_DIR/ref.gpg
EOF
    cat > "$SOURCES_LIST_D/unprotected.list" <<'EOF'
deb http://unprotected.invalid stable main
EOF
    list_unprotected_repos() { printf '%s\n' 'http://unprotected.invalid stable'; }
    find_keyring_for_repo() { printf '%s\n' "$TRUSTED_GPG_D/duplicate.gpg"; }
    purge_trusted_gpg_d > "$CASE/output.log" 2>&1
    [ -f "$TRUSTED_GPG_D/duplicate.gpg" ]
}

test_unverifiable_duplicate_kept() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/ref.gpg"
    cp "$ROOT/A.gpg" "$TRUSTED_GPG_D/duplicate.gpg"
    cat > "$SOURCES_LIST_D/ref.sources" <<EOF
Types: deb
URIs: http://referenced.invalid
Suites: stable
Components: main
Signed-By: $KEYRING_DIR/ref.gpg
EOF
    list_unprotected_repos() { printf '%s\n' 'http://unverifiable.invalid stable'; }
    find_keyring_for_repo() { return 1; }
    purge_trusted_gpg_d > "$CASE/output.log" 2>&1
    [ -f "$TRUSTED_GPG_D/duplicate.gpg" ]
}

test_safe_duplicate_removed() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/ref.gpg"
    cp "$ROOT/A.gpg" "$TRUSTED_GPG_D/duplicate.gpg"
    cat > "$SOURCES_LIST_D/ref.sources" <<EOF
Types: deb
URIs: http://referenced.invalid
Suites: stable
Components: main
Signed-By: $KEYRING_DIR/ref.gpg
EOF
    purge_trusted_gpg_d > "$CASE/output.log" 2>&1
    [ ! -e "$TRUSTED_GPG_D/duplicate.gpg" ]
}

test_fingerprint_reference_kept() {
    setup_case
    cp "$ROOT/A.gpg" "$TRUSTED_GPG_D/fingerprint.gpg"
    local fpr
    fpr=$(keyring_fprs "$TRUSTED_GPG_D/fingerprint.gpg" | head -n 1)
    cat > "$SOURCES_LIST_D/ref.sources" <<EOF
Types: deb
URIs: http://referenced.invalid
Suites: stable
Components: main
Signed-By: $fpr
EOF
    purge_trusted_gpg_d > "$CASE/output.log" 2>&1
    [ -f "$TRUSTED_GPG_D/fingerprint.gpg" ]
}

test_failed_export_preserves_files() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/b.gpg"
    cp "$ROOT/B.gpg" "$TRUSTED_GPG_D/b.gpg"
    local src="$TRUSTED_GPG_D/b.gpg" dst="$KEYRING_DIR/b.gpg" fpr
    fpr=$(keyring_fprs "$src" | head -n 1)
    cp "$dst" "$CASE/destination.before"
    cat > "$SOURCES_LIST_D/b.list" <<EOF
deb [signed-by=$src] http://example.invalid stable main
EOF
    gpg() {
        local arg
        for arg in "$@"; do
            if [ "$arg" = '--export' ]; then return 1; fi
        done
        command gpg "$@"
    }
    if migrate_keyring "$src" > "$CASE/migrate.out" 2> "$CASE/migrate.err"; then
        unset -f gpg
        return 1
    fi
    unset -f gpg
    [ -f "$src" ] && cmp -s "$dst" "$CASE/destination.before" && \
        grep -qF "signed-by=$src" "$SOURCES_LIST_D/b.list" && \
        ! keyring_fprs "$dst" | grep -qxF "$fpr"
}

test_incomplete_destination_preserves_source() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/b.gpg"
    cp "$ROOT/B.gpg" "$TRUSTED_GPG_D/b.gpg"
    local src="$TRUSTED_GPG_D/b.gpg" dst="$KEYRING_DIR/b.gpg"
    if remove_migrated_source "$src" "$dst" > "$CASE/remove.out" 2>&1; then
        return 1
    fi
    [ -f "$src" ]
}

test_successful_migration_verified() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/b.gpg"
    cp "$ROOT/B.gpg" "$TRUSTED_GPG_D/b.gpg"
    local src="$TRUSTED_GPG_D/b.gpg" dst="$KEYRING_DIR/b.gpg" fpr_a fpr_b migrated
    fpr_a=$(keyring_fprs "$ROOT/A.gpg" | head -n 1)
    fpr_b=$(keyring_fprs "$src" | head -n 1)
    cat > "$SOURCES_LIST_D/b.list" <<EOF
deb [signed-by=$src] http://example.invalid stable main
EOF
    if ! migrated=$(migrate_keyring "$src"); then
        return 1
    fi
    [ "$migrated" = "$dst" ] && \
        keyring_fprs "$dst" | grep -qxF "$fpr_a" && \
        keyring_fprs "$dst" | grep -qxF "$fpr_b" && \
        grep -qF "signed-by=$dst" "$SOURCES_LIST_D/b.list" || return 1
    remove_migrated_source "$src" "$dst" > "$CASE/remove.out" 2>&1 && [ ! -e "$src" ]
}

test_signed_by_values_preserved() {
    setup_case
    cp "$ROOT/A.gpg" "$KEYRING_DIR/new.gpg"
    local fpr missing="$CASE/missing.gpg" new="$KEYRING_DIR/new.gpg"
    fpr=$(keyring_fprs "$ROOT/A.gpg" | head -n 1)
    cat > "$SOURCES_LIST_D/test.sources" <<EOF
Types: deb
URIs: http://example.invalid/debian
Suites: stable
Components: main
Signed-By: $fpr

Types: deb
URIs: http://example.invalid/debian
Suites: stable
Components: main
Signed-By: $missing

Types: deb
URIs: http://example.invalid/debian
Suites: stable
Components: main
Signed-By: $new

EOF
    add_signed_by "$SOURCES_LIST_D/test.sources" 'http://example.invalid/debian' "$new" > "$CASE/add.out" 2>&1
    grep -qF "Signed-By: $fpr" "$SOURCES_LIST_D/test.sources" && \
        ! grep -qF "$missing" "$SOURCES_LIST_D/test.sources" && \
        [ "$(grep -cF "Signed-By: $new" "$SOURCES_LIST_D/test.sources")" -eq 2 ]
}

test_conversion_preserves_unrelated_entries() {
    setup_case
    local list="$SOURCES_LIST_D/mixed.list"
    cat > "$list" <<'EOF'
deb https://a.example stable main
deb https://b.example stable main
deb https://c.example stable main
EOF
    convert_list_entries "$list" 'https://a.example' "$KEYRING_DIR/a.gpg" >/dev/null
    convert_list_entries "$list" 'https://b.example' "$KEYRING_DIR/b.gpg" >/dev/null
    [ "$(grep -c '^deb ' "$list")" -eq 1 ]
    [ "$(grep -cF '# launchpad-getkeys (deb822): deb https://a.example' "$list")" -eq 1 ]
    [ "$(grep -cF '# launchpad-getkeys (deb822): deb https://b.example' "$list")" -eq 1 ]
    ! grep -qF '# launchpad-getkeys (deb822): deb https://c.example' "$list"
    grep -qF 'deb https://c.example stable main' "$list"
}

test_conversion_without_match_preserves_file_and_returns_failure() {
    setup_case
    local list="$SOURCES_LIST_D/other.list"
    printf 'deb https://c.example stable main\n' > "$list"
    cp "$list" "$CASE/before.list"
    if convert_list_entries "$list" 'https://a.example' "$KEYRING_DIR/a.gpg" >/dev/null; then
        return 1
    fi
    cmp -s "$list" "$CASE/before.list"
}

test_remove_empty_lists_only_removes_converted_files() {
    setup_case
    printf '# deb https://disabled.example stable main\n' > "$SOURCES_LIST_D/disabled.list"
    printf '# launchpad-getkeys (deb822): deb https://a.example stable main\n' > "$SOURCES_LIST_D/converted.list"
    remove_empty_list_files >/dev/null
    [ -f "$SOURCES_LIST_D/disabled.list" ]
    [ ! -e "$SOURCES_LIST_D/converted.list" ]
}

test_known_source_download_failure_is_propagated() {
    setup_case
    local target="$CASE/missing.gpg"
    wget() { return 1; }
    if download_key_from_known_sources EB3E94ADBE1229CF "$target" >/dev/null 2>&1; then
        unset -f wget
        return 1
    fi
    unset -f wget
    [ ! -e "$target" ]
}

test_known_source_download_validates_keyring() {
    setup_case
    local target="$CASE/microsoft.gpg" fpr
    gpg --armor --export 'Test A' > "$CASE/microsoft.asc"
    wget() { cat "$CASE/microsoft.asc"; }
    download_key_from_known_sources EB3E94ADBE1229CF "$target" >/dev/null 2>&1
    unset -f wget
    fpr=$(keyring_fprs "$ROOT/A.gpg" | head -n 1)
    keyring_fprs "$target" | grep -qxF "$fpr"
}

test_dead_force_option_is_removed() {
    ! grep -q 'FORCE_UPDATE' "$PROJECT_ROOT/usr/sbin/launchpad-getkeys"
    ! grep -q 'f ) FORCE_UPDATE' "$PROJECT_ROOT/usr/sbin/launchpad-getkeys"
}

run_test 'protected duplicate is kept' test_protected_duplicate_kept
run_test 'unverifiable duplicate is kept' test_unverifiable_duplicate_kept
run_test 'safe duplicate is removed' test_safe_duplicate_removed
run_test 'fingerprint reference is kept during purge' test_fingerprint_reference_kept
run_test 'failed export preserves source, destination and references' test_failed_export_preserves_files
run_test 'incomplete destination preserves source' test_incomplete_destination_preserves_source
run_test 'successful migration is verified before removal' test_successful_migration_verified
run_test 'Signed-By fingerprints and valid paths are preserved' test_signed_by_values_preserved
run_test 'conversion preserves unrelated entries' test_conversion_preserves_unrelated_entries
run_test 'conversion without match preserves file and returns failure' test_conversion_without_match_preserves_file_and_returns_failure
run_test 'remove empty lists only removes converted files' test_remove_empty_lists_only_removes_converted_files
run_test 'known source download failure is propagated' test_known_source_download_failure_is_propagated
run_test 'known source download validates keyring' test_known_source_download_validates_keyring
run_test 'dead force option is removed' test_dead_force_option_is_removed

printf '%d tests, %d failures\n' "$TESTS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
