#!/bin/bash
# Read-only charging status from the phone (no PIN needed).
ssh -i ~/.ssh/o1s_phone user@10.21.0.2 '
for p in max77705-charger max170xx_battery; do
  d=/sys/class/power_supply/$p; echo "== $p"
  for f in status online charge_type health capacity voltage_now current_now current_avg input_current_limit constant_charge_current constant_charge_voltage temp; do
    [ -r $d/$f ] && printf "  %-24s %s\n" $f "$(cat $d/$f 2>/dev/null)"
  done
done
journalctl -b -o cat --no-pager 2>/dev/null | grep "o1s-charge-limits:" | tail -3'
