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
    printf 'pkgsync:x:999:999:pkgsync:/var/home/pkgsync:/bin/bash\n' > "$CASE/passwd"
    printf 'pkgsync:encrypted-password:19000:0:99999:7:::\n' > "$CASE/shadow"
    printf 'pkgsync:x:999:\n' > "$CASE/group"
    printf 'pkgsync:::\n' > "$CASE/gshadow"
    local file
    for file in passwd shadow group gshadow; do
        cp "$CASE/$file" "$PACKAGE_ROOT/etc/$file"
    done
    export CALL_LOG="$CASE/commands.log"
    : > "$CALL_LOG"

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

    cat > "$MOCK_BIN/id" <<EOF
#!/bin/bash
case "\${1:-}" in
    -u)
        if grep -q '^pkgsync:' "$PACKAGE_ROOT/etc/passwd"; then
            printf '999\n'
            exit 0
        fi
        exit 1
        ;;
    -nG)
        if grep -q '^pkgsync:' "$PACKAGE_ROOT/etc/passwd"; then
            printf 'pkgsync\n'
            exit 0
        fi
        exit 1
        ;;
    *) exit 1 ;;
esac
EOF

    cat > "$MOCK_BIN/adduser" <<EOF
#!/bin/bash
printf 'adduser %s\n' "\$*" >> "\$CALL_LOG"
if ! grep -q '^pkgsync:' "$PACKAGE_ROOT/etc/passwd"; then
    for file in passwd shadow group gshadow; do
        cat "$CASE/\$file" >> "$PACKAGE_ROOT/etc/\$file"
    done
fi
EOF

    cat > "$MOCK_BIN/getent" <<EOF
#!/bin/bash
case "\${1:-}" in
    passwd|shadow|group|gshadow) cat "$CASE/\$1" ;;
    *) exit 1 ;;
esac
EOF

    local command
    for command in addgroup usermod deluser pkill; do
        cat > "$MOCK_BIN/$command" <<EOF
#!/bin/bash
printf '$command %s\n' "\$*" >> "\$CALL_LOG"
EOF
    done

    cat > "$MOCK_BIN/chpasswd" <<'EOF'
#!/bin/bash
cat >/dev/null
printf 'chpasswd %s\n' "$*" >> "$CALL_LOG"
EOF

    cat > "$MOCK_BIN/deb-systemd-helper" <<EOF
#!/bin/bash
printf 'deb-systemd-helper %s\n' "\$*" >> "\$CALL_LOG"
case "\${1:-}" in
    debian-installed) [ -f "$CASE/systemd-state" ] ;;
    enable) touch "$CASE/systemd-state" ;;
    disable) : ;;
    purge) rm -f "$CASE/systemd-state" ;;
esac
EOF

    cat > "$MOCK_BIN/deb-systemd-invoke" <<'EOF'
#!/bin/bash
printf 'deb-systemd-invoke %s\n' "$*" >> "$CALL_LOG"
EOF

    cat > "$MOCK_BIN/systemctl" <<EOF
#!/bin/bash
printf 'systemctl %s\n' "\$*" >> "\$CALL_LOG"
case " \$* " in
    *" is-enabled "*) [ -f "$CASE/systemd-enabled" ] ;;
    *" is-active "*) [ -f "$CASE/systemd-active" ] ;;
    *) : ;;
esac
EOF

    chmod 755 "$MOCK_BIN"/*

    local script
    for script in preinst postinst prerm postrm; do
        sed -e "s|/etc|$PACKAGE_ROOT/etc|g" \
            -e "s|/usr/local|$PACKAGE_ROOT/usr/local|g" \
            -e "s|/usr/share/pkgsync|$PACKAGE_ROOT/usr/share/pkgsync|g" \
            -e "s|/var/log/pkgsync|$PACKAGE_ROOT/var/log/pkgsync|g" \
            -e "s|/var/home/pkgsync|$PACKAGE_ROOT/var/home/pkgsync|g" \
            -e "s|/var/lib/pkgsync-upgrade|$PACKAGE_ROOT/var/lib/pkgsync-upgrade|g" \
            -e "s|/bin/systemctl|$PACKAGE_ROOT/bin/systemctl|g" \
            -e "s|/run/systemd/system|$PACKAGE_ROOT/run/systemd/system|g" \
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
    run_maintainer_script prerm upgrade 3.28-1
    run_maintainer_script preinst upgrade 3.28
    run_maintainer_script postrm upgrade 3.28-1
    run_maintainer_script postinst configure 3.28
}

test_package_layout() {
    [ -f "$TEMPLATE" ]
    [ ! -e "$PROJECT_ROOT/etc/sudoers.d/pkgsync" ]
    [ -f "$PROJECT_ROOT/usr/lib/systemd/system/getty@tty12.service" ]
    [ ! -e "$PROJECT_ROOT/lib/systemd/system/getty@tty12.service" ]
    grep -qF 'cp -a etc usr $(CURDIR)/debian/pkgsync/' "$PROJECT_ROOT/debian/rules"
    grep -qF 'rm_conffile /etc/sudoers.d/pkgsync 3.28-1~ pkgsync' "$PROJECT_ROOT/debian/maintscript"
    local dependency
    for dependency in adduser file gpgv wget sudo; do
        grep -Eq "Depends:.*[ ,]$dependency([ ,]|$)" "$PROJECT_ROOT/debian/control"
    done
    grep -Eq 'Depends:.*[ ,]python3:any([ ,]|$)' "$PROJECT_ROOT/debian/control"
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

test_upgrade_preserves_home_and_disabled_service() {
    setup_case
    mkdir -p "$PACKAGE_ROOT/var/home/pkgsync" "$PACKAGE_ROOT/run/systemd/system"
    printf 'datos\n' > "$PACKAGE_ROOT/var/home/pkgsync/sentinel"
    upgrade_sudoers
    [ -f "$PACKAGE_ROOT/var/home/pkgsync/sentinel" ]
    ! grep -q '^deluser ' "$CALL_LOG"
    ! grep -q '^deb-systemd-helper enable ' "$CALL_LOG"
    ! grep -q '^deb-systemd-invoke \(stop\|restart\) ' "$CALL_LOG"
}

test_upgrade_restarts_enabled_service_without_reenabling() {
    setup_case
    mkdir -p "$PACKAGE_ROOT/run/systemd/system"
    touch "$CASE/systemd-enabled"
    upgrade_sudoers
    grep -q '^deb-systemd-invoke restart getty@tty12.service' "$CALL_LOG"
    ! grep -q '^deb-systemd-helper enable ' "$CALL_LOG"
    ! grep -q '^deb-systemd-invoke stop ' "$CALL_LOG"
}

test_password_is_only_set_on_user_creation() {
    setup_case
    local file
    for file in passwd shadow group gshadow; do
        sed -i '/^pkgsync:/d' "$PACKAGE_ROOT/etc/$file"
    done
    rm -f "$CASE/systemd-state"
    run_maintainer_script postinst configure ''
    [ "$(grep -c '^chpasswd ' "$CALL_LOG")" -eq 1 ]
    run_maintainer_script postinst configure 3.28-1
    [ "$(grep -c '^chpasswd ' "$CALL_LOG")" -eq 1 ]
}

test_sudoers_cleanup_only_removes_legacy_rule() {
    setup_case
    cat > "$PACKAGE_ROOT/etc/sudoers" <<'EOF'
# Documentacion pkgsync que debe conservarse
pkgsync ALL=(ALL) NOPASSWD:/usr/local/sbin/pkgsync
other ALL=(ALL) NOPASSWD:/usr/sbin/pkgsync-helper
root ALL=(ALL) ALL
EOF
    run_maintainer_script postinst configure 3.28
    ! grep -qF 'pkgsync ALL=(ALL) NOPASSWD:/usr/local/sbin/pkgsync' "$PACKAGE_ROOT/etc/sudoers"
    grep -qF '# Documentacion pkgsync que debe conservarse' "$PACKAGE_ROOT/etc/sudoers"
    grep -qF 'other ALL=(ALL) NOPASSWD:/usr/sbin/pkgsync-helper' "$PACKAGE_ROOT/etc/sudoers"
    grep -qF 'root ALL=(ALL) ALL' "$PACKAGE_ROOT/etc/sudoers"
}

test_postinst_tolerates_non_running_systemd() {
    setup_case
    mkdir -p "$PACKAGE_ROOT/bin"
    printf '#!/bin/bash\nexit 0\n' > "$PACKAGE_ROOT/bin/systemctl"
    chmod 755 "$PACKAGE_ROOT/bin/systemctl"
    cat > "$MOCK_BIN/systemctl" <<'EOF'
#!/bin/bash
exit 1
EOF
    chmod 755 "$MOCK_BIN/systemctl"
    run_maintainer_script postinst configure ''
    cmp -s "$TEMPLATE" "$PACKAGE_ROOT/etc/sudoers.d/pkgsync"
}

test_remove_preserves_data_and_purge_removes_it() {
    setup_case
    mkdir -p "$PACKAGE_ROOT/var/home/pkgsync" "$PACKAGE_ROOT/run/systemd/system"
    printf 'datos\n' > "$PACKAGE_ROOT/var/home/pkgsync/sentinel"
    run_maintainer_script prerm remove
    run_maintainer_script postrm remove
    [ -f "$PACKAGE_ROOT/var/home/pkgsync/sentinel" ]
    [ -f "$PACKAGE_ROOT/etc/sudoers.d/pkgsync" ]
    grep -q '^deb-systemd-invoke stop getty@tty12.service' "$CALL_LOG"
    grep -q '^deb-systemd-helper disable getty@tty12.service' "$CALL_LOG"
    ! grep -q '^deluser ' "$CALL_LOG"
    run_maintainer_script postrm purge
    [ ! -e "$PACKAGE_ROOT/var/home/pkgsync/sentinel" ]
    [ ! -e "$PACKAGE_ROOT/etc/sudoers.d/pkgsync" ]
    grep -q '^deluser --quiet --system pkgsync' "$CALL_LOG"
    grep -q '^deb-systemd-helper purge getty@tty12.service' "$CALL_LOG"
}

test_legacy_upgrade_restores_backup() {
    setup_case
    mkdir -p "$PACKAGE_ROOT/var/home/pkgsync" \
        "$PACKAGE_ROOT/etc/systemd/system/getty.target.wants" \
        "$PACKAGE_ROOT/etc/apt/apt.conf.d" \
        "$PACKAGE_ROOT/run/systemd/system"
    printf 'datos\n' > "$PACKAGE_ROOT/var/home/pkgsync/sentinel"
    printf 'keep=1\n' > "$PACKAGE_ROOT/etc/apt/apt.conf.d/99kernel-count"
    ln -s /lib/systemd/system/getty@tty12.service \
        "$PACKAGE_ROOT/etc/systemd/system/getty.target.wants/getty@tty12.service"
    touch "$CASE/systemd-enabled"
    run_maintainer_script preinst upgrade 3.28
    [ -f "$PACKAGE_ROOT/var/lib/pkgsync-upgrade/home/sentinel" ]
    [ -L "$PACKAGE_ROOT/var/lib/pkgsync-upgrade/links/getty.target.wants/getty@tty12.service" ]
    local file
    for file in passwd shadow group gshadow; do
        sed -i '/^pkgsync:/d' "$PACKAGE_ROOT/etc/$file"
    done
    rm -rf "$PACKAGE_ROOT/var/home/pkgsync"
    rm -f "$PACKAGE_ROOT/etc/systemd/system/getty.target.wants/getty@tty12.service" \
        "$PACKAGE_ROOT/etc/apt/apt.conf.d/99kernel-count"
    run_maintainer_script postinst configure 3.28
    [ -f "$PACKAGE_ROOT/var/home/pkgsync/sentinel" ]
    [ -L "$PACKAGE_ROOT/etc/systemd/system/getty.target.wants/getty@tty12.service" ]
    [ -f "$PACKAGE_ROOT/etc/apt/apt.conf.d/99kernel-count" ]
    grep -q '^pkgsync:encrypted-password:' "$PACKAGE_ROOT/etc/shadow"
    ! grep -q '^chpasswd ' "$CALL_LOG"
    grep -q '^deb-systemd-helper enable getty@tty12.service' "$CALL_LOG"
    [ ! -e "$PACKAGE_ROOT/var/lib/pkgsync-upgrade" ]
}

run_test 'package installs sudoers template outside conffile paths' test_package_layout
run_test 'upgrade preserves modified sudoers as dpkg-bak' test_upgrade_preserves_modified_sudoers
run_test 'upgrade replaces unmodified sudoers without backup' test_upgrade_replaces_unmodified_sudoers
run_test 'reinstall is idempotent' test_reinstall_is_idempotent
run_test 'purge removes sudoers and its backup' test_purge_removes_sudoers_and_backup
run_test 'upgrade preserves home and disabled service' test_upgrade_preserves_home_and_disabled_service
run_test 'upgrade restarts enabled service without reenabling' test_upgrade_restarts_enabled_service_without_reenabling
run_test 'password is only set on user creation' test_password_is_only_set_on_user_creation
run_test 'sudoers cleanup only removes legacy rule' test_sudoers_cleanup_only_removes_legacy_rule
run_test 'postinst tolerates non-running systemd' test_postinst_tolerates_non_running_systemd
run_test 'remove preserves data and purge removes it' test_remove_preserves_data_and_purge_removes_it
run_test 'legacy upgrade restores account home and service links' test_legacy_upgrade_restores_backup

printf '%d tests, %d failures\n' "$TESTS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
