#!/bin/bash
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$ROOT/usr/sbin/launchpad-getkeys"
source <(sed '/^# Initial checks$/,$d' "$SCRIPT")

TESTS=0
FAILURES=0

setup() {
    KEYRING_DIR="$TEST_TMP/keyrings"
    OLDKEYFILE="$TEST_TMP/trusted.gpg"
    SOURCES_LIST_MAIN="$TEST_TMP/sources.list"
    SOURCES_LIST_D="$TEST_TMP/sources.list.d"
    TRUSTED_GPG_D="$TEST_TMP/trusted.gpg.d"
    APT_KEYRINGS_DIR="$TEST_TMP/apt-keyrings"
    KEYPATHS="$KEYRING_DIR $APT_KEYRINGS_DIR $TRUSTED_GPG_D"
    RUN_KEYRINGS_FILE=""
    PURGE_FORCE="no"
    mkdir -p "$KEYRING_DIR" "$SOURCES_LIST_D" "$TRUSTED_GPG_D" "$APT_KEYRINGS_DIR"
    : > "$SOURCES_LIST_MAIN"
    export GNUPGHOME="$TEST_TMP/gnupg"
    mkdir -m 700 "$GNUPGHOME"
}

run_test() {
    local name="$1" rc
    shift
    TESTS=$((TESTS + 1))
    (
        set -e
        TEST_TMP=$(mktemp -d)
        trap 'rm -rf "$TEST_TMP"' EXIT
        setup
        "$@"
    )
    rc=$?
    if [ "$rc" -eq 0 ]; then
        printf 'ok %d - %s\n' "$TESTS" "$name"
    else
        printf 'not ok %d - %s\n' "$TESTS" "$name"
        FAILURES=$((FAILURES + 1))
    fi
}

assert_exists() {
    if [ ! -e "$1" ]; then
        printf 'Expected path to exist: %s\n' "$1" >&2
        return 1
    fi
}

assert_missing() {
    if [ -e "$1" ]; then
        printf 'Expected path to be absent: %s\n' "$1" >&2
        return 1
    fi
}

assert_equal() {
    if [ "$1" != "$2" ]; then
        printf 'Expected <%s>, got <%s>\n' "$2" "$1" >&2
        return 1
    fi
}

assert_contains() {
    if ! grep -Fq -- "$2" "$1"; then
        printf 'Expected %s to contain: %s\n' "$1" "$2" >&2
        return 1
    fi
}

assert_not_contains() {
    if grep -Fq -- "$2" "$1"; then
        printf 'Expected %s not to contain: %s\n' "$1" "$2" >&2
        return 1
    fi
}

new_key() {
    gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "$1 <$1@example.invalid>" rsa1024 default never
}

first_fpr() {
    gpg --batch --with-colons --list-keys | awk -F: '/^fpr/{print $10; exit}'
}

write_reference() {
    local path="$1" keyring="$2"
    cat > "$path" <<EOF
Types: deb
URIs: https://referenced.example/debian
Suites: stable
Components: main
Signed-By: $keyring
EOF
}

test_convert_list_entries_only_matching_repo() {
    local list="$SOURCES_LIST_D/test.list" keyring="$KEYRING_DIR/new.gpg" output mode
    touch "$keyring"
    cat > "$list" <<'EOF'
deb https://one.example/ubuntu stable main
deb [arch=amd64 trusted=yes] https://two.example/debian bookworm main contrib
EOF
    chmod 640 "$list"
    convert_list_entries "$list" "https://one.example/ubuntu" "$keyring" >/dev/null
    output="$SOURCES_LIST_D/launchpad-getkeys_imported____one.example-ubuntu.sources"
    assert_exists "$output"
    assert_contains "$output" "URIs: https://one.example/ubuntu"
    assert_contains "$output" "Signed-By: $keyring"
    assert_equal "$(grep -c '^deb https://one.example/ubuntu' "$list")" "0"
    assert_equal "$(grep -c '^# launchpad-getkeys (deb822): deb https://one.example/ubuntu' "$list")" "1"
    assert_equal "$(grep -c '^deb \[arch=amd64 trusted=yes\] https://two.example/debian' "$list")" "1"
    assert_equal "$(grep -c 'launchpad-getkeys.*two.example' "$list")" "0"
    mode=$(stat -c '%a' "$list")
    assert_equal "$mode" "640"
}

test_add_signed_by_appends_and_preserves_mode() {
    local source="$SOURCES_LIST_D/test.sources" existing="$KEYRING_DIR/existing.gpg"
    local new="$KEYRING_DIR/new.gpg" mode count
    touch "$existing" "$new"
    cat > "$source" <<EOF
Types: deb
URIs: https://one.example/ubuntu
Suites: stable
Components: main
Signed-By: $existing
EOF
    chmod 640 "$source"
    add_signed_by "$source" "https://one.example/ubuntu" "$new" >/dev/null
    assert_contains "$source" "Signed-By: $existing, $new"
    mode=$(stat -c '%a' "$source")
    assert_equal "$mode" "640"
    add_signed_by "$source" "https://one.example/ubuntu" "$new" >/dev/null
    count=$(grep '^Signed-By:' "$source" | grep -oF "$new" | wc -l)
    assert_equal "$count" "1"
}

test_remove_empty_list_files_preserves_unrelated_files() {
    local converted="$SOURCES_LIST_D/converted.list" manual="$SOURCES_LIST_D/manual.list"
    local active="$SOURCES_LIST_D/active.list"
    printf '# launchpad-getkeys (deb822): deb https://one.example stable main\n' > "$converted"
    printf '# Manual repository notes\n' > "$manual"
    printf '# launchpad-getkeys (deb822): deb https://old.example stable main\ndeb https://active.example stable main\n' > "$active"
    remove_empty_list_files >/dev/null
    assert_missing "$converted"
    assert_exists "$manual"
    assert_exists "$active"
}

test_install_keyring_requires_official_repo() {
    dpkg() { return 1; }
    apt() { printf '%s\n' "$*" >> "$TEST_TMP/apt.log"; }
    install_keyring_if_missing debian >/dev/null
    assert_missing "$TEST_TMP/apt.log"
    printf 'deb https://deb.debian.org/debian bookworm main\n' > "$SOURCES_LIST_MAIN"
    install_keyring_if_missing debian >/dev/null
    assert_contains "$TEST_TMP/apt.log" "install -y --no-install-recommends debian-archive-keyring"
}

test_failed_known_source_preserves_target() {
    local target="$TEST_TMP/target.gpg"
    printf 'original-keyring' > "$target"
    wget() { return 1; }
    if download_key_from_known_sources EB3E94ADBE1229CF "$target"; then
        printf 'Expected the known-source download to fail\n' >&2
        return 1
    fi
    assert_equal "$(cat "$target")" "original-keyring"
}

test_append_key_preserves_existing_keys() {
    local first second source="$TEST_TMP/source.gpg" target="$TEST_TMP/target.gpg"
    local before after
    new_key First
    first=$(first_fpr)
    new_key Second
    second=$(gpg --batch --with-colons --list-keys Second | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --export "$first" > "$target"
    gpg --batch --export "$second" > "$source"
    append_key_to_keyring "$source" "$second" "$target"
    keyring_fprs "$target" > "$TEST_TMP/fprs"
    grep -Fxq "$first" "$TEST_TMP/fprs"
    grep -Fxq "$second" "$TEST_TMP/fprs"
    before=$(sha256sum "$target" | cut -d' ' -f1)
    if append_key_to_keyring "$source" 0000000000000000 "$target"; then
        printf 'Expected a mismatched key export to fail\n' >&2
        return 1
    fi
    after=$(sha256sum "$target" | cut -d' ' -f1)
    assert_equal "$after" "$before"
}

test_remove_migrated_source_checks_content_and_reference() {
    local first second src="$TRUSTED_GPG_D/source.gpg" dst="$KEYRING_DIR/destination.gpg"
    local reference="$SOURCES_LIST_D/repo.sources"
    new_key First
    first=$(first_fpr)
    new_key Second
    second=$(gpg --batch --with-colons --list-keys Second | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --export "$first" "$second" > "$src"
    gpg --batch --export "$first" > "$dst"
    write_reference "$reference" "$dst"
    remove_migrated_source "$src" "$dst" >/dev/null 2>&1
    assert_exists "$src"
    append_key_to_keyring "$src" "$second" "$dst"
    : > "$reference"
    remove_migrated_source "$src" "$dst" >/dev/null 2>&1
    assert_exists "$src"
    write_reference "$reference" "$dst"
    remove_migrated_source "$src" "$dst" >/dev/null 2>&1
    assert_missing "$src"
}

test_migrate_keyring_merges_ascii_and_repoints() {
    local first second src="$TRUSTED_GPG_D/merged.asc" dst="$KEYRING_DIR/merged.gpg"
    local reference="$SOURCES_LIST_D/repo.sources" result
    new_key First
    first=$(first_fpr)
    new_key Second
    second=$(gpg --batch --with-colons --list-keys Second | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --armor --export "$first" "$second" > "$src"
    gpg --batch --export "$first" > "$dst"
    write_reference "$reference" "$src"
    result=$(migrate_keyring "$src")
    assert_equal "$result" "$dst"
    keyring_contains_all "$src" "$dst"
    assert_contains "$reference" "Signed-By: $dst"
    assert_exists "$src"
    remove_migrated_source "$src" "$dst" >/dev/null 2>&1
    assert_missing "$src"
}

test_purge_preserves_protected_duplicate() {
    local fpr duplicate="$TRUSTED_GPG_D/duplicate.gpg" referenced="$KEYRING_DIR/referenced.gpg"
    new_key Shared
    fpr=$(first_fpr)
    gpg --batch --export "$fpr" > "$duplicate"
    gpg --batch --export "$fpr" > "$referenced"
    write_reference "$SOURCES_LIST_D/referenced.sources" "$referenced"
    printf 'deb https://unprotected.example/debian stable main\n' > "$SOURCES_LIST_D/unprotected.list"
    find_keyring_for_repo() { printf '%s\n' "$TRUSTED_GPG_D/duplicate.gpg"; }
    PURGE_FORCE="yes"
    purge_trusted_gpg_d >/dev/null
    assert_exists "$duplicate"
}

test_clean_preserves_unreadable_keyring() {
    local broken="$TRUSTED_GPG_D/broken.gpg"
    printf '\000\001\002\003' > "$broken"
    clean_trusted_gpg_d >/dev/null
    assert_exists "$broken"
}

test_add_signed_by_preserves_fingerprints() {
    local fingerprint_source="$SOURCES_LIST_D/fingerprint.sources" missing_source="$SOURCES_LIST_D/missing.sources"
    local new="$KEYRING_DIR/new.gpg" missing="$TEST_TMP/missing.gpg" fpr
    new_key Fingerprint
    fpr=$(first_fpr)
    touch "$new"
    write_reference "$fingerprint_source" "$fpr"
    write_reference "$missing_source" "$missing"
    add_signed_by "$fingerprint_source" "https://referenced.example/debian" "$new" >/dev/null
    assert_contains "$fingerprint_source" "Signed-By: $fpr, $new"
    add_signed_by "$missing_source" "https://referenced.example/debian" "$new" >/dev/null
    assert_contains "$missing_source" "Signed-By: $new"
    assert_not_contains "$missing_source" "$missing"
}

test_purge_preserves_fingerprint_reference() {
    local keyring="$TRUSTED_GPG_D/fingerprint.gpg" reference="$SOURCES_LIST_D/referenced.sources" fpr
    new_key Shared
    fpr=$(first_fpr)
    gpg --batch --export "$fpr" > "$keyring"
    write_reference "$reference" "$fpr"
    purge_trusted_gpg_d >/dev/null
    assert_exists "$keyring"
    write_reference "$reference" "${fpr: -16}!"
    purge_trusted_gpg_d >/dev/null
    assert_exists "$keyring"
}

test_purge_preserves_unverifiable_duplicate() {
    local fpr duplicate="$TRUSTED_GPG_D/duplicate.gpg" referenced="$KEYRING_DIR/referenced.gpg"
    new_key Shared
    fpr=$(first_fpr)
    gpg --batch --export "$fpr" > "$duplicate"
    gpg --batch --export "$fpr" > "$referenced"
    write_reference "$SOURCES_LIST_D/referenced.sources" "$referenced"
    printf 'deb https://unverifiable.example/debian stable main\n' > "$SOURCES_LIST_D/unverifiable.list"
    find_keyring_for_repo() { return 1; }
    purge_trusted_gpg_d >/dev/null
    assert_exists "$duplicate"
}

test_purge_removes_safe_duplicate() {
    local fpr duplicate="$TRUSTED_GPG_D/duplicate.gpg" referenced="$KEYRING_DIR/referenced.gpg"
    new_key Shared
    fpr=$(first_fpr)
    gpg --batch --export "$fpr" > "$duplicate"
    gpg --batch --export "$fpr" > "$referenced"
    write_reference "$SOURCES_LIST_D/referenced.sources" "$referenced"
    purge_trusted_gpg_d >/dev/null
    assert_missing "$duplicate"
}

test_failed_export_preserves_source_destination_and_references() {
    local first second src="$TRUSTED_GPG_D/b.gpg" dst="$KEYRING_DIR/b.gpg"
    local reference="$SOURCES_LIST_D/repo.sources" before="$TEST_TMP/destination.before"
    new_key First
    first=$(first_fpr)
    new_key Second
    second=$(gpg --batch --with-colons --list-keys Second | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --export "$first" > "$dst"
    gpg --batch --export "$second" > "$src"
    write_reference "$reference" "$src"
    cp "$dst" "$before"
    gpg() {
        local arg
        for arg in "$@"; do
            if [ "$arg" = '--export' ]; then return 1; fi
        done
        command gpg "$@"
    }
    if migrate_keyring "$src" > "$TEST_TMP/migrate.log" 2>&1; then
        printf 'Expected the migration to fail\n' >&2
        return 1
    fi
    unset -f gpg
    assert_exists "$src"
    assert_equal "$(sha256sum "$dst" | cut -d' ' -f1)" "$(sha256sum "$before" | cut -d' ' -f1)"
    assert_contains "$reference" "Signed-By: $src"
    if keyring_fprs "$dst" | grep -Fxq "$second"; then
        printf 'Failed export changed the destination\n' >&2
        return 1
    fi
}

run_test 'convert only matching one-line entries' test_convert_list_entries_only_matching_repo
run_test 'append Signed-By and preserve permissions' test_add_signed_by_appends_and_preserves_mode
run_test 'remove only converted empty list files' test_remove_empty_list_files_preserves_unrelated_files
run_test 'install distribution keyring only for official repos' test_install_keyring_requires_official_repo
run_test 'failed known-source download preserves target' test_failed_known_source_preserves_target
run_test 'append keys without replacing existing keys' test_append_key_preserves_existing_keys
run_test 'verify content and reference before removing migrated source' test_remove_migrated_source_checks_content_and_reference
run_test 'migrate ASCII keyring, merge keys and repoint references' test_migrate_keyring_merges_ascii_and_repoints
run_test 'purge preserves a duplicate used by an unprotected repo' test_purge_preserves_protected_duplicate
run_test 'clean preserves an unreadable keyring' test_clean_preserves_unreadable_keyring
run_test 'Signed-By preserves fingerprints and replaces missing paths' test_add_signed_by_preserves_fingerprints
run_test 'purge preserves full and short fingerprint references' test_purge_preserves_fingerprint_reference
run_test 'purge preserves duplicates when repositories are unverifiable' test_purge_preserves_unverifiable_duplicate
run_test 'purge removes a safe duplicate' test_purge_removes_safe_duplicate
run_test 'failed export preserves source, destination and references' test_failed_export_preserves_source_destination_and_references

printf '1..%d\n' "$TESTS"
if [ "$FAILURES" -ne 0 ]; then
    printf '%d test(s) failed\n' "$FAILURES" >&2
    exit 1
fi
