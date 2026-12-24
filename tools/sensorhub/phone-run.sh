#!/bin/sh
# Phone side of test-sensorhub.sh; runs as root via sudo.
set -u
L=/var/log/lhd
if mountpoint -q /efs 2>/dev/null; then
	echo "/efs is mounted: refusing to run the sensor hub driver" >&2
	exit 1
fi
rm -rf /opt/lhd-root && cp -r /home/user/lhd-root /opt/lhd-root
chmod 755 /opt/lhd-root/bin/*
mkdir -p $L /var/lib/lhd
rm -f $L/*

uname -r > $L/kernel.txt
dmesg -w > $L/dmesg.txt 2>&1 &
DMESG=$!

echo "-- loading broadcom-sensorhub"
modprobe broadcom-sensorhub 2>&1 | tee $L/modprobe.txt
sleep 3
ls -la /dev/bbd* /dev/ttyBCM /sys/class/sec/sensorhub/mcu_power \
	/sys/class/sec/gps/GPS_PWR_EN/value > $L/nodes.txt 2>&1
cat $L/nodes.txt

if [ -c /dev/bbd_control ]; then
	printf 'SSI:DEBUG=1\000' > /dev/bbd_control
	printf 'PZC:DEBUG=1\000' > /dev/bbd_control
fi

echo "-- starting lhd for $SECS s"
# timeout/env are glibc programs: set the bionic library path only for lhd.
timeout "$SECS" env -i PATH=/usr/bin \
	LD_LIBRARY_PATH=/opt/lhd-root/lib64 \
	LD_PRELOAD=/opt/lhd-root/lib64/lhd_shim.so \
	/opt/lhd-root/bin/linker64 /opt/lhd-root/bin/lhd \
	/opt/lhd-root/etc/lhd-linux.conf > $L/lhd-stdout.txt 2>&1
echo "lhd exit: $?" | tee $L/lhd-exit.txt

[ -c /dev/bbd_control ] && printf 'SSI:DEBUG=0\000' > /dev/bbd_control
sleep 1
kill $DMESG 2>/dev/null
ls /sys/bus/iio/devices/ > $L/iio.txt 2>&1
for d in /sys/bus/iio/devices/*; do
	[ -e "$d/name" ] && echo "$d: $(cat $d/name)"
done >> $L/iio.txt
grep -E "ESW:|Patch Done|MCU sensor init done|Sensors of MCU are ready|sensor\([0-9]+\) :" $L/dmesg.txt | tail -20
chown -R user:user $L
