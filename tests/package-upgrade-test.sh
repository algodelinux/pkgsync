#!/bin/bash
set -euo pipefail

if [ "${PKGSYNC_PACKAGE_TEST_ALLOW_DESTRUCTIVE:-}" != "1" ]; then
    echo 'Refusing to run package installation tests outside an authorized disposable CI environment' >&2
    exit 2
fi

if [ "$#" -ne 2 ]; then
    echo 'Usage: tests/package-upgrade-test.sh BASE_DEB_DIR NEW_DEB_DIR' >&2
    exit 2
fi

BASE_DIR=$(cd "$1" && pwd)
NEW_DIR=$(cd "$2" && pwd)

if [ "$(id -u)" -ne 0 ]; then
    exec sudo env PKGSYNC_PACKAGE_TEST_ALLOW_DESTRUCTIVE=1 bash "$0" "$BASE_DIR" "$NEW_DIR"
fi

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

mapfile -t base_debs < <(find "$BASE_DIR" -maxdepth 1 -type f -name '*.deb' -print)
mapfile -t new_debs < <(find "$NEW_DIR" -maxdepth 1 -type f -name '*.deb' -print)
[ "${#base_debs[@]}" -eq 1 ] || fail 'Expected exactly one base package'
[ "${#new_debs[@]}" -eq 1 ] || fail 'Expected exactly one new package'
BASE_DEB=${base_debs[0]}
NEW_DEB=${new_debs[0]}
BASE_VERSION=$(dpkg-deb -f "$BASE_DEB" Version)
NEW_VERSION=$(dpkg-deb -f "$NEW_DEB" Version)
WORK_DIR=$(mktemp -d /tmp/pkgsync-package-test.XXXXXX)
SYSTEMCTL_MOCK=/usr/local/sbin/systemctl
SYSTEMCTL_BACKUP="$WORK_DIR/systemctl.original"
SYSTEMCTL_MOCK_INSTALLED=false

cleanup() {
    status=$?
    apt-get purge -y pkgsync >/dev/null 2>&1 || true
    if [ "$SYSTEMCTL_MOCK_INSTALLED" = true ]; then
        rm -f "$SYSTEMCTL_MOCK"
        if [ -e "$SYSTEMCTL_BACKUP" ] || [ -L "$SYSTEMCTL_BACKUP" ]; then
            cp -a "$SYSTEMCTL_BACKUP" "$SYSTEMCTL_MOCK"
        fi
    fi
    rm -rf -- "$WORK_DIR"
    exit "$status"
}
trap cleanup EXIT

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
if ! PATH="/usr/sbin:/usr/bin:/sbin:/bin" command -v systemctl >/dev/null 2>&1; then
    apt-get install -y -qq systemd
fi
REAL_SYSTEMCTL=$(PATH="/usr/sbin:/usr/bin:/sbin:/bin" command -v systemctl)
if [ -e "$SYSTEMCTL_MOCK" ] || [ -L "$SYSTEMCTL_MOCK" ]; then
    cp -a "$SYSTEMCTL_MOCK" "$SYSTEMCTL_BACKUP"
fi
SYSTEMCTL_MOCK_INSTALLED=true
cat > "$SYSTEMCTL_MOCK" <<EOF
#!/bin/bash
case " \$* " in
    *" daemon-reload "*|*" start "*|*" stop "*|*" restart "*) exit 0 ;;
    *) exec "$REAL_SYSTEMCTL" "\$@" ;;
esac
EOF
chmod 755 "$SYSTEMCTL_MOCK"
export PATH="/usr/local/sbin:$PATH"

apt-get install -y "$BASE_DEB"
[ "$(dpkg-query -W -f='${Version}' pkgsync)" = "$BASE_VERSION" ] || fail 'Base package version mismatch'
systemctl enable getty@tty12.service >/dev/null 2>&1 || true
systemctl is-enabled --quiet getty@tty12.service || fail 'Could not enable the base service'

printf '# local-ci-change\n' >> /etc/sudoers.d/pkgsync
cp -a /etc/sudoers.d/pkgsync "$WORK_DIR/sudoers.before"
mkdir -p /var/home/pkgsync
printf 'preserve-me\n' > /var/home/pkgsync/sentinel
chown -R pkgsync:pkgsync /var/home/pkgsync
echo 'pkgsync:CustomPass123!' | chpasswd
SHADOW_BEFORE=$(getent shadow pkgsync)

apt-get install -y "$NEW_DEB"
[ "$(dpkg-query -W -f='${Version}' pkgsync)" = "$NEW_VERSION" ] || fail 'Upgraded package version mismatch'
cmp -s /etc/sudoers.d/pkgsync /usr/share/pkgsync/sudoers.d/pkgsync || fail 'New sudoers template was not installed'
cmp -s /etc/sudoers.d/pkgsync.dpkg-bak "$WORK_DIR/sudoers.before" || fail 'Modified sudoers was not preserved as dpkg-bak'
[ -f /var/home/pkgsync/sentinel ] || fail 'Home sentinel was lost during upgrade'
[ "$(getent shadow pkgsync)" = "$SHADOW_BEFORE" ] || fail 'Password entry changed during upgrade'
systemctl is-enabled --quiet getty@tty12.service || fail 'Enabled service state was not preserved'
[ ! -e /var/lib/pkgsync-upgrade ] || fail 'Sensitive upgrade backup was not cleaned'

systemctl disable getty@tty12.service >/dev/null 2>&1 || true
dpkg -i "$NEW_DEB"
if systemctl is-enabled --quiet getty@tty12.service; then
    fail 'Reinstall re-enabled a disabled service'
fi
[ -f /var/home/pkgsync/sentinel ] || fail 'Home sentinel was lost during reinstall'
[ "$(getent shadow pkgsync)" = "$SHADOW_BEFORE" ] || fail 'Password entry changed during reinstall'

printf 'remove-preserve\n' > /var/home/pkgsync/remove-sentinel
chown pkgsync:pkgsync /var/home/pkgsync/remove-sentinel
apt-get remove -y pkgsync
[ -f /var/home/pkgsync/remove-sentinel ] || fail 'Remove deleted user data'
getent passwd pkgsync >/dev/null || fail 'Remove deleted the user'
[ -f /etc/sudoers.d/pkgsync ] || fail 'Remove deleted the generated sudoers file'
if systemctl is-enabled --quiet getty@tty12.service; then
    fail 'Remove did not disable the service'
fi

apt-get purge -y pkgsync
if getent passwd pkgsync >/dev/null; then
    fail 'Purge did not remove the user'
fi
[ ! -e /var/home/pkgsync ] || fail 'Purge did not remove the home directory'
[ ! -e /etc/sudoers.d/pkgsync ] || fail 'Purge did not remove sudoers'
[ ! -e /etc/sudoers.d/pkgsync.dpkg-bak ] || fail 'Purge did not remove the sudoers backup'
[ ! -e /var/lib/pkgsync-upgrade ] || fail 'Purge did not remove the upgrade backup'

printf 'PACKAGE_UPGRADE_TEST_OK\n'
