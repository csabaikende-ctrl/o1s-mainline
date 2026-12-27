# Digital no S21 (o1s): notas

> 🇺🇸 [English](../FINGERPRINT-NOTES.md)

Status: só pesquisa, muito provavelmente bloqueada (veja abaixo). Os módulos
qbt2000 e tzdev compilam (`tools/fingerprint/build-fp-modules.sh`) e o nó do
sensor está na DT atrás de `O1S_FINGERPRINT=1`; nada é instalado nem carregado.
Estas notas comparam o S21 com o plano de digital do r8q (Galaxy S20 FE) em
omamobile/omamobile (`device/r8q/FINGERPRINT-PLAN.md`).

## Bloqueio conhecido (leia primeiro)

O projeto t2s (Galaxy S21+, mesmo Exynos 2100 e TEEGRIS) já foi mais longe que
este porte: veja a seção 3.14 do `docs/UPSTREAM.md`.

- O tzdev carrega, o handshake com o EL3 termina, o `/dev/tzdev` aparece, e os
  TAs que ficam dentro do EL3 podem ser abertos e chamados.
- Os TAs carregados de arquivo (FINGER, GATEKEEPER e os TAs de driver) sempre
  falham com `TEEC_ERROR_SECURITY` na checagem ACSD do EL3
  (`verify_ta_image`). Todas as formas de enviar o `startup.tzar` original
  deram panic no userboot do EL3.
- O driver qbt2000 inicia e liga o LDO24, mas o SPI2/USI2 é protegido pelo
  TZASC: escrever o `SW_CONF` dele travou o barramento em todas as
  configurações de clock. Nenhum evento de dedo chegou.

A checagem fica no firmware EL3, que é o mesmo no S21, então espere o mesmo
resultado aqui. Os portes do tzdev e do qbt2000 abaixo ficam só como pesquisa.
Nunca escreva o registrador `SW_CONF` do USI2 pelo Linux.

## O hardware e a pilha original do S21

- Sensor: Qualcomm 3D Sonic (ultrassônico), `compatible = "qcom,qbt2000"` na
  árvore de dispositivos original (`o1s_eur_openx_w01_r16.dts`, nó `qbt2000`),
  com as linhas `qcom,ipc-gpio` e `qcom,wuhb-gpio` (despertar/detecção do
  dedo).
- Driver original do kernel: `drivers/fingerprint/qbt2000_common.c` /
  `qbt2000_spidev.c`. Como o driver Goodix do r8q, ele só cuida de energia,
  reset, interrupções de detecção do dedo e clocks; os dados da imagem passam
  pelo mundo seguro.
- Mundo seguro: TEEGRIS da Samsung (Exynos), acessado pelo driver `tzdev` da
  Samsung (`drivers/misc/tzdev`, `/dev/tzdev`). Não é o QSEE da Qualcomm.

## O que os arquivos do S21 mostram (de proprietary_vendor_samsung_o1s)

- `vendor/lib64/libbauthserver.so` exporta a mesma API C simples do r8q:
  `ss_fingerprint_open`, `_close`, `_pre_enroll`, `_enroll`, `_post_enroll`,
  `_authenticate`, `_enumerate`, `_remove`, `_cancel`, `_request`,
  `_get_auth_id`, `_set_active_group`.
- Ela precisa de `libbauthtzcommon.so`, `libteecl.so` (o cliente TEEGRIS da
  Samsung), `libbinder`, `libutils`, `libcutils`, `liblog`, `libcrypto` e das
  quatro bibliotecas de teste de sensor (egis, goodix, qfp, synaptics). Todas
  estão no repositório vendor ou na imagem system da ROM.
- `libbauthtzcommon.so` conversa com o app confiável por chamadas padrão
  GlobalPlatform (`TEEC_InitializeContext`, `TEEC_OpenSession`,
  `TEEC_InvokeCommand`, memória compartilhada), além das
  `TEECS_SetCluster`/`TEECS_OpenSession` da Samsung.
- O app confiável da digital é
  `vendor/tee/00000000-0000-0000-0000-46494e474502` ("FINGE" em hex); os apps
  de driver do TEEGRIS ficam em `vendor/tee/driver/`.

## Lado do kernel do TEEGRIS (`tzdev`, kernel Lineage original)

- Tamanho: 40 arquivos C, cerca de 285 KB (`drivers/misc/tzdev`).
  Independente: chamadas SMC para o mundo seguro, um dispositivo de caractere,
  memória compartilhada e sockets "entre mundos". Compilado como módulo no
  original (`CONFIG_TZDEV=m`).
- Opções originais: `TEEGRIS_VERSION=4`, `TZDEV_SK_MULTICORE`, `TZLOG`,
  `TZ_BOOT_LOG`, `TZIRS`, `TZDEV_IWI_EVENT=900`, `TZDEV_IWI_PANIC=901`,
  `TZDEV_SWD_PANIC_IS_CRITICAL=y`, `ION_FD2PHYS=y`.
- Problemas no mainline: o ION não existe mais. O `ION_FD2PHYS` é uma parte
  opcional (dma-buf para endereço físico); verifique se o caminho da digital
  precisa dele antes de portá-lo para dma-heaps.
- Árvore de dispositivos: um nó, do `exynos2100.dts`:
  `teegris { compatible = "samsung,teegris"; interrupts = <0 0x364 4>, <0 0x365 4>; };`
  (SPI 868 = evento, SPI 869 = panic do mundo seguro). Nossa DTS já reserva a
  memória de log do TEEGRIS (`log_teegris@f4b00000`).
- Segurança: com `TZDEV_SWD_PANIC_IS_CRITICAL`, um panic do mundo seguro
  derruba o aparelho inteiro. O driver do kernel em si nunca toca no efs nem
  no RPMB; o armazenamento seguro passa por daemons do espaço do usuário, que
  no original escrevem no efs e persistem. Eles precisam apontar para cópias
  no userdata antes de qualquer teste.
- Drivers de sensor no original: `SENSORS_QBT2000=m` e
  `SENSORS_FINGERPRINT_LSI=y`.

## O que vale do plano do r8q

- Nenhum driver nativo do libfprint: captura, comparação e chaves dos modelos
  ficam num app confiável assinado; o protocolo não é público. Mesma conclusão
  aqui.
- A ideia da ponte: a `libbauthserver.so` da Samsung exporta pontos de entrada
  C simples (`ss_fingerprint_open`, `_enroll`, `_authenticate`, `_enumerate`,
  `_remove`, `_cancel`). Um pequeno programa bionic pode chamá-los diretamente
  e conversar com o fprintd, pulando servicemanager, Gatekeeper e Keymaster. Já
  rodamos um daemon bionic original assim para o sensor hub
  (`tools/sensorhub`: `linker64` + shim de `LD_PRELOAD`), então o mesmo padrão
  serve.
- Mantenha os pedidos de armazenamento seguro em cópias no userdata; nunca
  deixe que cheguem ao efs.

## O que não vale

- O trabalho de kernel deles é QSEECOM (`/dev/qseecom` sobre `qcom_scm`). O
  S21 precisa do `tzdev` para o TEEGRIS, além das partes do TEEGRIS no espaço
  do usuário (carregador de apps confiáveis e daemons de armazenamento) da
  partição vendor. Portar o `tzdev` para o 7.4 era a maior incógnita.
- Nada de trabalho de sensor óptico: nem ponto HBM no painel nem máscara branca
  para um sensor ultrassônico. Eventos de toque de "dedo no sensor" ainda podem
  importar.

## Primeiros passos (quando for retomado)

1. Feito: arquivos e exports listados acima. Próximo (precisa do aparelho,
   `adb pull` só de leitura do /vendor): `libteecl.so`, os daemons do TEEGRIS e
   seus arquivos .rc de init, para ver quais ioctls e caminhos de
   armazenamento eles usam. Eles não estão no proprietary_vendor_samsung_o1s.
2. Verificar o que o `tzdev` precisa do kernel (interface SMC, regiões de
   memória) e se o app confiável carrega sem o init do Android.
3. Só então portar o controle de energia/IRQ do `qbt2000` e escrever a ponte.

## Progresso (2026-12-24)

- `linux/drivers/fingerprint/`: driver `qbt2000` original mais a classe
  `fingerprint_sysfs` da Samsung, atualizados para o 7.4 (class_create,
  mudanças nas APIs de timer e GPIO, remove sem retorno). Compila como dois
  módulos, fora da config do kernel:
  `make ARCH=arm64 LLVM=1 M=drivers/fingerprint modules`. Não é instalado nem
  carregado em lugar nenhum; os scripts de imagem não pegam esses módulos.
  O driver só cuida de energia, pinos e das interrupções de detecção de dedo /
  IPC; os dados do sensor passam pelo TEEGRIS.
- `tools/fingerprint/pull-stock-tee.sh`: cópia só de leitura da `libteecl.so`,
  dos daemons de TEE/biometria e seus scripts de init da Lineage original, além
  do nó `qbt2000` da árvore de dispositivos ao vivo (bancos de GPIO reais e a
  alimentação `VDD_BTP_1P8`; a DTS original só tem phandles não resolvidos).
  Sem debugfs, sem efs, sem dispositivos de bloco.
- Feito (27/12/2026): o nó `qbt2000` na DTS, a partir do nó ao vivo (veja
  "No repositório" abaixo). Ainda falta antes de um primeiro teste: o cliente
  TEE do espaço do usuário. O porte do `tzdev` e o nó do TEEGRIS estão
  prontos (abaixo).

## Porte do tzdev (driver de kernel do TEEGRIS), 2026-12-24

`linux/drivers/misc/tzdev/` tem o tzdev da Samsung, copiado do kernel Lineage
original e compilado fora da árvore:

    make ARCH=arm64 LLVM=1 M=drivers/misc/tzdev modules

O arquivo `Kbuild` de lá fixa as opções nos valores originais do
exynos2100/o1s (TEEGRIS 4, evento/panic IWI 900/901, SK multicore, TZLOG com 8
páginas, TZIRS, log de boot, panic do mundo seguro é crítico). O ION_FD2PHYS
ficou de fora porque o ION não existe mais no mainline. O tzdev não está no
Makefile nem no Kconfig de drivers/misc, e nenhum script de imagem o instala.

Mudanças para o 7.4:
- `crypto/sha.h` -> `crypto/sha2.h`; `class_create()` recebe um argumento.
- Nova assinatura do `get_user_pages_remote()`; `KSTAT_QUERY_FLAGS` ->
  `AT_STATX_SYNC_AS_STAT`.
- `get/put_online_cpus()` -> `cpus_read_lock/unlock()`.
- `struct timespec` + `getnstimeofday()` -> `timespec64` +
  `ktime_get_real_ts64()`.
- Escritas em `vma->vm_flags` -> `vm_flags_set()/vm_flags_clear()`.
- freezer_count()/freezer_do_not_count() foram removidos do mainline: a espera
  usa `TASK_UNINTERRUPTIBLE | TASK_FREEZABLE` no lugar.
- Import do namespace VFS do Android GKI removido (não existe no mainline).
- Símbolos não exportados substituídos: `irq_to_desc()` ->
  `irq_get_irq_data()`, `sched_setscheduler()` -> `sched_set_fifo()`
  (prioridade de tempo real média em vez da máxima), `get_mm_exe_file()` ->
  helper local que pega o `mm->exe_file` com a trava de leitura do mmap.

Resultado: o tzdev.ko compila (83 KB) só com avisos de protótipo faltando e
dois avisos antigos do código original. Ele NÃO foi carregado no hardware.

Antes de carregá-lo no aparelho:
- Feito: a DTS tem o nó `samsung,teegris` com as interrupções SPI 868 e 869
  (`<0 0x364 4>, <0 0x365 4>`).
- Com SWD_PANIC_IS_CRITICAL, um panic do mundo seguro dá panic no kernel,
  então o primeiro carregamento deve ser num boot tethered, onde reiniciar não
  faz mal.
- O lado do espaço do usuário (libteecl.so, tzdaemon e companhia) ainda
  precisa vir do tools/fingerprint/pull-stock-tee.sh.

## No repositório (27/12/2026)

O trabalho de 24/12/2026 acima existia só numa árvore `linux/` local. O que o
repositório traz agora:

- `kernel/drivers/fingerprint/qbt2000-o1s.c`: um único módulo, portado do
  `qbt2000_common.c` da Samsung para as APIs atuais (descritores de GPIO,
  devm, `sysfs_emit`, classe const). Mesmos `/dev/qbt2000_fd`,
  `/dev/qbt2000_ipc`, números de ioctl e atributos em
  `/sys/class/fingerprint/fingerprint` que o original, então o HAL original
  poderia usá-lo. Diferenças do original:
  - sem nó spidev: nos aparelhos de varejo o mundo seguro é dono do
    barramento SPI.
  - sem estados de pino do SPI: os builds de varejo originais também pulam.
  - clocks do SPI opcionais, porque este porte não tem driver para o
    controlador de clock 0x1a330000.
  - sem boost de CPU e sem timer de depuração.
  Compila com 0 avisos em W=1.
- `kernel/drivers/tzdev/tzdev-o1s-7.4.patch`: o porte do tzdev acima como
  patch (253 linhas, 12 arquivos) sobre o código da Samsung. Aplicado num
  checkout limpo, reproduz exatamente a árvore de 24/12/2026.
- `tools/fingerprint/build-fp-modules.sh`: compila `qbt2000-o1s.ko` e
  `tzdev.ko` contra `linux/` em `artifacts/fp-modules/`. Precisa de um código
  de kernel da Samsung para o tzdev (`SAMSUNG_KERNEL=...`). Só compila.
- `O1S_FINGERPRINT=1 tools/build.sh` adiciona o nó do sensor ao DTB: IPC
  gpa1-3, WUHB gpa1-1, chip QBT2608, modelo G99X, a string de posição
  original e o LDO24 do S2MPS23 (`VDD_BTP_1P8`, registrador de controle 0x5c)
  como alimentação. O suporte ao LDO24 foi adicionado ao
  `t2s_s2mps23_ldo25.c`. Sem a opção, o DTB fica idêntico byte a byte.

Verificado só no PC: os módulos compilam e as variantes do DTB compilam.
Nada foi carregado no celular. Se um dia for, lembre o resultado do t2s: o
LDO24 e o probe funcionaram lá, mas o app confiável não pôde ser carregado.

## Como o porte mainline do S10+ faz (verificado em 27/12/2026)

[Redminote11tech/exynos9820-mainline-android](https://github.com/Redminote11tech/exynos9820-mainline-android)
(Galaxy S10+, Exynos 9820, Linux 7.2 sob o Android 16 original) afirma
cadastro e desbloqueio completos com o mesmo sensor QBT2000. Não verificado
aqui: vem do README e do código deles.

- Driver do kernel: o qbt2000 da Samsung com descritores de GPIO, como o
  nosso. Mesmas linhas (IPC gpa1-3, WUHB gpa1-1). O mundo seguro controla o
  SPI; o Linux só mantém os clocks do SPI ligados, pelos clocks USI00 do
  `clk-exynos9820` mainline. Nunca escreve o registrador `SW_CONF` do USI.
- Ponte da tela de toque: o driver `s6sy761` chama `qbt2000_fod_event()`
  quando um toque cai na área do sensor, o que alimenta dedo
  encostado/levantado em `/dev/qbt2000_fd`.
- TEEGRIS: tzdev na árvore com `CONFIG_TZDEV_DEPLOY_TZAR`. O kernel embute o
  `startup.tzar` da Samsung (uns 5 MB, no repositório deles) e o envia ao
  carregador de inicialização do mundo seguro no boot. O kernel original do
  S10 faz o mesmo.
- Espaço do usuário: a partição vendor original do Android (tzdaemon, HAL de
  digital, apps confiáveis de `/vendor/tee`) roda sem mudanças por cima.

Por que provavelmente não vale para o S21:
- O kernel original do S21 não envia o `startup.tzar` (`TZDEV_DEPLOY_TZAR`
  está desligado em `exynos2100.config` e `o1s.config`; é TEEGRIS 4). No S21
  o lado do bootloader cuida disso, e o t2s viu que enviá-lo pelo Linux
  causa pânico no userboot do EL3.
- O bloqueio do t2s é a checagem do EL3 nos apps confiáveis em arquivo, que
  o porte do S10 nunca encontra porque o firmware dele segue o caminho
  original.

O que vale aproveitar:
- Manter os clocks do SPI do sensor ligados. Isso precisa de um driver para
  o controlador de clock 0x1a330000 do S21 (gate 0x6df, clock IP 0x6f1), que
  este porte não tem. Nunca escrever o `SW_CONF`.
- Uma ponte da tela de toque para o `qbt2000-o1s` (nosso driver de toque a
  chamaria).
- Rodar a pilha TEE original do vendor sem mudanças em vez de um cliente
  reescrito. Neste porte isso seria o tzdaemon e o HAL de digital dentro do
  contêiner Android do Droidloom, com `/dev/tzdev` e `/dev/qbt2000_*`
  repassados. Ideia não testada; a checagem do EL3 ainda pode recusar.
- Nunca colocar o `startup.tzar` nem outros blobs TEE da Samsung aqui.
