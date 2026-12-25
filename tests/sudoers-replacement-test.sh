#!/bin/bash
set -u

PROJECT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ROOT=$(mktemp -d /tmp/sudoers-replacement-tests.XXXXXX)
trap 'rm -rf -- "$ROOT"' EXIT
TESTS=0
FAILURES=0
MAINTSCRIPT=$(cat "$PROJECT_ROOT/debian/maintscript")
TEMPLATE="$PROJECT_ROOT/usr/share/pkgsync/sudoers.d/pkgsync"

run_test() {
    local name="$1"
    shift
    TESTS=$((TESTS + 1))
    if ( set -e; "$@" ); then
        printf 'ok %d - %s\n' "$TESTS" "$name"
    else
        printf 'not ok %d - %s\n' "$TESTS" "$name"
        FAILURES=$((FAILURES + 1))
    fi
}

setup_case() {
    CASE=$(mktemp -d "$ROOT/case.XXXXXX")
    MOCK_BIN="$CASE/bin"
    PACKAGE_ROOT="$CASE/root"
    mkdir -p "$MOCK_BIN" "$PACKAGE_ROOT/etc/sudoers.d" "$PACKAGE_ROOT/usr/share/pkgsync/sudoers.d"
    cp "$TEMPLATE" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync"
    cp "$TEMPLATE" "$PACKAGE_ROOT/usr/share/pkgsync/sudoers.d/pkgsync"

    local old_md5
    old_md5=$(md5sum "$PACKAGE_ROOT/etc/sudoers.d/pkgsync")
    old_md5=${old_md5%% *}
    cat > "$MOCK_BIN/dpkg-query" <<EOF
#!/bin/bash
if [ "\${1:-}" = "-L" ]; then
    printf '/etc/sudoers.d/pkgsync\n'
elif [ "\${1:-}" = "-W" ]; then
    printf ' /etc/sudoers.d/pkgsync $old_md5\n'
else
    exit 1
fi
EOF

    cat > "$MOCK_BIN/install" <<'EOF'
#!/bin/bash
args=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o|-g) shift 2 ;;
        *) args+=("$1"); shift ;;
    esac
done
/usr/bin/install "${args[@]}"
EOF

    cat > "$MOCK_BIN/id" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "-nG" ]; then
    printf 'pkgsync\n'
fi
EOF

    local command
    for command in adduser addgroup usermod chpasswd deluser pkill; do
        printf '#!/bin/bash\nexit 0\n' > "$MOCK_BIN/$command"
    done
    chmod 755 "$MOCK_BIN"/*

    local script
    for script in preinst postinst postrm; do
        sed -e "s|/etc|$PACKAGE_ROOT/etc|g" \
            -e "s|/usr/local|$PACKAGE_ROOT/usr/local|g" \
            -e "s|/usr/share/pkgsync|$PACKAGE_ROOT/usr/share/pkgsync|g" \
            -e "s|/var/log/pkgsync|$PACKAGE_ROOT/var/log/pkgsync|g" \
            -e "s|/var/home/pkgsync|$PACKAGE_ROOT/var/home/pkgsync|g" \
            -e "s|/bin/systemctl|$PACKAGE_ROOT/bin/systemctl|g" \
            -e "s|#DEBHELPER#|dpkg-maintscript-helper $MAINTSCRIPT -- \"\$@\"|" \
            "$PROJECT_ROOT/debian/$script" > "$CASE/$script"
    done
}

run_maintainer_script() {
    local script="$1"
    shift
    DPKG_ROOT="$PACKAGE_ROOT/" \
        DPKG_MAINTSCRIPT_NAME="$script" \
        DPKG_MAINTSCRIPT_PACKAGE=pkgsync \
        PATH="$MOCK_BIN:$PATH" \
        bash "$CASE/$script" "$@"
}

modify_sudoers() {
    printf '# cambio local\n' >> "$PACKAGE_ROOT/etc/sudoers.d/pkgsync"
    cp "$PACKAGE_ROOT/etc/sudoers.d/pkgsync" "$CASE/expected-backup"
}

upgrade_sudoers() {
    run_maintainer_script preinst upgrade 3.28
    run_maintainer_script postinst configure 3.28
}

test_package_layout() {
    [ -f "$TEMPLATE" ]
    [ ! -e "$PROJECT_ROOT/etc/sudoers.d/pkgsync" ]
    grep -qF 'cp -a etc lib usr $(CURDIR)/debian/pkgsync/' "$PROJECT_ROOT/debian/rules"
    grep -qF 'rm_conffile /etc/sudoers.d/pkgsync 3.28-1~ pkgsync' "$PROJECT_ROOT/debian/maintscript"
}

test_upgrade_preserves_modified_sudoers() {
    setup_case
    modify_sudoers
    upgrade_sudoers
    cmp -s "$TEMPLATE" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync"
    cmp -s "$CASE/expected-backup" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-bak"
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-backup" ]
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-remove" ]
    [ "$(stat -c '%a' "$PACKAGE_ROOT/etc/sudoers.d/pkgsync")" = "644" ]
}

test_upgrade_replaces_unmodified_sudoers() {
    setup_case
    upgrade_sudoers
    cmp -s "$TEMPLATE" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync"
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-bak" ]
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-backup" ]
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-remove" ]
}

test_reinstall_is_idempotent() {
    setup_case
    modify_sudoers
    upgrade_sudoers
    local before after
    before=$(md5sum "$PACKAGE_ROOT/etc/sudoers.d/pkgsync" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-bak")
    run_maintainer_script postinst configure 3.28-1
    after=$(md5sum "$PACKAGE_ROOT/etc/sudoers.d/pkgsync" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-bak")
    [ "$before" = "$after" ]
    cmp -s "$CASE/expected-backup" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-bak"
}

test_purge_removes_sudoers_and_backup() {
    setup_case
    modify_sudoers
    upgrade_sudoers
    run_maintainer_script postrm purge
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync" ]
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync.dpkg-bak" ]
}

run_test 'package installs sudoers template outside conffile paths' test_package_layout
run_test 'upgrade preserves modified sudoers as dpkg-bak' test_upgrade_preserves_modified_sudoers
run_test 'upgrade replaces unmodified sudoers without backup' test_upgrade_replaces_unmodified_sudoers
run_test 'reinstall is idempotent' test_reinstall_is_idempotent
run_test 'purge removes sudoers and its backup' test_purge_removes_sudoers_and_backup

printf '%d tests, %d failures\n' "$TESTS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
