#!/bin/bash
set -u

PROJECT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ROOT=$(mktemp -d /tmp/script-regressions.XXXXXX)
trap 'rm -rf -- "$ROOT"' EXIT
TESTS=0
FAILURES=0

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
    mkdir -p "$MOCK_BIN" "$CASE/tmp" "$CASE/work"
}

make_pkg_functions() {
    sed -e "s|/etc/pkgsync|$CASE/etc/pkgsync|g" \
        -e "s|/var/log/pkgsync|$CASE/log|g" \
        -e "s|/etc/apt/sources.list.d|$CASE/sources.list.d|g" \
        "$PROJECT_ROOT/usr/sbin/pkgsync" |
        sed '/^if (( \$EUID != 0 )); then$/,$d' > "$CASE/pkgsync-functions.sh"
}

test_pkgsync_remove_preserves_paths_and_exact_packages() {
    setup_case
    make_pkg_functions
    local file="$CASE/etc/pkgsync/musthave.d/lista con espacios.list"
    mkdir -p "$(dirname "$file")" "$CASE/log"
    printf 'foo\nfoobar\nfoo # comment\nother\n' > "$file"
    printf "Package foo in file %s isn't in repositories\n" "$file" > "$CASE/log/removefromlists.log"
    PKGSYNC_INHIBITED=1
    source "$CASE/pkgsync-functions.sh"
    WORK_DIR="$CASE/work"
    remove_packages_from_lists > "$CASE/output.log" 2>&1
    grep -qxF '#foo' "$file"
    grep -qxF '#foo # comment' "$file"
    grep -qxF 'foobar' "$file"
    grep -qxF 'other' "$file"
    grep -qF "$file" "$CASE/log/removedfromlists.log"
}

test_pkgsync_merge_preserves_paths() {
    setup_case
    make_pkg_functions
    mkdir -p "$CASE/etc/pkgsync/musthave.d" "$CASE/etc/pkgsync/mayhave.d" "$CASE/etc/pkgsync/maynothave.d"
    : > "$CASE/etc/pkgsync/musthave.ies"
    : > "$CASE/etc/pkgsync/mayhave.ies"
    : > "$CASE/etc/pkgsync/maynothave.ies"
    : > "$CASE/etc/pkgsync/musthave.orphan"
    printf 'foo\n' > "$CASE/etc/pkgsync/musthave.ies"
    printf 'zpack\nfoobar\n' > "$CASE/etc/pkgsync/musthave.d/paquetes con espacios"
    PKGSYNC_INHIBITED=1
    source "$CASE/pkgsync-functions.sh"
    WORK_DIR="$CASE/work"
    MUSTHAVE=""
    MAYHAVE=""
    MAYNOTHAVE=""
    ENSURE_ESSENTIAL=no
    merge_files > "$CASE/output.log" 2>&1
    grep -qxF 'foo' "$CASE/etc/pkgsync/musthave.all"
    grep -qxF 'zpack' "$CASE/etc/pkgsync/musthave.all"
    grep -qxF 'foobar' "$CASE/etc/pkgsync/musthave.all"
}

check_repository_restore() {
    local script="$1"
    setup_case
    awk '/^disable_failed_repositories \(\)/ { copy=1 } /^wait_while_locked \(\)/ { copy=0 } copy { print }' \
        "$PROJECT_ROOT/usr/sbin/$script" |
        sed "s|/etc/apt/sources.list.d|$CASE/sources.list.d|g" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    WORK_DIR="$CASE/work"
    mkdir -p "$CASE/sources.list.d"
    printf 'http://localhost:8080/repo\n' > "$WORK_DIR/failedrepositories"
    local file="$CASE/sources.list.d/repo con: espacios.list"
    printf 'deb http://localhost:8080/repo stable main\n' > "$file"
    printf 'deb http://manual.invalid stable main\n' > "$CASE/sources.list.d/manual.list.disabled"
    disable_failed_repositories
    [ -f "$file.disabled" ] && [ ! -e "$file" ] || return 1
    enable_repositories
    [ -f "$file" ] && [ ! -e "$file.disabled" ] || return 1
    [ -f "$CASE/sources.list.d/manual.list.disabled" ]
    [ ! -s "$WORK_DIR/disabled-repositories" ]
}

test_pkgsync_restores_only_own_repository_changes() {
    check_repository_restore pkgsync
}

test_softwareupdate_restores_only_own_repository_changes() {
    check_repository_restore softwareupdate
}

check_standalone_failed_repository_script() {
    local script="$1" action="$2"
    setup_case
    sed -e 's/if (( \$EUID != 0 )); then/if false; then/' \
        -e "s|/etc/apt/sources.list.d|$CASE/sources.list.d|g" \
        -e "s|/tmp/$script|$CASE/tmp/$script|g" \
        "$PROJECT_ROOT/usr/sbin/$script" > "$CASE/script.sh"
    cat > "$MOCK_BIN/apt-get" <<'EOF'
#!/bin/bash
printf 'Err:1 http://localhost:8080/repo stable InRelease\n'
EOF
    chmod 755 "$MOCK_BIN/apt-get"
    mkdir -p "$CASE/sources.list.d"
    local file="$CASE/sources.list.d/repo con: espacios.list"
    printf 'deb http://localhost:8080/repo stable main\n' > "$file"
    printf 'deb http://other.invalid stable main\n' > "$CASE/sources.list.d/other.list"
    case "$action" in
        disable)
            PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
            [ -f "$file.disabled" ] && [ ! -e "$file" ]
            ;;
        list)
            PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
            grep -qxF "$file" "$CASE/output.log"
            ;;
        remove)
            PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
            [ ! -e "$file" ]
            ;;
    esac
    [ -f "$CASE/sources.list.d/other.list" ]
}

test_disable_failed_repositories_handles_ports_and_paths() {
    check_standalone_failed_repository_script disable-failed-repositories disable
}

test_list_failed_repositories_handles_ports_and_paths() {
    check_standalone_failed_repository_script list-failed-repositories list
}

test_remove_failed_repositories_handles_ports_and_paths() {
    check_standalone_failed_repository_script remove-failed-repositories remove
}

test_clean_pkgsync_files_removes_only_exact_packages() {
    setup_case
    sed -e 's/if (( \$EUID != 0 )); then/if false; then/' \
        -e "s|/etc/pkgsync|$CASE/etc/pkgsync|g" \
        -e "s|/var/log/pkgsync|$CASE/log|g" \
        "$PROJECT_ROOT/usr/sbin/clean-pkgsync-files" > "$CASE/script.sh"
    cat > "$MOCK_BIN/apt-cache" <<'EOF'
#!/bin/bash
for package; do :; done
case "$package" in
    foo) printf 'N: Unable to locate package foo\n' ;;
    *) printf 'Candidate: 1\n' ;;
esac
EOF
    chmod 755 "$MOCK_BIN/apt-cache"
    local file="$CASE/etc/pkgsync/musthave.d/lista con espacios"
    mkdir -p "$(dirname "$file")"
    printf 'foo\nfoobar\nfoo # comment\nkeep\n' > "$file"
    printf 'foo\n' > "$CASE/etc/pkgsync/mayhave.20260101"
    PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
    ! grep -qxF 'foo' "$file"
    ! grep -qxF 'foo # comment' "$file"
    grep -qxF 'foobar' "$file"
    grep -qxF 'keep' "$file"
    grep -qxF 'foo' "$CASE/etc/pkgsync/mayhave.20260101"
    grep -qF "$file" "$CASE/log/removedfromlists.log"
    [ ! -e "$CASE/log/removefromlists.log" ]
}

test_musthave_minimize_removes_exact_package_and_dependencies() {
    setup_case
    sed -e 's/if (( \$EUID != 0 )); then/if false; then/' \
        -e "s|/etc/pkgsync|$CASE/etc/pkgsync|g" \
        -e "s|/var/log/pkgsync|$CASE/log|g" \
        -e "s|/tmp/musthave-minimize|$CASE/tmp/musthave-minimize|g" \
        "$PROJECT_ROOT/usr/sbin/musthave-minimize" > "$CASE/script.sh"
    cat > "$MOCK_BIN/apt-cache" <<'EOF'
#!/bin/bash
printf '  Depends: depfoo\n'
EOF
    chmod 755 "$MOCK_BIN/apt-cache"
    mkdir -p "$CASE/etc/pkgsync/musthave.d"
    printf 'depfoo\nfoo\nfoobar\nkeep\n' > "$CASE/etc/pkgsync/musthave"
    printf 'foo\n' > "$CASE/etc/pkgsync/musthave.d/seleccion"
    PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
    ! grep -qxF 'foo' "$CASE/etc/pkgsync/musthave"
    ! grep -qxF 'depfoo' "$CASE/etc/pkgsync/musthave"
    grep -qxF 'foobar' "$CASE/etc/pkgsync/musthave"
    grep -qxF 'keep' "$CASE/etc/pkgsync/musthave"
    [ -z "$(find "$CASE/tmp" -mindepth 1 -print -quit)" ]
}

test_musthave_build_preserves_similar_names_and_installed_state() {
    setup_case
    sed -e 's/if (( \$EUID != 0 )); then/if false; then/' \
        -e "s|/etc/pkgsync|$CASE/etc/pkgsync|g" \
        -e "s|/tmp/musthave-build|$CASE/tmp/musthave-build|g" \
        "$PROJECT_ROOT/usr/sbin/musthave-build" > "$CASE/script.sh"
    cat > "$MOCK_BIN/lsb_release" <<'EOF'
#!/bin/bash
printf 'Codename:\tbookworm\n'
EOF
    cat > "$MOCK_BIN/aptitude" <<'EOF'
#!/bin/bash
for last; do :; done
case "$last" in
    '?installed ?multiarch(same)') printf 'Package foo\n' ;;
    *) printf 'Package foo\nPackage foobar\n' ;;
esac
EOF
    cat > "$MOCK_BIN/dpkg-query" <<'EOF'
#!/bin/bash
for package; do :; done
case "$package" in
    foo:i386) printf 'install ok installed' ;;
    foo:amd64) printf 'deinstall ok config-files' ;;
    *) exit 1 ;;
esac
EOF
    chmod 755 "$MOCK_BIN/lsb_release" "$MOCK_BIN/aptitude" "$MOCK_BIN/dpkg-query"
    mkdir -p "$CASE/etc"
    PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
    grep -qxF 'foo:i386' "$CASE/etc/pkgsync/musthave"
    grep -qxF 'foobar' "$CASE/etc/pkgsync/musthave"
    ! grep -qxF 'foo' "$CASE/etc/pkgsync/musthave"
    ! grep -qxF 'foo:amd64' "$CASE/etc/pkgsync/musthave"
    [ -z "$(find "$CASE/tmp" -mindepth 1 -print -quit)" ]
}

setup_download_case() {
    setup_case
    sed 's/if \[ "\$EUID" -ne 0 \]; then/if false; then/' \
        "$PROJECT_ROOT/usr/sbin/download_pkg_and_deps" > "$CASE/script.sh"
    cat > "$MOCK_BIN/apt-get" <<'EOF'
#!/bin/bash
printf 'apt-get' >> "$CALL_LOG"
printf ' %s' "$@" >> "$CALL_LOG"
printf '\n' >> "$CALL_LOG"
EOF
    cat > "$MOCK_BIN/apt-cache" <<'EOF'
#!/bin/bash
for last; do :; done
case " $* " in
    *" show "*) exit 0 ;;
esac
if [ "${1:-}" = "depends" ]; then
    case "$last" in
        foo) printf 'Depends: bar\nDepends: foobar\n' ;;
        bar|foobar) printf 'Depends: baz\n' ;;
    esac
fi
EOF
    chmod 755 "$MOCK_BIN/apt-get" "$MOCK_BIN/apt-cache"
    : > "$CASE/calls.log"
}

test_download_deduplicates_packages() {
    setup_download_case
    cd "$CASE/work"
    PATH="$MOCK_BIN:$PATH" CALL_LOG="$CASE/calls.log" bash "$CASE/script.sh" foo 2 > "$CASE/output.log" 2>&1
    grep -qxF 'apt-get download foo' "$CASE/calls.log"
    grep -qxF 'apt-get download bar' "$CASE/calls.log"
    grep -qxF 'apt-get download foobar' "$CASE/calls.log"
    [ "$(grep -c '^apt-get download baz$' "$CASE/calls.log")" -eq 1 ]
    [ "$(grep -c '^apt-get download ' "$CASE/calls.log")" -eq 4 ]
}

test_download_rejects_existing_output_before_apt() {
    setup_download_case
    mkdir -p "$CASE/work/foo"
    printf 'keep\n' > "$CASE/work/foo/sentinel"
    cd "$CASE/work"
    if PATH="$MOCK_BIN:$PATH" CALL_LOG="$CASE/calls.log" bash "$CASE/script.sh" foo 2 > "$CASE/output.log" 2>&1; then
        return 1
    fi
    grep -qxF 'keep' "$CASE/work/foo/sentinel"
    [ ! -s "$CASE/calls.log" ]
}

test_download_rejects_invalid_arguments_before_apt() {
    local args
    for args in 'foo 0' 'foo abc' '../bad' 'foo 1 extra'; do
        setup_download_case
        cd "$CASE/work"
        if PATH="$MOCK_BIN:$PATH" CALL_LOG="$CASE/calls.log" bash "$CASE/script.sh" $args > "$CASE/output.log" 2>&1; then
            return 1
        fi
        [ ! -s "$CASE/calls.log" ] || return 1
    done
}

check_expired_key_functions() {
    local script="$1"
    setup_case
    if [ "$script" = "apt-remove-expired-keys" ]; then
        sed '/^# Ensure we'"'"'re running as root$/,$d' "$PROJECT_ROOT/usr/sbin/$script" > "$CASE/functions.sh"
    else
        sed '/^# Initial checks$/,$d' "$PROJECT_ROOT/usr/sbin/$script" > "$CASE/functions.sh"
    fi
    source "$CASE/functions.sh"
    local fp_a=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    local fp_b=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
    local fp_c=CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC
    cat > "$CASE/colons" <<EOF
pub:e:1:0:0:1700000000:0:0:0:0:0:0:
fpr:::::::::$fp_a:
pub:u:1:0:0:1700000000:0:0:0:0:0:0:
fpr:::::::::$fp_b:
pub:e:1:0:0:1700000000:0:0:0:0:0:0:
fpr:::::::::$fp_c:
EOF
    gpg() {
        local with_colons=0 arg
        for arg in "$@"; do
            [ "$arg" = "--with-colons" ] && with_colons=1
        done
        if [ "$with_colons" -eq 1 ]; then
            cat "$CASE/colons"
        else
            printf 'gpg' >> "$CASE/delete.log"
            printf ' %s' "$@" >> "$CASE/delete.log"
            printf '\n' >> "$CASE/delete.log"
        fi
    }
    local fingerprints=()
    mapfile -t fingerprints < <(expired_key_fingerprints "$CASE/key ring.gpg")
    [ "${#fingerprints[@]}" -eq 2 ] || return 1
    [ "${fingerprints[0]}" = "$fp_a" ] && [ "${fingerprints[1]}" = "$fp_c" ] || return 1
    : > "$CASE/delete.log"
    remove_expired_from_keyring "$CASE/key ring.gpg" > "$CASE/output.log" 2>&1
    grep -qF -- "--delete-keys $fp_a" "$CASE/delete.log"
    grep -qF -- "--delete-keys $fp_c" "$CASE/delete.log"
    ! grep -qF -- "--delete-keys $fp_b" "$CASE/delete.log"
}

test_apt_remove_expired_keys_uses_exact_fingerprints() {
    check_expired_key_functions apt-remove-expired-keys
}

test_launchpad_expired_keys_uses_exact_fingerprints() {
    check_expired_key_functions launchpad-getkeys
}

test_purge_old_kernels_option_preserves_argument() {
    setup_case
    cat > "$CASE/inject" <<'EOF'
printf '<%s>\n' "${APT_OPTS[@]}"
exit 0
EOF
    awk -v inject="$CASE/inject" '
        $0 == "if [ \"$(id -u)\" != 0 ]; then" { print "if false; then"; next }
        $0 == "parse_options \"$@\"" {
            print
            while ((getline line < inject) > 0) print line
            next
        }
        { print }
    ' "$PROJECT_ROOT/usr/sbin/purge-old-kernels" > "$CASE/script.sh"
    bash "$CASE/script.sh" --option 'Dpkg::Options::=--force-confold' --quiet --yes > "$CASE/output.log" 2>&1
    grep -qxF '<-o>' "$CASE/output.log"
    grep -qxF '<Dpkg::Options::=--force-confold>' "$CASE/output.log"
    grep -qxF '<-q>' "$CASE/output.log"
    grep -qxF '<-y>' "$CASE/output.log"
    if bash "$CASE/script.sh" --option > "$CASE/missing.log" 2>&1; then
        return 1
    fi
}

test_purge_old_kernels_purges_all_rc_packages() {
    setup_case
    sed 's/if \[ "\$(id -u)" != 0 \]; then/if false; then/' \
        "$PROJECT_ROOT/usr/sbin/purge-old-kernels" > "$CASE/script.sh"
    cat > "$CASE/status" <<'EOF'
linux-image-6.8.0-45-generic	ii
linux-image-6.8.0-44-generic	rc
linux-headers-6.8.0-44-generic	rc
EOF
    cat > "$CASE/packages" <<'EOF'
linux-image-6.8.0-45-generic
linux-image-6.8.0-44-generic
linux-headers-6.8.0-44-generic
EOF
    cat > "$MOCK_BIN/dpkg-query" <<'EOF'
#!/bin/bash
case " $* " in
    *"db:Status-Abbrev"*) cat "$STATUS_FILE" ;;
    *) cat "$PACKAGES_FILE" ;;
esac
EOF
    cat > "$MOCK_BIN/uname" <<'EOF'
#!/bin/bash
printf '6.8.0-45-generic\n'
EOF
    chmod 755 "$MOCK_BIN/dpkg-query" "$MOCK_BIN/uname"
    PATH="$MOCK_BIN:$PATH" STATUS_FILE="$CASE/status" PACKAGES_FILE="$CASE/packages" \
        bash "$CASE/script.sh" --dry-run > "$CASE/output.log" 2>&1
    grep -qF 'apt-get purge linux-image-6.8.0-44-generic linux-headers-6.8.0-44-generic' "$CASE/output.log"
}

test_purge_simulation_excludes_packages_already_selected() {
    setup_case
    awk '/^sim_meta_extras\(\)/ { copy=1 } copy { print } copy && /^}/ { exit }' \
        "$PROJECT_ROOT/usr/sbin/purge-old-kernels" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    METAS='linux-generic
linux-headers-generic
linux-image-generic'
    local simulation='Remv linux-image-old
Remv linux-generic
Remv linux-headers-generic
Remv linux-image-generic'
    local extras
    extras=$(sim_meta_extras "$simulation" 'linux-image-old linux-generic')
    [ "$extras" = 'linux-headers-generic
linux-image-generic' ]
}

test_migrate_nvidia_preserves_modprobe_paths() {
    setup_case
    awk '/^# -* 3\. dpkg/ { print "exit 0"; exit } { print }' \
        "$PROJECT_ROOT/usr/sbin/migrate-nvidia470-nouveau" |
        sed -e 's/if \[ "\$(id -u)" -ne 0 \]; then/if false; then/' \
            -e "s|/var/log/migra-nouveau.log|$CASE/migra.log|g" \
            -e "s|/etc/modprobe.d|$CASE/modprobe.d|g" > "$CASE/script.sh"
    cat > "$MOCK_BIN/dpkg-query" <<'EOF'
#!/bin/bash
case " $* " in
    *"db:Status-Abbrev"*) printf 'nvidia-driver-470\tii \n' ;;
    *) printf 'nvidia-driver-470\n' ;;
esac
EOF
    cat > "$MOCK_BIN/apt-get" <<'EOF'
#!/bin/bash
exit 0
EOF
    chmod 755 "$MOCK_BIN/dpkg-query" "$MOCK_BIN/apt-get"
    mkdir -p "$CASE/modprobe.d"
    local file="$CASE/modprobe.d/blacklist con espacios.conf"
    printf 'blacklist nouveau\n' > "$file"
    PATH="$MOCK_BIN:$PATH" bash "$CASE/script.sh" -y > "$CASE/output.log" 2>&1
    [ -f "$file.pre-nouveau" ]
    grep -qxF 'blacklist nouveau' "$file.pre-nouveau"
    grep -qF '#blacklist nouveau' "$file"
}

test_kernel_count_arguments_are_positive_integers() {
    local value
    for value in 0 -1 abc; do
        if bash "$PROJECT_ROOT/usr/sbin/list-last-available-kernels" "$value" > "$ROOT/list-$value.log" 2>&1; then
            return 1
        fi
    done
    if bash "$PROJECT_ROOT/usr/sbin/list-last-available-kernels" 1 2 > "$ROOT/list-extra.log" 2>&1; then
        return 1
    fi
    local script
    for script in install-last-available-kernels install-last-available-proxmox-kernels; do
        setup_case
        sed 's/if (( EUID != 0 )); then/if false; then/' "$PROJECT_ROOT/usr/sbin/$script" > "$CASE/script.sh"
        if bash "$CASE/script.sh" 0 > "$CASE/zero.log" 2>&1; then
            return 1
        fi
        if bash "$CASE/script.sh" > "$CASE/missing.log" 2>&1; then
            return 1
        fi
        if bash "$CASE/script.sh" 1 2 > "$CASE/extra.log" 2>&1; then
            return 1
        fi
    done
}

test_select_next_kernel_tracks_brace_depth() {
    setup_case
    sed '/^# Verificar que se ejecute como superusuario$/,$d' \
        "$PROJECT_ROOT/usr/sbin/select-next-kernel" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    cat > "$CASE/grub.cfg" <<'EOF'
menuentry 'Principal' {
    linux /vmlinuz
}
submenu 'Opciones avanzadas' {
    menuentry 'Kernel uno' {
        linux /one
    }
    menuentry 'Kernel dos' {
        linux /two
    }
}
menuentry 'Ultimo' {
    linux /last
}
EOF
    parse_grub_config "$CASE/grub.cfg"
    [ "${#targets[@]}" -eq 4 ] || return 1
    [ "${targets[*]}" = '0 1>0 1>1 2' ] || return 1
    [ "${labels[1]}" = 'Opciones avanzadas ──> Kernel uno' ]
    [ "${labels[2]}" = 'Opciones avanzadas ──> Kernel dos' ]
    [ "${labels[3]}" = 'Ultimo' ]
}

test_softwareupdate_unlock_uses_elapsed_seconds() {
    setup_case
    awk '/^unlock_dpkg\(\)/ { copy=1 } copy { print } copy && /^}/ { exit }' \
        "$PROJECT_ROOT/usr/sbin/softwareupdate" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    cat > "$CASE/processes" <<'EOF'
PID ETIMES COMM ARGS
101 754 dpkg apt-get --configure
102 120 apt apt
EOF
    ps() {
        if [ "${1:-}" = "-eo" ]; then
            printf '%s\n' "$*" > "$CASE/ps.log"
            cat "$CASE/processes"
            return 0
        fi
        return 1
    }
    kill() {
        printf 'kill' >> "$CASE/kill.log"
        printf ' %s' "$@" >> "$CASE/kill.log"
        printf '\n' >> "$CASE/kill.log"
    }
    sleep() { :; }
    tee() { cat; }
    RED=""
    NC=""
    : > "$CASE/kill.log"
    unlock_dpkg 5 > "$CASE/output.log" 2>&1
    grep -qF 'pid,etimes,comm,args' "$CASE/ps.log"
    grep -qxF 'kill -TERM 101' "$CASE/kill.log"
    ! grep -qF '102' "$CASE/kill.log"
    grep -qF '12 minutos' "$CASE/output.log"
    ! grep -qF '754 minutos' "$CASE/output.log"
}

check_stat_failure() {
    local script="$1"
    setup_case
    awk '/^check_apt_update\(\)/ { copy=1 } copy { print } copy && /^}/ { exit }' \
        "$PROJECT_ROOT/usr/sbin/$script" |
        sed -e "s|^    local PKG_CACHE=.*|    local PKG_CACHE=\"$CASE/pkgcache\"|" \
            -e "s|^    local SRC_CACHE=.*|    local SRC_CACHE=\"$CASE/srcpkgcache\"|" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    : > "$CASE/pkgcache"
    WORK_DIR="$CASE/work"
    THRESHOLD_FOR_APT_UPDATE=1800
    GREEN=""
    RED=""
    NC=""
    stat() { return 1; }
    date() { printf '1000\n'; }
    apt-get() { : > "$CASE/apt-called"; }
    if check_apt_update > "$CASE/output.log" 2>&1; then
        return 1
    fi
    [ ! -e "$CASE/apt-called" ]
}

test_pkgsync_stat_failure_is_not_masked() {
    check_stat_failure pkgsync
}

test_softwareupdate_stat_failure_is_not_masked() {
    check_stat_failure softwareupdate
}

check_disk_by_id() {
    local script="$1"
    setup_case
    awk '/^get_disk_by_id\(\)/ { copy=1 } copy { print } copy && /^}/ { exit }' \
        "$PROJECT_ROOT/usr/sbin/$script" |
        sed "s|/dev/disk/by-id|$CASE/by-id|g" > "$CASE/functions.sh"
    mkdir -p "$CASE/by-id"
    : > "$CASE/disk"
    ln -s "$CASE/disk" "$CASE/by-id/ata-disk"
    ln -s "$CASE/disk" "$CASE/by-id/ata-disk-part1"
    source "$CASE/functions.sh"
    [ "$(get_disk_by_id "$CASE/disk")" = "$CASE/by-id/ata-disk" ] || return 1
    grep -qF 'EFI_BY_ID=$(get_disk_by_id "$EFI_DISK")' "$PROJECT_ROOT/usr/sbin/$script"
}

test_pkgsync_efi_uses_parent_disk_by_id() {
    check_disk_by_id pkgsync
}

test_shim_repair_uses_parent_disk_by_id() {
    check_disk_by_id shim-repair
}

test_remove_cloud_kernels_excludes_running_exactly() {
    setup_case
    awk '/^is_running_kernel_package\(\)/ { copy=1 } copy { print } copy && /^}/ { exit }' \
        "$PROJECT_ROOT/usr/sbin/remove-cloud-kernels" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    running_release='6.8.0-1010-aws'
    is_running_kernel_package 'linux-image-6.8.0-1010-aws'
    is_running_kernel_package 'linux-image-6.8.0-1010-aws:amd64'
    is_running_kernel_package 'linux-image-6.8.0-1010-aws-signed'
    ! is_running_kernel_package 'linux-image-6.8.0-1009-aws'
    running_release='6.12.0+deb13-amd64'
    is_running_kernel_package 'linux-image-6.12.0+deb13-amd64'
}

test_nightly_cron_delegates_to_pkgsync() {
    setup_case
    cat > "$CASE/pkgsync" <<'EOF'
#!/bin/bash
printf 'called\n' >> "$CALL_LOG"
EOF
    chmod 755 "$CASE/pkgsync"
    sed "s|/usr/sbin/pkgsync|$CASE/pkgsync|g" \
        "$PROJECT_ROOT/etc/cron.daily/nightly-pkgsync" > "$CASE/nightly"
    : > "$CASE/calls.log"
    CALL_LOG="$CASE/calls.log" /bin/sh "$CASE/nightly"
    [ "$(grep -c '^called$' "$CASE/calls.log")" -eq 1 ]
}

check_restore_ldconfig_url() {
    local distro="$1" candidate="$2" expected="$3"
    setup_case
    mkdir -p "$CASE/sbin"
    cat > "$CASE/os-release" <<EOF
ID=$distro
VERSION_ID="1"
VERSION_CODENAME="stable"
EOF
    sed -e 's/if command -v ldconfig >\/dev\/null 2>\&1; then/if false; then/' \
        -e "s|/etc/os-release|$CASE/os-release|g" \
        -e "s|/sbin|$CASE/sbin|g" \
        -e "s|/tmp/libc-bin-restore|$CASE/tmp/libc-bin-restore|g" \
        "$PROJECT_ROOT/usr/sbin/restore-ldconfig" > "$CASE/script.sh"
    cat > "$MOCK_BIN/dpkg" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "--print-architecture" ]; then
    printf 'amd64\n'
fi
EOF
    cat > "$MOCK_BIN/apt-cache" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "policy" ]; then
    printf '  Candidate: %s\n' "$CANDIDATE"
fi
EOF
    cat > "$MOCK_BIN/curl" <<'EOF'
#!/bin/bash
url="${@: -1}"
printf '%s\n' "$url" >> "$CURL_LOG"
output=""
while [ "$#" -gt 0 ]; do
    if [ "$1" = "-o" ]; then
        output="$2"
        shift 2
    else
        shift
    fi
done
if [ -n "$output" ]; then
    printf 'package\n' > "$output"
else
    printf 'Package: libc-bin\nFilename: pool/main/g/glibc/libc-bin_2.38-4_amd64.deb\n' | gzip -c
fi
EOF
    cat > "$MOCK_BIN/dpkg-deb" <<'EOF'
#!/bin/bash
mkdir -p "$3/sbin"
cat > "$3/sbin/ldconfig" <<'INNER'
#!/bin/sh
exit 0
INNER
chmod 755 "$3/sbin/ldconfig"
EOF
    cat > "$MOCK_BIN/apt-get" <<'EOF'
#!/bin/bash
exit 0
EOF
    chmod 755 "$MOCK_BIN/dpkg" "$MOCK_BIN/apt-cache" "$MOCK_BIN/curl" "$MOCK_BIN/dpkg-deb" "$MOCK_BIN/apt-get"
    : > "$CASE/curl.log"
    PATH="$MOCK_BIN:$PATH" CANDIDATE="$candidate" CURL_LOG="$CASE/curl.log" \
        bash "$CASE/script.sh" > "$CASE/output.log" 2>&1
    [ "$(tail -n 1 "$CASE/curl.log")" = "$expected" ]
    [ -x "$CASE/sbin/ldconfig" ]
    [ -z "$(find "$CASE/tmp" -mindepth 1 -print -quit)" ]
}

test_restore_ldconfig_strips_epoch_and_uses_https() {
    check_restore_ldconfig_url ubuntu '1:2.39-0ubuntu1' \
        'https://archive.ubuntu.com/ubuntu/pool/main/g/glibc/libc-bin_2.39-0ubuntu1_amd64.deb'
}

test_restore_ldconfig_fallback_builds_absolute_https_url() {
    check_restore_ldconfig_url debian '(none)' \
        'https://deb.debian.org/debian/pool/main/g/glibc/libc-bin_2.38-4_amd64.deb'
}

test_softwareupdate_efi_restores_working_directory() {
    setup_case
    awk '/^install_shim_if_uefi\(\) \(/ { copy=1 } copy { print } copy && /^\)/ { exit }' \
        "$PROJECT_ROOT/usr/sbin/softwareupdate" |
        sed -e "s|/sys/firmware/efi|$CASE/efi|g" \
            -e "s|/boot/efi|$CASE/boot-efi|g" \
            -e "s|/var/lib/grub/esp|$CASE/grub-esp|g" > "$CASE/functions.sh"
    source "$CASE/functions.sh"
    mkdir -p "$CASE/efi"
    WORK_DIR="$CASE/work"
    dpkg() {
        if [ "${1:-}" = "-l" ]; then
            printf 'rc shim-signed\n'
        fi
        return 0
    }
    findmnt() { printf '%s\n' "$CASE/esp1"; }
    apt-get() { return 0; }
    apt-cache() { return 0; }
    mount() { return 0; }
    umount() { return 0; }
    grub-install() { return 0; }
    local before="$PWD"
    install_shim_if_uefi > "$CASE/output.log" 2>&1
    [ "$PWD" = "$before" ]
    [ ! -e "$WORK_DIR/shim-repair" ]
}

check_lock_mutual_exclusion() {
    local script="$1" prefix="$2" start="$3"
    setup_case
    mkdir -p "$CASE/lock"
    awk -v start="$start" '
        $0 ~ start { copy=1 }
        copy {
            print
            if ($0 ~ /^WORK_DIR=\$\(mktemp/) exit
        }
    ' "$PROJECT_ROOT/usr/sbin/$script" |
        sed -e "s|/var/lock|$CASE/lock|g" \
            -e "s|/tmp/$prefix|$CASE/tmp/$prefix|g" > "$CASE/lock-block.sh"
    cat > "$CASE/wrapper" <<EOF
#!/bin/bash
SCRIPTNAME=wrapper
source "$CASE/lock-block.sh"
enable_repositories() { :; }
printf 'acquired\n' >> "$CASE/acquired.log"
sleep 3
EOF
    : > "$CASE/acquired.log"
    bash "$CASE/wrapper" > "$CASE/first.log" 2>&1 &
    local pid=$!
    local i
    for ((i=0; i<100; i++)); do
        [ -s "$CASE/acquired.log" ] && break
        sleep 0.05
    done
    [ -s "$CASE/acquired.log" ] || return 1
    local second_status=0
    bash "$CASE/wrapper" > "$CASE/second.log" 2>&1 || second_status=$?
    [ "$second_status" -eq 2 ] || return 1
    wait "$pid"
    [ "$(grep -c '^acquired$' "$CASE/acquired.log")" -eq 1 ]
    [ -f "$CASE/lock/wrapper.lock" ]
    [ -z "$(find "$CASE/tmp" -mindepth 1 -print -quit)" ]
}

test_pkgsync_lock_is_mutually_exclusive_and_persistent() {
    check_lock_mutual_exclusion pkgsync pkgsync '^LOCKFILE='
}

test_softwareupdate_lock_is_mutually_exclusive_and_persistent() {
    check_lock_mutual_exclusion softwareupdate softwareupdate '^lockfile='
}

test_softwareupdate_does_not_kill_unrelated_stopped_processes() {
    setup_case
    sed -e 's/if (( \$EUID != 0 )); then/if false; then/' \
        -e '/^TIMEOUT_FOR_DPKG_OR_APT="3m"$/,$d' \
        "$PROJECT_ROOT/usr/sbin/softwareupdate" > "$CASE/softwareupdate-functions.sh"
    source "$CASE/softwareupdate-functions.sh"
    WORK_DIR="$CASE/work"
    TIMEOUT_FOR_DPKG_OR_APT='3m'
    LC_ALL=C
    CALL_LOG="$CASE/kill.log"
    export CALL_LOG
    wait_while_locked() { :; }
    unlock_dpkg() { :; }
    restore_ldconfig() { :; }
    install_shim_if_uefi() { :; }
    reinstall_broken_dpkg() { :; }
    dpkg() { return 0; }
    apt-get() { return 0; }
    pgrep() { return 1; }
    ps() {
        if [ "${1:-}" = 'auwx' ]; then
            printf '%s\n' 'USER PID %CPU %MEM VSZ RSS TTY STAT START TIME COMMAND'
            printf '%s\n' 'alice 101 0.0 0.0 100 100 ? T 10:00 0:00 sleep 100'
            printf '%s\n' 'root 202 0.0 0.0 100 100 ? T 10:00 0:00 bash'
        else
            command ps "$@"
        fi
    }
    kill() {
        printf 'kill %s\n' "$*" >> "$CALL_LOG"
    }
    solveapterrors >/dev/null 2>&1
    [ ! -e "$CALL_LOG" ]
    ! grep -q 'sudo apt-get install --reinstall' "$PROJECT_ROOT/usr/sbin/softwareupdate"
}

test_release_version_is_consistent() {
    local version package_version
    version=$(sed -n 's/^export VERSION=//p' "$PROJECT_ROOT/usr/sbin/pkgsync")
    package_version=$(sed -n '1s/^pkgsync (\([^)]*\)).*/\1/p' "$PROJECT_ROOT/debian/changelog")
    [ -n "$version" ]
    [ "$version" = "$package_version" ]
    grep -qF "pkgsync $version" "$PROJECT_ROOT/README.md"
    grep -qF "pkgsync $version" "$PROJECT_ROOT/docs/recursos/pkgsync-articulo.md"
    grep -qF "name: pkgsync-$version~" "$PROJECT_ROOT/.github/workflows/ci.yml"
    gzip -dc "$PROJECT_ROOT/usr/share/man/man8/pkgsync.8.gz" | grep -qF "pkgsync $version"
    grep -qF "CONFIGURACIÓN POR DEFECTO · $version" "$PROJECT_ROOT/docs/recursos/pkgsync-infografia.svg"
}

test_default_configuration_is_consistent() {
    grep -qxF 'ENABLE="no"' "$PROJECT_ROOT/etc/default/pkgsync"
    grep -qxF 'LAUNCH_SINC_PUPPET="no"' "$PROJECT_ROOT/etc/default/pkgsync"
    grep -qxF 'LAUNCHPAD_GETKEYS_PROXY=""' "$PROJECT_ROOT/etc/default/pkgsync"
    cmp -s "$PROJECT_ROOT/etc/default/pkgsync" "$PROJECT_ROOT/usr/share/doc/pkgsync/examples/etc/default/pkgsync"
    local file
    for file in "$PROJECT_ROOT/README.md" "$PROJECT_ROOT/usr/share/doc/pkgsync/README.Debian" "$PROJECT_ROOT/docs/recursos/pkgsync-articulo.md" "$PROJECT_ROOT/docs/recursos/pkgsync-infografia.svg"; do
        grep -qF 'ENABLE="no"' "$file"
        grep -qF 'LAUNCH_SINC_PUPPET="no"' "$file"
        grep -qF 'LAUNCHPAD_GETKEYS_PROXY=""' "$file"
    done
    gzip -dc "$PROJECT_ROOT/usr/share/man/man8/pkgsync.8.gz" | grep -qF 'ENABLE="no"'
    gzip -dc "$PROJECT_ROOT/usr/share/man/man8/pkgsync.8.gz" | grep -qF 'LAUNCH_SINC_PUPPET="no"'
    gzip -dc "$PROJECT_ROOT/usr/share/man/man8/pkgsync.8.gz" | grep -qF 'LAUNCHPAD_GETKEYS_PROXY=""'
}

run_test 'release version is consistent across script, package, CI and docs' test_release_version_is_consistent
run_test 'default configuration is consistent across package and docs' test_default_configuration_is_consistent
run_test 'pkgsync remove preserves paths and exact packages' test_pkgsync_remove_preserves_paths_and_exact_packages
run_test 'pkgsync merge preserves paths' test_pkgsync_merge_preserves_paths
run_test 'pkgsync restores only its own repository changes' test_pkgsync_restores_only_own_repository_changes
run_test 'softwareupdate restores only its own repository changes' test_softwareupdate_restores_only_own_repository_changes
run_test 'disable failed repositories handles ports and paths' test_disable_failed_repositories_handles_ports_and_paths
run_test 'list failed repositories handles ports and paths' test_list_failed_repositories_handles_ports_and_paths
run_test 'remove failed repositories handles ports and paths' test_remove_failed_repositories_handles_ports_and_paths
run_test 'clean pkgsync files removes only exact packages' test_clean_pkgsync_files_removes_only_exact_packages
run_test 'musthave minimize removes exact package and dependencies' test_musthave_minimize_removes_exact_package_and_dependencies
run_test 'musthave build preserves similar names and installed state' test_musthave_build_preserves_similar_names_and_installed_state
run_test 'download deduplicates packages' test_download_deduplicates_packages
run_test 'download rejects existing output before apt' test_download_rejects_existing_output_before_apt
run_test 'download rejects invalid arguments before apt' test_download_rejects_invalid_arguments_before_apt
run_test 'apt remove expired keys uses exact fingerprints' test_apt_remove_expired_keys_uses_exact_fingerprints
run_test 'launchpad expired keys uses exact fingerprints' test_launchpad_expired_keys_uses_exact_fingerprints
run_test 'purge old kernels option preserves its argument' test_purge_old_kernels_option_preserves_argument
run_test 'purge old kernels purges all rc packages' test_purge_old_kernels_purges_all_rc_packages
run_test 'purge simulation excludes packages already selected' test_purge_simulation_excludes_packages_already_selected
run_test 'migrate nvidia preserves modprobe paths' test_migrate_nvidia_preserves_modprobe_paths
run_test 'kernel count arguments are positive integers' test_kernel_count_arguments_are_positive_integers
run_test 'select next kernel tracks brace depth' test_select_next_kernel_tracks_brace_depth
run_test 'softwareupdate unlock uses elapsed seconds' test_softwareupdate_unlock_uses_elapsed_seconds
run_test 'softwareupdate does not kill unrelated stopped processes' test_softwareupdate_does_not_kill_unrelated_stopped_processes
run_test 'pkgsync stat failure is not masked' test_pkgsync_stat_failure_is_not_masked
run_test 'softwareupdate stat failure is not masked' test_softwareupdate_stat_failure_is_not_masked
run_test 'restore ldconfig strips epoch and uses HTTPS' test_restore_ldconfig_strips_epoch_and_uses_https
run_test 'restore ldconfig fallback builds absolute HTTPS URL' test_restore_ldconfig_fallback_builds_absolute_https_url
run_test 'softwareupdate EFI restores working directory' test_softwareupdate_efi_restores_working_directory
run_test 'pkgsync lock is mutually exclusive and persistent' test_pkgsync_lock_is_mutually_exclusive_and_persistent
run_test 'softwareupdate lock is mutually exclusive and persistent' test_softwareupdate_lock_is_mutually_exclusive_and_persistent
run_test 'pkgsync EFI uses parent disk by-id' test_pkgsync_efi_uses_parent_disk_by_id
run_test 'shim repair uses parent disk by-id' test_shim_repair_uses_parent_disk_by_id
run_test 'remove cloud kernels excludes running exactly' test_remove_cloud_kernels_excludes_running_exactly
run_test 'nightly cron delegates to pkgsync' test_nightly_cron_delegates_to_pkgsync

printf '%d tests, %d failures\n' "$TESTS" "$FAILURES"
[ "$FAILURES" -eq 0 ]
