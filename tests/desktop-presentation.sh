#!/bin/bash
# 在一次性桌面容器内运行，不连接或修改正在运行的桌面实例：
# docker run --rm --network none --entrypoint bash -v "$PWD:/workspace:ro" goldcage-desktop:latest /workspace/tests/desktop-presentation.sh
set -euo pipefail

ROOT=/workspace
INIT="$ROOT/desktop/root/custom-cont-init.d/40-desktop"
CLEAN=/usr/share/backgrounds/desktop/wallpaper.jpg
LEGACY=/usr/local/share/notice/wallpaper.jpg

if [ "${1:-}" = --wallpaper ]; then
  # 不启动图形会话，验证 box-wallpaper 的 screen 回退路径；配置读写使用真实 XFCE 服务。
  unset DISPLAY
  base=/backdrop/screen0/monitorscreen
  custom=/tmp/user-wallpaper.jpg
  cp "$CLEAN" "$custom"
  for w in 0 1 2 3; do
    xfconf-query -c xfce4-desktop -p "$base/workspace$w/last-image" -n -t string -s "$LEGACY"
  done
  xfconf-query -c xfce4-desktop -p "$base/workspace1/last-image" -s "$custom"
  bash "$ROOT/desktop/root/usr/local/bin/box-wallpaper" "$CLEAN"
  for w in 0 2 3; do
    test "$(xfconf-query -c xfce4-desktop -p "$base/workspace$w/last-image")" = "$CLEAN"
    test "$(xfconf-query -c xfce4-desktop -p "$base/workspace$w/image-style")" = 5
  done
  test "$(xfconf-query -c xfce4-desktop -p "$base/workspace1/last-image")" = "$custom"
  echo 'PASS: old wallpaper replaced across workspaces; custom wallpaper preserved'
  exit 0
fi

# 执行 Dockerfile 中实际的网页组装命令，使用镜像内真实的 Selkies 客户端。
mkdir -p /usr/local/share/desktop
cp "$ROOT/desktop/root/usr/local/share/desktop/dpr-snippet.html" /usr/local/share/desktop/
rm -rf /usr/share/selkies/web-fixed
sed -n '/^# 固定网页客户端/,$p' "$ROOT/desktop/Dockerfile" | tail -n +2 | sed '1s/^RUN //' > /tmp/assemble-web.sh
test -s /tmp/assemble-web.sh
bash /tmp/assemble-web.sh
! grep -q gc-notice /usr/share/selkies/web-fixed/index.html

mkdir -p /config/Desktop /config/.local/share/applications /run/s6/container_environment
for f in /config/Desktop/免费开源·禁止商用.txt \
  /config/Desktop/关于本桌面·免费开源.txt \
  /config/Desktop/about-this-desktop.desktop \
  /config/.local/share/applications/about-this-desktop.desktop \
  /etc/profile.d/zz-notice.sh; do
  printf 'legacy promotion\n' > "$f"
done
printf 'legacy promotion\n' > /etc/motd
printf 'user content\n' > /config/Desktop/notes.txt

GDK_SCALE=1 bash "$INIT"
test ! -e /config/Desktop/免费开源·禁止商用.txt
test ! -e /config/Desktop/关于本桌面·免费开源.txt
test ! -e /config/Desktop/about-this-desktop.desktop
test ! -e /config/.local/share/applications/about-this-desktop.desktop
test ! -e /etc/profile.d/zz-notice.sh
test ! -s /etc/motd
test "$(cat /config/Desktop/notes.txt)" = 'user content'
test "$(cat /run/s6/container_environment/SELKIES_WEB_ROOT)" = /usr/share/selkies/web-fixed
grep -Fq '/*dpr*/1/*/dpr*/' /usr/share/selkies/web-fixed/index.html
grep -Fxq "Exec=/usr/local/bin/box-wallpaper $CLEAN" /config/.config/autostart/desktop-wallpaper.desktop
for f in manifest.json favicon.ico icon.png icon-512.png; do
  if [ -f "/usr/share/selkies/web/$f" ]; then
    cmp "/usr/share/selkies/web/$f" "/usr/share/selkies/web-fixed/$f"
  fi
done
GDK_SCALE=2 bash "$INIT"
grep -Fq '/*dpr*/2/*/dpr*/' /usr/share/selkies/web-fixed/index.html
GDK_SCALE=invalid bash "$INIT"
grep -Fq '/*dpr*/2/*/dpr*/' /usr/share/selkies/web-fixed/index.html
echo 'PASS: legacy notices removed, user files preserved, web scale and assets configured'

# 通过真实 D-Bus 和 XFCE 配置服务检查壁纸迁移。
dbus-run-session -- bash "$0" --wallpaper
