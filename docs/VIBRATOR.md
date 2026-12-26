# Vibrator (MAX77705 haptic, LRA)

> 🇧🇷 [Português](pt-BR/VIBRATOR.md)

Status: kernel and DT support written 2026-12-24; confirmed working on a real S21 on 2026-12-26 with `tools/haptics/test-vibrator.sh` (tested by selekt.wrx).

## Hardware (from the stock o1s DT, r22)

- The motor is a linear resonant actuator ("LINEAR_1040"), driven by the
  MAX77705 PMIC (I2C 0x66 on hsi2c_2).
- Exynos PWM timer at 0x106f0000, channel 0 (TOUT0 on gpg0-0, function 2,
  pull-down), feeds the MAX77705 PWM input. The stock timers run from OSCCLK
  (26 MHz).
- The MAX77705 divides the PWM by 128. The stock base frequency is 159.5 Hz
  (haptic,frequency[0] = 1595), so the PWM runs at 20.4 kHz (period 48981 ns).
- Motor boost enable: gpm18-0, driven high (stock motor-boost-en).
- Stock duty limits: normal 74%, overdrive 95%, 60% above 55 °C. 50% duty
  means no drive.

## Port

- `kernel/config/o1s-haptics.fragment`: CONFIG_PWM=y, CONFIG_PWM_SAMSUNG=y,
  CONFIG_INPUT_MAX77693_HAPTIC=m. It is listed in tools/build.sh.
- DTS:
  - `vib_pwm` (samsung,s3c6400-pwm, clock = clk_osc as "timers")
  - `vib_pwm_pins`
  - `vib_boost` (fixed regulator on gpm18-0)
  - `haptic` child under pmic@66 (maxim,max77705-haptic)
- Driver change in `drivers/input/misc/max77693-haptic.c`: an optional
  `maxim,max-duty-percent` (50..100) caps the output duty. Upstream drives up
  to 100% at full magnitude, which is about twice the stock normal drive. The
  o1s DT sets 74, the stock normal ratio.
- User space: feedbackd's stock udev rules already tag `max77693-haptic` as a
  vibra device, so Phosh and Denial haptics should work without extra rules.

## Testing

1. Flash the rebuilt tethered recovery (Brokkr, AP only) and boot Linux. The
   PWM core is built into the kernel, so a module-only update is not enough.
2. Run `tools/haptics/test-vibrator.sh` from the laptop. It prints the driver
   state, plays three buzzes at 40/70/100%, then a feedbackd event.

## If it doesn't buzz

- `dmesg | grep -iE "pwm|PWM QCH"`: the PWM timer's clock is the CMU_PERIC0
  Q-channel `PERIC0_TOP1_QCH_PWM` (0x10400000 + 0x3044). Mainline has no
  CMU_PERIC0 driver, so `o1s_pwm_qch_init` in `exynos-s2mpu.c` does what
  Samsung's CAL does: if the Q-channel is in manual mode (bit 0 clear) it sets
  CLOCK_REQ (bit 1) before the PWM driver probes. The boot log line
  `o1s: PWM QCH <before> -> <after>` shows the register. If the PWM probe still
  hangs or the phone reboots there, remove the `vib_pwm` node (status =
  "disabled") and report that line.
- Weak buzz: the frequency may be off. Try other stock frequencies (the
  `haptic,frequency` table is in 0.1 Hz: 159.5, 120, 150, 200, 180, 200, 200 Hz).
  Period in ns = 78125000 / value.
- No device at all: check that `max77693-haptic.ko` loaded, and that the
  `haptic` node is under pmic@66.
