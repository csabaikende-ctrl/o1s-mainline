# Registro de mudanças

[English](CHANGELOG.md)

O formato segue o [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/). Ainda não há
versões lançadas.

## [Não lançado]

### Adicionado (porte para o Linux 7.4, 2026-12)
- O porte foi refeito sobre o Linux mainline `v7.4`; as mudanças ficam como patches em `kernel/patches/o1s-7.4-tree/`.
- Boot pelo slot recovery: o `tools/build-recovery.sh` empacota o kernel na imagem RECOVERY do aparelho (Volume Up + Power), então o Android continua no `BOOT`. Dois modos de raiz: tethered (`o1s.root=nbd`, servida pelo PC com o `tools/tether-root.sh` e um overlay qcow2) e nativo (`o1s.root=data`, `/data/o1s-linux/rootfs.img` no userdata). A gravação usa o Brokkr, somente no slot AP.
- App Android S21 Linux Helper (`helper-app/`): verifica o serviço helper da ROM ou o root, instala e redimensiona a imagem raiz nativa, grava e restaura o recovery com verificações e backups. Integração com a Miku-Picked UI e uma opção de build para a criptografia de metadados ([`docs/pt-BR/ROM.md`](docs/pt-BR/ROM.md)).
- Imagem raiz com o shell Denial Mobile (Phosh como alternativa), Droidloom com Google Play, Steam, wayvnc e Tailscale (`tools/build-rootfs.sh`, `tools/make-release-image.sh` com criação de conta no primeiro boot).
- Tela a 120 Hz; Mesa 26.3.2 corrigido para a G78 com X11 e Wayland; Vulkan PanVK experimental para Bifrost v9 (`panvk-run`).
- Alto-falantes (os dois amplificadores), com uma correção para o som chiando.
- Driver do sensor hub da Samsung (SSP/BBD) com o runtime `lhd` original: rotação automática, brilho automático, proximidade.
- Endereço Bluetooth próprio de cada aparelho, a partir do número de série (`o1s-bt-address`), limitação térmica (`o1s-thermald`), limites de carga, ajuste do schedutil.
- Reiniciar para o Android e para o modo download por um nó `reboot-mode` na DT, mais um app Reboot to Android.
- Vibração: háptico MAX77705 pelo PWM do Exynos, com limite de duty e o gate de clock do PWM no PERIC0 ligado no boot.
- Controle Xbox Wireless via Bluetooth: `tools/controller/install-hid-microsoft.sh` corrige o descritor HID dele (botões e vibração).
- `tools/setup.sh` e `tools/windows/setup.ps1`: configuração com um comando no Linux, no WSL ou no Windows; ferramentas nativas do Windows para o boot tethered (`docs/pt-BR/WINDOWS.md`, ainda não testadas num PC real).
- Pesquisa da digital: qbt2000 e o `tzdev` do TEEGRIS portados para o 7.4 (só compilação, bloqueado pelo firmware EL3).
- Ambientes de teste com emulador e QEMU para o app helper e a imagem nativa; capturas de tela e um vídeo de demonstração em `docs/screenshots/`.
- Documentação: guia do usuário, guias do WSL2 e do Windows, notas da vibração, da digital e do modem, e traduções para o português em `docs/pt-BR/`.

### Alterado
- A armadilha do DVFS está resolvida: DVFS síncrono do ACPM com `schedutil` e limite de taxa de 50 ms.
- O painel interno é usado diretamente com o shell de celular; a configuração headless com GNOME abaixo é do porte 7.3.

### Porte 7.3 (2026-12, antes da migração)

#### Adicionado
- Boot headless por padrão: painel interno apagado pelo initramfs, `multi-user.target` como padrão e o watcher `o1s-headless-display`, que inicia o GNOME (login automático, só na tela externa via `/etc/xdg/monitors.xml` gerado) quando um monitor DP por USB-C é conectado.
- Documentação de todas as implementações do projeto original `t2s-mainline-linux` (`docs/UPSTREAM.md`): ponto do fork, desenho e ressalvas por subsistema, diferenças pós-fork atualizadas até o HEAD `9fa628b` do original (2026-12-17), incluindo áudio AP-direct, DVFS síncrono/`schedutil`, devfreq da GPU, NFC funcionando e o trabalho de câmera revertido, origem dos payloads binários e o plano de porte do `o1s` em fases.
- Porte inicial do Linux mainline `7.3-rc5` para o Samsung Galaxy S21 (`SM-G991B`, `o1s`), derivado do `t2s-mainline-linux`.
- Árvore de dispositivos `kernel/dts/exynos2100-o1s.dts` adaptada de dumps de hardware de um `SM-G991B` ao vivo.
- Script de build nativo para host Arch Linux `tools/build.sh` e `rootfs/initramfs.list.in`.
- Suporte a raiz nativa `ext4` em `/dev/sda34`, além do `rootfs.img` e da alternativa `tmpfs` enviada por USB, em `rootfs/rootfs.sh.in`.
- Documentação do projeto (`AGENTS.md`, `docs/INDEX.md`, `docs/ARCHITECTURE.md`, `docs/STATUS.md`) e o par de READMEs bilíngue (`README.md`, `README.pt-BR.md`).
- Suporte aos reguladores ACPM LDO27 do S2MPS23 (`tsp_io`, 1.8V) e LDO21 do S2MPS24 (`tsp_avdd`, 3.0V) para alimentar o touchscreen do `o1s`.

#### Corrigido
- Corrigido o tratamento de EOF do `nc` do busybox (`</dev/null`) e a checagem do link simbólico `usr/lib/os-release` em `rootfs/rootfs.sh.in`.
- Adicionadas as quirks originais do DWC3 do Exynos 2100 (`snps,quirk-frame-length-adjustment = <0x20>`) em `kernel/dts/exynos2100-o1s.dts` para estabilidade com hubs USB 2.0.
