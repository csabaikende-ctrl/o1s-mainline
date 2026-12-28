# Status do projeto

[English](../STATUS.md)

O Linux mainline 7.4 inicia no Samsung Galaxy S21 (`SM-G991B`, `o1s`) pela partição RECOVERY
(Volume Up + Power), então o Android fica no `BOOT` e continua funcionando. O sistema de arquivos
raiz é servido pelo PC via USB (tethered, `tools/tether-root.sh`) ou é uma imagem loop no
userdata do Android (nativo, instalado pelo app S21 Linux Helper). O aparelho roda Arch Linux
ARM com o shell Denial Mobile.

## Testado no aparelho
- Tela a 120 Hz, toque, brilho
- GPU: Panfrost no Mali-G78 com o Mesa corrigido para o G78 (OpenGL ES 3.1), para apps Wayland e X11
- Vulkan (experimental): PanVK para Bifrost v9, por app com `panvk-run`
- Escala de frequência da CPU (`schedutil` via ACPM, `tools/test-dvfs.sh`)
- Wi-Fi e Bluetooth (endereço Bluetooth próprio de cada aparelho, a partir do número de série)
- Controle Xbox Wireless (modelo 1708) via Bluetooth, com vibração, no Steam Big Picture:
  `tools/controller/install-hid-microsoft.sh` corrige o descritor HID cortado dele
- Alto-falantes (os dois amplificadores)
- Sensor hub: rotação automática, brilho automático, proximidade
- Bateria, carregamento, controle térmico (`o1s-thermald`)
- Apps Android e Google Play (Droidloom), Steam (cliente ARM64 nativo, Big Picture)
- Acesso remoto: SSH via USB ou Tailscale. O wayvnc só funciona na sessão Phosh; o Denial não tem
  o protocolo de ponteiro virtual, então lá o wayvnc fecha ao iniciar
- Reiniciar no Android pela grade de apps; modo download com `o1s-reboot download`
- Vibração: háptico MAX77705 pelo PWM do Exynos (`VIBRATOR.md`)
- Jogos de Windows pelo Proton, DXVK e PanVK (experimental): o Muck roda em 720p em tela cheia
  exclusiva com `disable-gpu-skinning=1` no `boot.config` dele

## Compilado, não testado no aparelho
- Instalação nativa de ponta a ponta numa ROM sem criptografia de metadados (testada num emulador
  e no QEMU, veja `USER-GUIDE.md`)
- Scripts de limite de carga e de teste da câmera em `tools/charging/` e `tools/camera/`
- Lado do kernel da digital: qbt2000 e TEEGRIS `tzdev` compilam, nada é instalado (veja Bloqueios)

## Ainda não funciona
- Microfone (a captura trava com `ERROR_OF_MIC`, também sem solução no port t2s)
- Câmeras
- Modem: chamadas, SMS, dados móveis (`../MODEM.md`, só em inglês)
- Limites do PanVK em jogos: sem geometry shaders, resultados errados em compute (GPU skinning do
  Unity, contador de fps do DXVK) e 4 GB de espaço de endereços da GPU por app, então o Muck em
  1080p ou em tela cheia em janela fica sem memória de GPU

## Bloqueios
- O hipervisor EL2 de fábrica da Samsung impede o KVM. A memória inicial dele (`el2_earlymem`) tem 20 MiB; o Linux enxerga 6,9 GiB dos 8 GiB de RAM.
- Digital: no mesmo chip, o projeto t2s viu que TAs TEEGRIS carregados de arquivo são rejeitados
  pela checagem ACSD do EL3 e que o barramento SPI da digital é protegido pelo TZASC
  (`FINGERPRINT-NOTES.md`).
- A instalação nativa precisa de uma build da Miku-Picked UI com
  `EXYNOS2100_METADATA_ENCRYPTION=false` (`ROM.md`). Trocar entre builds com e sem criptografia
  apaga os dados.

## Próximos passos
- Descobrir por que o compilador de shaders do PanVK recebe instruções que não sabe traduzir (os
  jogos DXVK acima).
- Iniciar o CP do modem com `tools/modem/o1s-modemd.py`.
- Copiar os arquivos TEE de fábrica, só leitura, pelo Android
  (`tools/fingerprint/pull-stock-tee.sh`), só para pesquisa.
- Gerar a imagem de release (`tools/make-release-image.sh`).

Os registros do port 7.3 anterior, que iniciava pelo `BOOT` com GNOME, estão no histórico git
deste arquivo.
