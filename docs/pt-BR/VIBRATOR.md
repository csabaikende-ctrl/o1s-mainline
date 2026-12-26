# Vibração (háptico MAX77705, LRA)

> 🇺🇸 [English](../VIBRATOR.md)

Status: suporte no kernel e na DT escrito em 2026-12-24; confirmado funcionando num S21 de verdade em 26/12/2026 com `tools/haptics/test-vibrator.sh` (testado por selekt.wrx).

## Hardware (da DT original do o1s, r22)

- O motor é um atuador linear ressonante ("LINEAR_1040"), acionado pelo PMIC
  MAX77705 (I2C 0x66 no hsi2c_2).
- O timer PWM do Exynos em 0x106f0000, canal 0 (TOUT0 no gpg0-0, função 2,
  pull-down), alimenta a entrada PWM do MAX77705. Os timers originais rodam
  com o OSCCLK (26 MHz).
- O MAX77705 divide o PWM por 128. A frequência base original é 159,5 Hz
  (haptic,frequency[0] = 1595), então o PWM roda a 20,4 kHz (período de
  48981 ns).
- Habilitação do boost do motor: gpm18-0, em nível alto (motor-boost-en
  original).
- Limites de duty originais: normal 74%, overdrive 95%, 60% acima de 55 °C.
  Duty de 50% significa motor parado.

## Porte

- `kernel/config/o1s-haptics.fragment`: CONFIG_PWM=y, CONFIG_PWM_SAMSUNG=y,
  CONFIG_INPUT_MAX77693_HAPTIC=m. Ele está listado no tools/build.sh.
- DTS:
  - `vib_pwm` (samsung,s3c6400-pwm, clock = clk_osc como "timers")
  - `vib_pwm_pins`
  - `vib_boost` (regulador fixo no gpm18-0)
  - nó filho `haptic` sob pmic@66 (maxim,max77705-haptic)
- Mudança no driver `drivers/input/misc/max77693-haptic.c`: um
  `maxim,max-duty-percent` opcional (50..100) limita o duty de saída. O driver
  original vai até 100% na intensidade máxima, cerca do dobro do acionamento
  normal original. A DT do o1s usa 74, a proporção normal original.
- Espaço do usuário: as regras udev originais do feedbackd já marcam o
  `max77693-haptic` como dispositivo de vibração, então o háptico do Phosh e do
  Denial deve funcionar sem regras extras.

## Testando

1. Grave o recovery tethered recompilado (Brokkr, só AP) e inicie o Linux. O
   núcleo do PWM está embutido no kernel, então atualizar só os módulos não
   basta.
2. Rode `tools/haptics/test-vibrator.sh` no notebook. Ele mostra o estado do
   driver, faz três vibrações a 40/70/100% e depois um evento do feedbackd.

## Se não vibrar

- `dmesg | grep -iE "pwm|PWM QCH"`: o clock do timer PWM é o Q-channel
  `PERIC0_TOP1_QCH_PWM` do CMU_PERIC0 (0x10400000 + 0x3044). O mainline não
  tem driver do CMU_PERIC0, então o `o1s_pwm_qch_init` no `exynos-s2mpu.c` faz
  o que o CAL da Samsung faz: se o Q-channel estiver em modo manual (bit 0
  zerado), ele liga o CLOCK_REQ (bit 1) antes de o driver do PWM iniciar. A
  linha `o1s: PWM QCH <antes> -> <depois>` no log de boot mostra o
  registrador. Se a inicialização do PWM ainda travar ou o aparelho reiniciar
  ali, desative o nó `vib_pwm` (status = "disabled") e mande essa linha.
- Vibração fraca: a frequência pode estar errada. Tente outras frequências
  originais (a tabela `haptic,frequency` está em 0,1 Hz: 159,5, 120, 150, 200,
  180, 200, 200 Hz). Período em ns = 78125000 / valor.
- Nenhum dispositivo: confira se o `max77693-haptic.ko` carregou e se o nó
  `haptic` está sob pmic@66.
