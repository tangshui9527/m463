#!/bin/bash
# 最终版 rootfs 补丁：busybox + 画屏页 + WiFi 拉起 + 有线网兜底 DHCP
# 用法: 在 go 机上  sudo bash patch-rootfs-final.sh /tmp/linuxroot.img
# 依赖镜像里的修改全部固化进本脚本（/tmp 清空也能重建）
set -euo pipefail
IMG=${1:?用法: patch-rootfs-final.sh <img>}
MNT=/mnt/rootfs_fix
mount -o loop,rw "$IMG" "$MNT"

echo "== 1. busybox(init 死链修复)"
cp /home/tang/busybox-arm "$MNT/bin/busybox" 2>/dev/null || {
  echo "缺少 /home/tang/busybox-arm，先: scp debian/build/initramfs/bin/busybox tang@go:/home/tang/busybox-arm"; exit 1; }
chmod 755 "$MNT/bin/busybox"

echo "== 2. 屏幕步骤页"
cp /home/tang/pages/*.raw "$MNT/etc/" 2>/dev/null || echo "!! 页面缺失(可后续补)，跳过"

echo "== 3. rcS: 开机画 DEBIAN BOOTING 页"
grep -q debian_boot "$MNT/etc/init.d/rcS" || sed -i '2a [ -e /etc/debian_boot.raw ] && dd if=/etc/debian_boot.raw of=/dev/fb0 bs=4096 2>/dev/null' "$MNT/etc/init.d/rcS"

echo "== 4. rcS: 有线网兜底(eth0/usb0 自动 DHCP)"
grep -q wired_fallback "$MNT/etc/init.d/rcS" || cat >> "$MNT/etc/init.d/rcS" << 'EOS'

# wired_fallback: 有线网卡(OTG+HUB)自动 DHCP——忽略 wlan(由 wifi-up 负责)
( sleep 8
  for N in /sys/class/net/*; do
    IF=${N##*/}
    case "$IF" in lo|wlan0|wlan1|sit0) continue;; esac
    [ -e "/sys/class/net/$IF" ] || continue
    ip link set "$IF" up 2>/dev/null
    udhcpc -i "$IF" -n -q -t 4 -s /usr/local/lib/udhcpc.script 2>/dev/null && break
  done ) &
EOS

echo "== 5. 校验关键点"
ls -l "$MNT/bin/busybox" | awk '{print "busybox:",$5}'
ls "$MNT/sbin/init" -l | awk '{print "init ->",$NF}'
grep -c wired_fallback "$MNT/etc/init.d/rcS"
umount "$MNT"
echo "补丁完成: $IMG"
