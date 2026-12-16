#!/usr/bin/env bash
# Build one drafted AUR PKGBUILD inside an archlinux container (running as root),
# as a real non-root builder user, and verify the /usr/bin entry point lands
# in the produced .pkg.tar.zst.
#
# Usage: build-one.sh <pkgname>
# Writes results/<pkgname>/{build.log,qlp.txt,result.txt,<pkg>.pkg.tar.zst}
set -uo pipefail

pkg="$1"
repo_root="$(cd "$(dirname "$0")" && pwd)"
resdir="$repo_root/results/$pkg"
mkdir -p "$resdir"
exec > >(tee -a "$resdir/build.log") 2>&1

entrypoint_for() {
  case "$1" in
    phantomdep-pr-gate)   echo phantomdep ;;
    stranger-suite)       echo fresh-eyes ;;
    living-contract-diff) echo lcdiff ;;
    *)                    echo "$1" ;;
  esac
}
entry="$(entrypoint_for "$pkg")"
echo "=== build-one: $pkg (expecting /usr/bin/$entry) ==="
date -u

fail() {
  echo "RESULT $pkg FAIL: $*"
  echo "FAIL: $*" > "$resdir/result.txt"
  exit 1
}

# --- pacman setup -----------------------------------------------------------
# Tweaks proven necessary in the laptop chroot test (BUILDTEST_LOG.md):
# pacman's download sandbox cannot operate in every container/namespace, and
# CheckSpace cannot map mount points reliably there. This is a throwaway CI
# container, so disabling both is safe.
sed -i 's/^CheckSpace/#CheckSpace/' /etc/pacman.conf
sed -i 's/^DownloadUser/#DownloadUser/' /etc/pacman.conf
sed -i 's/^#DisableSandboxFilesystem/DisableSandboxFilesystem/' /etc/pacman.conf
sed -i 's/^#DisableSandboxSyscalls/DisableSandboxSyscalls/' /etc/pacman.conf

pacman -Syu --noconfirm --needed base-devel sudo git python \
  || fail "pacman -Syu / base setup failed"

# --- builder user ------------------------------------------------------------
id builder >/dev/null 2>&1 || useradd -m builder || fail "useradd builder"
echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder
chmod 440 /etc/sudoers.d/builder

work="/tmp/build-$pkg"
rm -rf "$work"
mkdir -p "$work"
cp -a "$repo_root/pkgs/$pkg" "$work/pkg"
chown -R builder:builder "$work"

# --- tonight's AUR-only dependency -------------------------------------------
if [ "$pkg" = "tonight" ]; then
  echo "--- tonight: building dependency python-astroplan from AUR first ---"
  sudo -u builder git clone --depth 1 https://aur.archlinux.org/python-astroplan.git "$work/python-astroplan" \
    || fail "python-astroplan: git clone failed (dependency, not our draft)"
  ( cd "$work/python-astroplan" && sudo -u builder makepkg -s --noconfirm ) \
    || fail "python-astroplan: makepkg failed (dependency, not our draft)"
  pacman -U --noconfirm "$work"/python-astroplan/*.pkg.tar.zst \
    || fail "python-astroplan: pacman -U failed (dependency, not our draft)"
  echo "--- python-astroplan installed; building tonight ---"
fi

# --- build -------------------------------------------------------------------
cd "$work/pkg" || fail "cd build dir"
sudo -u builder makepkg -s --noconfirm || fail "makepkg failed"

pkgfile="$(ls ./*.pkg.tar.zst 2>/dev/null | head -n1)"
[ -n "$pkgfile" ] || fail "makepkg produced no .pkg.tar.zst"
cp "$pkgfile" "$resdir/"

echo "--- pacman -Qlp $pkgfile ---"
pacman -Qlp "$pkgfile" | tee "$resdir/qlp.txt"

if grep -q "usr/bin/$entry\$" "$resdir/qlp.txt"; then
  echo "RESULT $pkg PASS (entry point /usr/bin/$entry present)"
  echo "PASS" > "$resdir/result.txt"
else
  fail "entry point /usr/bin/$entry missing from built package"
fi
