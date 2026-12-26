# Usando as ferramentas no Windows (WSL2)

> 🇺🇸 [English](../WSL.md)

Os scripts de build e de tether em `tools/` são scripts bash para Linux. No
Windows, eles rodam dentro do WSL2 (Subsistema do Windows para Linux), que é
um kernel Linux de verdade numa VM leve.

> **Status:** testado por selekt.wrx (12/2026): o build funciona e o aparelho dá
> boot tethered, mas o link USB do usbipd caía várias vezes e congelava o aparelho.
> Estes passos vêm do que os scripts precisam e
> da config do kernel WSL2 da Microsoft (`linux-msft-wsl-6.18.y`), que tem
> `cdc_ncm`, `cdc_ether`, `nbd`, USB/IP e nftables compilados como módulos.
> Conte o que funcionou e o que não funcionou.

## O que precisa de quê

| Tarefa | Precisa de | No Windows |
| --- | --- | --- |
| Gravar uma imagem recovery | Brokkr | Versão Windows do Brokkr, sem WSL |
| Instalação nativa (Linux no próprio aparelho) | o app S21 Linux Helper | Nada no PC depois de gravar |
| Boot tethered (disco raiz servido pelo PC) | `tools/tether-root.sh` | WSL2 + usbipd-win |
| Compilar o kernel, o recovery e as imagens raiz | `tools/build*.sh` | WSL2 |
| Scripts do aparelho por SSH (`test-vibrator.sh`, `install-*.sh`…) | ssh, scp | WSL2 (ou Git Bash) |

A configuração mais simples no Windows é: grave o recovery nativo com o
Brokkr e instale o Linux com o app helper. Aí o aparelho inicia o Linux
sozinho e não precisa mais de PC.

## 1. Gravando com o Brokkr (sem WSL)

1. Instale o driver USB da Samsung para Windows. O Brokkr usa o mesmo driver
   VCOM que o Odin.
2. Baixe o Brokkr somente das versões oficiais:
   https://github.com/Gabriel2392/brokkr-flash/releases (por exemplo
   `Brokkr-<versão>-windows-x64.exe`).
3. Coloque o aparelho no modo download (desligue, segure Volume Up + Volume
   Down e conecte o USB).
4. Coloque o `.tar.md5` somente no slot **AP**. Deixe BL, CP e CSC vazios.
5. Grave. Só a partição RECOVERY é escrita.

Nunca grave nada em `sboot`, `pit`, `modem`, `efs`, `sec_efs` ou `cpefs`.

## 2. Configurando o WSL2

No PowerShell como administrador:

```powershell
wsl --install archlinux
```

O Ubuntu também funciona (`wsl --install Ubuntu`), mas os scripts usam os
nomes de pacote do Arch. Cada script diz qual pacote está faltando.

Dentro do WSL, confira se o systemd está ligado (a imagem do Arch já vem com
ele ligado). O `/etc/wsl.conf` deve conter:

```ini
[boot]
systemd=true
```

Depois rode `wsl --shutdown` no PowerShell e abra o WSL de novo.

**Primeira vez: crie um usuário normal.** A imagem do Arch entra como `root` e
não vem com o `sudo` instalado, então todo comando `sudo ...` deste guia falha
com `sudo: command not found`. Rode isto uma vez como root (escolha o seu
próprio nome de usuário; o `passwd` pede uma senha nova):

```bash
pacman -Syu --needed sudo
useradd -m -G wheel seuusuario
passwd seuusuario
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/wheel
printf '\n[user]\ndefault=seuusuario\n' >> /etc/wsl.conf
```

Depois rode `wsl --terminate archlinux` no PowerShell e abra o WSL de novo:
agora você entra com esse usuário e o `sudo` funciona. (Se preferir continuar
como root, é só tirar o `sudo` dos comandos abaixo; eles funcionam igual.)

Se o `pacman` reclamar de chaves ou assinaturas, rode
`pacman-key --init && pacman-key --populate archlinux` como root antes.

**Mantenha o projeto no disco do próprio WSL** (por exemplo
`~/o1s-mainline`), não em `/mnt/c/...`. Builds em unidades do Windows são
muitas vezes mais lentos, e permissões de arquivo e links simbólicos quebram
lá.

> **Atalho:** `tools/setup.sh` dentro do WSL (ou `tools\windows\setup.ps1` pelo
> Windows) faz as seções 2 e 3 por você: pacotes, chaves do pacman, systemd, suas
> imagens originais, a compilação. Veja "Configuração com um comando" no README.

## 3. Compilando (WSL)

Instale as ferramentas de build (Arch):

```bash
sudo pacman -Syu --needed base-devel git clang lld llvm aarch64-linux-gnu-gcc \
  dtc python bc cpio libarchive qemu-img qemu-user-static \
  qemu-user-static-binfmt e2fsprogs arch-install-scripts rust rust-src rust-bindgen
```

Confira a instalação com `tools/check-host.sh` (rode como root para checar
tudo do boot tethered; ele não muda nada de forma permanente). Depois siga a seção **Compilando** do README dentro do WSL: clone o
repositório na sua home do WSL, clone o Linux v7.4 em `linux/`, aplique os
patches e rode:

```bash
KERNEL_LLVM=1 STOCK=/caminho/para/seu/boot.img tools/build.sh
```

```bash
tools/build-recovery.sh
```

- `tools/build-recovery.sh` precisa de `reference/recovery-lineage.img` (ou `BASE=caminho`), a
  partição recovery do seu próprio aparelho. Puxe-a no Android com o `adb` (o
  adb do Windows pode salvá-la em `C:\`; depois copie para o WSL).
- `tools/build-rootfs.sh` monta uma imagem raiz ARM64 num chroot. Isso precisa
  do `qemu-user-static` com suporte a binfmt e de dispositivos loop. Os dois
  funcionam no WSL2 com o systemd ligado. É lento porque cada programa ARM64
  roda emulado.
- Os arquivos `.tar.md5` prontos ficam em `artifacts/odin/`. Abra-os no
  Windows em `\\wsl$\archlinux\home\<você>\o1s-mainline\artifacts\odin\` e
  grave com o Brokkr.

## 4. Boot tethered (WSL + usbipd-win)

No boot tethered, o disco raiz do Linux do aparelho fica no PC e passa pelo
USB. O WSL não enxerga dispositivos USB sozinho, então o aparelho precisa ser
repassado a ele com o usbipd-win.

1. Instale o usbipd-win no Windows (PowerShell):

   ```powershell
   winget install usbipd
   ```

   Depois **feche o PowerShell e abra um novo**: uma janela que já estava aberta
   não enxerga o novo comando `usbipd` ("não é reconhecido"). Se ainda não for
   encontrado, chame pelo caminho completo:
   `& "C:\Program Files\usbipd-win\usbipd.exe" list`

2. No WSL, instale as ferramentas do tether:

   ```bash
   sudo pacman -S --needed qemu-img nftables iproute2 usbutils
   ```

3. Inicie o aparelho no Linux (Volume Up + Power com o USB conectado). Espere
   aparecer um novo dispositivo de rede USB no Windows.
4. No PowerShell como administrador, encontre o aparelho e repasse para o WSL:

   ```powershell
   usbipd list
   usbipd bind --busid <busid>
   usbipd attach --wsl --busid <busid> --auto-attach
   ```

   O `--auto-attach` repassa o aparelho ao WSL de novo sempre que ele
   reconecta. O `bind` só precisa ser feito uma vez por porta USB.
5. No WSL, confira se o dispositivo de rede está lá:

   ```bash
   sudo modprobe cdc_ncm cdc_ether; ip -br link
   ```

6. Inicie o tether como sempre:

   ```bash
   sudo tools/tether-root.sh
   ```

7. Depois que o aparelho iniciar, `ssh user@10.21.0.2` funciona no WSL.

Desligue o aparelho antes de parar o `tether-root.sh` com Ctrl-C, igual no
Linux.

### Se não funcionar

- **Nenhum dispositivo de rede no WSL:** veja o `lsusb` no WSL. Se o aparelho
  aparece mas não há interface, falta o driver no kernel do WSL. Rode
  `wsl --update` no PowerShell e tente de novo.
- **O aparelho fica esperando o disco raiz:** o Firewall do Windows Defender
  não vê o tráfego interno do WSL, mas um cliente de VPN no Windows pode
  capturar a faixa `10.21.0.0/24`. Desligue a VPN durante o teste.
- **O `usbipd attach` falha:** feche o Brokkr e qualquer outra coisa usando o
  aparelho e tente de novo.

## 5. Scripts do aparelho por SSH

Os scripts em `tools/*` que só conversam com o aparelho (`test-vibrator.sh`,
`install-sensorhub.sh`, `phone-run.sh` e outros) usam `ssh` e `scp`. Eles
funcionam no WSL quando o aparelho responde em `10.21.0.2`, ou seja, com a
configuração tethered acima. Também funcionam no Git Bash se a rede USB do
aparelho for acessível pelo Windows.

Eles entram com a chave `~/.ssh/o1s_phone`. Crie uma vez, num segundo terminal
do WSL enquanto o `tether-root.sh` continua rodando no primeiro:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/o1s_phone -N ""
```
```bash
ssh-copy-id -i ~/.ssh/o1s_phone.pub user@10.21.0.2
```

O `ssh-copy-id` pede a senha do usuário do aparelho (o PIN que você passou ao
`build-rootfs.sh`). Depois disso, rode um script a partir da pasta do
repositório, por exemplo:

```bash
tools/haptics/test-vibrator.sh
```

Scripts que usam `sudo` no aparelho pedem o mesmo PIN uma vez.

### Add-ons no aparelho em vez do PC

O `add-denial.sh` e o `add-droidloom.sh` normalmente alteram a imagem no PC
por emulação ARM, o que é lento, e se recusam a rodar quando já existe um
overlay tethered. Com o aparelho ligado, rode-os no aparelho. Lá é ARM nativo,
bem mais rápido, e o overlay continua:

```bash
tools/addon-on-phone.sh denial
```
```bash
tools/addon-on-phone.sh droidloom
```

O aparelho precisa de internet, que o `tether-root.sh` compartilha do PC. Cada
um pede o PIN do aparelho uma vez (para o `sudo`). Reinicie o aparelho depois.
O Droidloom precisa de cerca de 5 GiB livres no disco raiz do aparelho e para
com uma mensagem se houver menos.
