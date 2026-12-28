<h1 align="center">o1s-mainline</h1>

<p align="center">
  Linux mainline <b>7.4</b> para o Samsung Galaxy S21 (SM-G991B, Exynos 2100, codinome <code>o1s</code>): Arch Linux ARM com o shell Denial Mobile, ao lado do Android.
</p>

<p align="center">
  <a href="README.md">English</a> | <a href="README.pt-BR.md">Português</a>
</p>

<p align="center">
  <img src="docs/screenshots/helper-03-home-ready.png" width="220" alt="App S21 Linux Helper">
  &nbsp;
  <img src="docs/screenshots/linux-01-phoc-starting-qemu.png" width="220" alt="Linux iniciando">
</p>

> **Experimental.** Grave somente a partição **recovery** (e, na instalação
> nativa, arquivos dentro do `/data` do Android). Nunca escreva em `sboot`,
> `pit`, `modem`, `efs`, `sec_efs` ou `cpefs`. Grave com o
> [Brokkr](https://github.com/Gabriel2392/brokkr-flash), **somente no slot AP**.

A documentação em português fica em [`docs/pt-BR/`](docs/pt-BR/INDEX.md).

## Sobre

O Linux fica no slot **recovery** do aparelho. O Android continua no `boot`,
intocado. Ligar normalmente inicia o Android, e **Volume Up + Power** inicia o
Linux. O sistema de arquivos raiz vem do PC pelo USB (**tethered**, nada muda
no aparelho) ou de um arquivo de imagem no `/data` do Android (**nativo**, sem
PC).

Este repositório tem os patches do kernel, a árvore de dispositivos, o build da
imagem raiz, as ferramentas e o app Android **S21 Linux Helper**, que instala e
inicia o Linux pelo próprio aparelho. Ele parte do
[Leandro-74/o1s-mainline](https://github.com/Leandro-74/o1s-mainline), que
deriva do [t2s-mainline-linux](https://github.com/jimmycarles9991-glitch/t2s-mainline-linux)
(Galaxy S21+).

## O que funciona

| Funciona | Observações |
| --- | --- |
| Tela (120 Hz), toque, GPU (Mali-G78, OpenGL ES 3.1) | Panfrost com Mesa corrigido para a G78 |
| Vulkan (experimental) | PanVK para Bifrost v9, por app: `panvk-run <app>` |
| Wi-Fi, Bluetooth | Endereço Bluetooth próprio de cada aparelho, a partir do número de série |
| Alto-falantes | |
| Rotação automática, brilho automático, proximidade | Driver do sensor hub da Samsung (SSP/BBD) e o runtime `lhd` original |
| Bateria, carregamento, limitação térmica | |
| Shell Denial Mobile, Phosh como alternativa | |
| Apps Android e Google Play | Droidloom |
| Steam (cliente nativo ARM64) | O Big Picture funciona |
| Área de trabalho remota | wayvnc: só na sessão Phosh, não inicia no Denial (sem suporte a virtual-pointer) |
| Reiniciar para o Android / modo download | Nó `reboot-mode` na DT |
| Vibração | Háptico MAX77705 pelo PWM do Exynos, veja [`docs/pt-BR/VIBRATOR.md`](docs/pt-BR/VIBRATOR.md) |

**Escrito, mas ainda não testado no aparelho:**
- digital: os drivers qbt2000 e TEEGRIS `tzdev` compilam, mas nada é instalado. O projeto t2s descobriu que o firmware EL3 bloqueia a digital no mesmo chip, então é improvável que funcione; veja [`docs/pt-BR/FINGERPRINT-NOTES.md`](docs/pt-BR/FINGERPRINT-NOTES.md)

**Ainda não:** microfone, câmeras, modem (chamadas, SMS, dados móveis).

## Início rápido (tethered, sem mudar o Android)

1. Grave `artifacts/odin/o1s-recovery-tethered.tar.md5` com o Brokkr, somente no slot AP.
2. No PC, deixe isto rodando:
   ```bash
   sudo tools/tether-root.sh
   ```
3. Desligue o aparelho e segure **Volume Up + Power**.

O guia completo cobre a instalação nativa, o app helper, a volta ao original e
o compartilhamento de imagens: [`docs/pt-BR/USER-GUIDE.md`](docs/pt-BR/USER-GUIDE.md).

**No Windows:** a gravação funciona com a versão Windows do Brokkr, e a
instalação nativa não precisa de PC depois. O build precisa de Linux, o que
funciona no WSL2 (veja [`docs/pt-BR/WSL.md`](docs/pt-BR/WSL.md), testado por
selekt.wrx). Um caminho nativo no Windows para o boot tethered e todos os comandos do
aparelho, sem WSL nem usbipd, foi testado numa máquina virtual Windows mas
**ainda não num PC de verdade com o aparelho de verdade**: veja [`docs/pt-BR/WINDOWS.md`](docs/pt-BR/WINDOWS.md).

## Configuração com um comando

`tools/setup.sh` faz a compilação inteira no Linux ou no WSL: verifica o PC e
corrige o que der (pacotes, chaves do pacman, emulação ARM64, systemd no WSL),
pergunta tudo no começo (Linux ou WSL, seu PIN, tethered ou nativo, tamanho do
armazenamento, onde estão seus `boot.img` e `recovery.img` originais, extras),
copia do seu próprio aparelho o que precisa via adb, compila o kernel, o
recovery e a imagem raiz e diz o que gravar. Pode ser interrompido e rodado de
novo.

```bash
git clone https://github.com/csabaikende-ctrl/o1s-mainline.git
cd o1s-mainline
tools/setup.sh
```

No Windows, rode `tools\windows\setup.ps1` no PowerShell como administrador:
ele instala o WSL2, o Arch Linux, o adb, o cliente OpenSSH e o Python ou o
usbipd-win, e depois roda o `setup.sh` dentro do WSL (veja
[`docs/pt-BR/WINDOWS.md`](docs/pt-BR/WINDOWS.md)). Depois do primeiro boot do
Linux no aparelho, `tools/setup.sh finish` (ou `o1s.ps1 finish`) instala o sensor
hub, o controle térmico, a correção do religamento do Wi-Fi/Bluetooth e o serviço
de endereço Bluetooth.

> **Status:** novo e só em parte testado. As perguntas, a checagem das imagens e
> o download assinado do Arch Linux ARM foram testados; o `setup.ps1` foi testado
> numa VM com Windows Server 2025 até instalar o WSL e o Arch. Uma execução
> completa, de um PC limpo até o aparelho dando boot, ainda não foi feita. Os
> passos manuais abaixo continuam funcionando.

## Compilando

```bash
git clone https://github.com/csabaikende-ctrl/o1s-mainline.git
cd o1s-mainline
# --depth 1: só a v7.4, sem o histórico inteiro (download bem menor)
git clone --depth 1 --branch v7.4 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git linux
tools/apply-kernel-patches.sh
```

Depois:

```bash
tools/build-busybox.sh                                          # busybox ARM64 estático (uma vez)
KERNEL_LLVM=1 STOCK=/caminho/para/seu/boot.img tools/build.sh   # kernel, módulos, DTB
BASE=/caminho/para/seu/recovery.img tools/build-recovery.sh     # imagem recovery tethered + tar Odin
BASE=/caminho/para/seu/recovery.img O1S_ROOT=data tools/build-recovery.sh   # imagem recovery nativa
sudo O1S_USER=user O1S_PIN=<seu-pin> tools/build-rootfs.sh      # imagem raiz Arch Linux ARM
```

- `STOCK` e `BASE` são backups das partições `boot` e `recovery` do seu
  próprio aparelho (caminhos padrão: `reference/boot-lineage.img`,
  `reference/recovery-lineage.img`).
- `O1S_PIN` é a senha numérica de login e o PIN da tela de bloqueio gravados na
  imagem raiz (não existe padrão). Escolha o seu; para uma imagem que vai ser
  compartilhada, use `tools/make-release-image.sh`, que tira a senha de novo.
- `tools/check-host.sh` confere antes se o PC tem tudo.
- `sudo tools/build-full-image.sh` gera uma imagem raiz já com o Denial, o Droidloom e o
  Mesa da G78, em `artifacts/full/` (a etapa do Mesa leva várias horas).
- Os firmwares (Wi-Fi, Bluetooth, toque, DSP de áudio, sensor hub) precisam vir
  do seu próprio aparelho ou ROM. Nenhum é distribuído: veja
  [`firmware/README.pt-BR.md`](firmware/README.pt-BR.md).
- Os patches do kernel são explicados em
  [`kernel/patches/o1s-7.4-tree/README.pt-BR.md`](kernel/patches/o1s-7.4-tree/README.pt-BR.md).

## S21 Linux Helper e a ROM

O app helper (`helper-app/`) instala o Linux em `/data/o1s-linux`, deixa você
escolher o tamanho, grava ou restaura o kernel do recovery e inicia o Linux
rapidamente. Ele funciona de três formas:
- por um serviço da ROM (Miku-Picked UI com o helper embutido)
- com root
- ou avisa que não consegue nenhuma das duas

As mudanças da ROM estão nos branches `picked-16` das árvores de dispositivo
o1s e universal2100-common: veja [`docs/pt-BR/ROM.md`](docs/pt-BR/ROM.md). A instalação
nativa precisa de uma ROM compilada com `EXYNOS2100_METADATA_ENCRYPTION=false`.

## Estrutura do projeto

```text
o1s-mainline/
├── bootloader/   # stub de boot e empacotador de imagem Android boot
├── docs/         # guia do usuário, status, notas de hardware, capturas de tela, vídeo
├── firmware/     # como extrair firmwares do seu próprio aparelho (sem blobs)
├── helper-app/   # app S21 Linux Helper e seu serviço com root
├── kernel/       # fragmentos de config, drivers, DTS do o1s, patches para o Linux 7.4
├── mesa/         # script de patch Panfrost para a Mali-G78
├── rootfs/       # initramfs e arquivos da imagem raiz
└── tools/        # scripts de build, gravação, tether, instalação e testes
```

## Documentação

- [`docs/pt-BR/USER-GUIDE.md`](docs/pt-BR/USER-GUIDE.md): boot, instalação tethered e
  nativa, uso diário, volta ao original
- [`docs/pt-BR/WSL.md`](docs/pt-BR/WSL.md): compilando no Windows pelo WSL2
- [`docs/pt-BR/WINDOWS.md`](docs/pt-BR/WINDOWS.md): boot tethered direto do Windows
- [`docs/pt-BR/STATUS.md`](docs/pt-BR/STATUS.md): status de cada subsistema
- [`docs/pt-BR/ARCHITECTURE.md`](docs/pt-BR/ARCHITECTURE.md): fluxo de boot, layout do kernel e da DTS
- [`docs/pt-BR/PITFALLS.md`](docs/pt-BR/PITFALLS.md): armadilhas do bring-up e suas soluções
- [`docs/pt-BR/INDEX.md`](docs/pt-BR/INDEX.md): todo o resto

## Créditos

- [Leandro-74/o1s-mainline](https://github.com/Leandro-74/o1s-mainline) e
  [t2s-mainline-linux](https://github.com/jimmycarles9991-glitch/t2s-mainline-linux):
  o porte em que este se baseia
- Kernel open source da Samsung (pelas árvores Exynos 2100 do LineageOS /
  Miku-Picked UI): drivers do sensor hub, da digital e do TEEGRIS
- [exy2100](https://github.com/exy2100) e Macktherealonereally: árvores de
  dispositivo e fontes do Exynos 2100
- [Denial Mobile](https://github.com/denialwm/denial), Droidloom, Mesa
  (Panfrost/PanVK) e [Brokkr](https://github.com/Gabriel2392/brokkr-flash)
- selekt.wrx: testes num S21 de verdade, incluindo o primeiro build no Windows
  (WSL) e o primeiro boot tethered a partir dele, que revelaram muitas das
  correções acima, e a primeira confirmação de que a correção da vibração funciona

## Licença

GPL-2.0. Veja [LICENSE](LICENSE).
