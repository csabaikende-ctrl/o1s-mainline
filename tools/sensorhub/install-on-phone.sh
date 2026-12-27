#!/bin/sh
# Phone side of install-sensorhub.sh; runs as root via sudo.
set -u
S=/home/user/sensorhub-install
# Out-of-tree: keep it under updates/, which a kernel module sync
# (tools/sync-overlay-modules.sh) leaves alone, unlike kernel/.
K=/lib/modules/$(uname -r)/updates/sensorhub
OLDK=/lib/modules/$(uname -r)/kernel/drivers/sensorhub/brcm
if mountpoint -q /efs 2>/dev/null; then
	echo "/efs is mounted: refusing to install" >&2
	exit 1
fi
systemctl stop o1s-sensorhub.service 2>/dev/null
pkill -x linker64 2>/dev/null
sleep 1
# Never unload broadcom_sensorhub: its remove path hangs the kernel.
NEED_REBOOT=0
lsmod | grep -q '^broadcom_sensorhub' && ! cmp -s $S/broadcom-sensorhub.ko $K/broadcom-sensorhub.ko && NEED_REBOOT=1
mkdir -p $K && install -m 644 $S/broadcom-sensorhub.ko $K/ && rm -rf $OLDK && depmod -a
rm -rf /opt/lhd-root && cp -r $S/lhd-root /opt/lhd-root && chmod 755 /opt/lhd-root/bin/*
install -m 755 $S/o1s-sensorhub-prepare $S/o1s-sensorhub-enable /usr/local/bin/
install -m 644 $S/o1s-sensorhub.service /etc/systemd/system/
mkdir -p /var/log/lhd
install -m 644 $S/81-o1s-accel.rules /etc/udev/rules.d/
udevadm control --reload
systemctl daemon-reload
systemctl unmask o1s-sensorhub.service >/dev/null 2>&1
systemctl enable o1s-sensorhub.service >/dev/null 2>&1
# Flush to the tethered disk before touching the hub, so a hang cannot
# leave empty files behind.
sync
if [ $NEED_REBOOT = 1 ]; then
	echo "installed; a sensor hub driver is already loaded: reboot to start the new one"
	exit 0
fi
START=$(date +%s)
systemctl restart o1s-sensorhub.service
echo "waiting for the hub..."
for i in $(seq 1 30); do
	journalctl -k --since "@$START" -o cat | grep -q "Sensors of MCU are ready" && break
	sleep 1
done
journalctl -k --since "@$START" -o cat | grep -E "ESW:|Sensors of MCU are ready" | tail -3
udevadm trigger -s iio
systemctl restart iio-sensor-proxy.service
sleep 2
for d in /sys/bus/iio/devices/iio:device*; do
	if [ "$(cat $d/name)" = accelerometer_sensor ]; then
		echo "accel raw x y z: $(cat $d/in_accel_x_raw) $(cat $d/in_accel_y_raw) $(cat $d/in_accel_z_raw)"
	fi
done
systemctl is-active o1s-sensorhub.service iio-sensor-proxy.service
