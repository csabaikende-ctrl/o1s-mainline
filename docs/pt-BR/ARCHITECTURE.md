# Arquitetura

> 🇺🇸 [English](../ARCHITECTURE.md)

## Fluxo de boot
1. O S-Boot da Samsung inicializa a DRAM, o firmware EL3/EL2 e o painel AMOLED `s6e3fab` (`1080x2400`, framebuffer em `0xfa000000`).
2. Ligar normalmente carrega o `BOOT` e inicia o Android. **Volume Up + Power** carrega o `RECOVERY`, onde fica este porte.
3. A imagem recovery (gerada pelo `tools/build-recovery.sh` a partir da imagem recovery do próprio aparelho) contém o `bootloader/stub.bin`, o `Image` mainline e o `exynos2100-o1s.dtb`. O stub desmascara o trigger de hardware do DECON e pula para o kernel.
4. O initramfs embutido (`rootfs/init.c` + `rootfs/rootfs.sh.in`) sobe o gadget USB composto (`usb0` em `10.21.0.2/24` + `ttyGS0`) e escolhe a raiz pelos bootargs da DTB:
   - `o1s.root=nbd` (tethered): o `nbd-client` conecta em `10.21.0.1:10809`, onde o `tools/tether-root.sh` do PC serve a imagem raiz com o `qemu-nbd` (as escritas vão para um overlay qcow2 no PC). O userdata do Android nunca é tocado.
   - `o1s.root=data` (nativo): monta via loop o `/data/o1s-linux/rootfs.img` do userdata f2fs do Android. A imagem é instalada pelo app S21 Linux Helper. Isso precisa de uma build da ROM sem criptografia de metadados ([`ROM.md`](ROM.md)).
   - Alternativa: uma raiz `tmpfs` enviada pelo PC pela porta TCP `2324`.
5. O systemd inicia o shell Denial Mobile (Phosh como alternativa) na tela do aparelho. SSH e Tailscale ficam disponíveis para acesso remoto; o wayvnc só funciona na sessão Phosh.
6. Para voltar: um reboot normal (ou o app Reboot to Android, pelo nó `reboot-mode` da DT) inicia o Android de novo.

## Organização do repositório
- `bootloader/` — Stub de boot AArch64 (`stub.S`, `stub.c`, `stub.ld`) e empacotador de imagem Android boot (`pack.py`).
- `kernel/dts/exynos2100-o1s.dts` — Árvore de dispositivos do Galaxy S21 (`SM-G991B`, `o1s`).
- `kernel/patches/o1s-7.4-tree/` — O porte como patches sobre o Linux `v7.4` (veja o README de lá). Os patches numerados mais antigos em `kernel/patches/` são do porte 7.3 e ficam como referência.
- `kernel/drivers/` — Drivers Exynos 2100 fora da árvore (UFS, PMIC/reguladores ACPM, PHY USB2, luz de fundo, MUIC MAX77705, lanterna S2MPB02, saída DisplayPort, áudio ABOX, cpufreq, clocks).
- `kernel/config/` — Fragmentos de config do kernel aplicados pelo `tools/build.sh`.
- `rootfs/` — PID 1 mínimo (`init.c`), o script de escolha da raiz (`rootfs.sh.in`) e serviços do aparelho (`o1s-thermald`, `o1s-bt-address`, `o1s-wireless-rebind`).
- `helper-app/` — S21 Linux Helper (app Android, script de helper com root, arquivos de integração com a ROM).
- `mesa/` — Patch da Mali-G78 para o driver Panfrost do Mesa.
- `tools/` — Scripts de build, preparação da gravação, tether, instalação e testes.
- `firmware/` — Lista dos firmwares do aparelho de que a imagem precisa (nenhum blob no repositório).
- `docs/` — Documentação, começando por `docs/INDEX.md` ([em português](INDEX.md)).

## Fatos importantes do hardware (`o1s`)
- O DDIC da tela é o `s6e3fab` (`s6e3fab_unbound1_a3_s0`, `1080x2400`, 60/120 Hz).
- O touchscreen (`slsi,slsi_ts` em `hsi2c_8` `0x48`, `y792_o1.bin`) é alimentado pelo LDO27 do S2MPS23 (`1.8V`) e pelo LDO21 do S2MPS24 (`3.0V`).
- GPU: Mali-G78 MC14 (Panfrost; o Mesa precisa do patch do modelo G78).
- Wi-Fi/BT: `BCM4375B1` (brcmfmac PCIe e hci_bcm UART).
- Os sensores ficam atrás do sensor hub da Broadcom (SSP/BBD por SPI), com o runtime `lhd` da Samsung.
- Vibração: háptico do MAX77705 acionado pelo timer PWM do Exynos (canal 0), não um Cirrus CS40L25A.
- Bateria: `4000 mAh`, carregador MAX77705 e medidor de bateria MAX17xxx.
- Armazenamento: UFS 3.1 (`sda13` boot, partição recovery de 64 MiB, `sda34` userdata).
