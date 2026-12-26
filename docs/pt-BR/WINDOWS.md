# Boot tethered direto do Windows (sem WSL, sem usbipd)

O build do kernel e da imagem raiz continua no WSL ([`WSL.md`](WSL.md)). Para
rodar o aparelho a partir de um PC com Windows, o WSL não é mais necessário: o
kernel tethered do aparelho aparece como um adaptador de rede USB comum, que o
Windows controla com o próprio driver, e um pequeno programa em Python serve o
disco raiz.

Isso substitui o caminho pelo usbipd, em que toda leitura de disco passava por
aparelho → Windows → usbipd → WSL, e uma queda no link USB congelava o aparelho.

> **Status:** até agora testado em máquinas virtuais no Linux: o gadget USB num
> controlador USB virtual, e o servidor de disco dando boot no sistema ARM
> completo a partir dele no QEMU. O script PowerShell ainda não rodou no
> Windows, e o primeiro teste num S21 + PC com Windows de verdade ainda está por
> vir. Por favor, conte como foi.

## O que você precisa

- Windows 10 versão 2004 ou mais novo, ou Windows 11
- [Python 3](https://www.python.org/downloads/windows/), por exemplo
  `winget install Python.Python.3.12` (abra um PowerShell novo depois)
- [Brokkr](https://github.com/Gabriel2392/brokkr-flash) para gravar o slot de recovery
- um recovery tethered compilado **depois** da mudança para o gadget NCM (commit
  `18ddbb3`, `O1S_GADGET=ncm`, o padrão). Imagens de recovery mais antigas usam
  um tipo de rede USB (CDC ECM) para o qual o Windows não tem driver; elas só
  funcionam com WSL + usbipd.
- o repositório no lado do Windows, por exemplo
  `git clone https://github.com/csabaikende-ctrl/o1s-mainline C:\o1s\repo`
  (ou *Code → Download ZIP* no GitHub, descompactado em `C:\o1s\repo`)

## 1. Compile no WSL, como antes

Siga o [`WSL.md`](WSL.md) até as imagens compiladas, e depois (no WSL):

```bash
KERNEL_LLVM=1 tools/build.sh
```
```bash
tools/build-recovery.sh
```

## 2. Copie a imagem raiz para o Windows

O servidor de disco lê um arquivo de imagem comum. Copie-o do WSL sem o espaço
vazio (é um arquivo esparso de 10–32 GB com bem menos dados reais). No
PowerShell (não precisa de administrador):

```powershell
mkdir C:\o1s
py C:\o1s\repo\tools\o1s-nbd-server.py import \\wsl$\archlinux\root\o1s-mainline\artifacts\rootfs-o1s.img C:\o1s\rootfs-o1s.img
```

Se o aparelho já deu boot tethered pelo WSL e você quer manter o que mudou nele
(apps instalados, configurações, a chave SSH), junte esse overlay antes, no WSL:

```bash
qemu-img convert -p -O raw artifacts/tether-overlay.qcow2 artifacts/rootfs-merged.img
```

e importe o `rootfs-merged.img` no lugar.

## 3. Grave o recovery

Com o aparelho no modo download, o slot **AP** do Brokkr recebe
`\\wsl$\archlinux\root\o1s-mainline\artifacts\odin\o1s-recovery-tethered.tar.md5`.
BL, CP e CSC ficam vazios.

## 4. Dê boot no aparelho

1. Se o usbipd ainda segura o aparelho de testes anteriores, solte-o
   (PowerShell como administrador): `usbipd unbind --all`. O gadget novo tem
   outro ID USB (`1d6b:0104`), então um vínculo antigo normalmente nem o pega.
2. Inicie o script de tether num PowerShell como **administrador**:

   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\o1s\repo\tools\windows\o1s-tether.ps1 -Image C:\o1s\rootfs-o1s.img
   ```

3. Dê boot no aparelho com **Volume para cima + Power**, com o cabo USB conectado.

O script espera o adaptador do aparelho (reconhecido pelo endereço MAC fixo
`02-21-00-00-00-01`), dá a ele o `10.21.0.1`, libera no Firewall do Windows só
o aparelho, só na porta do disco, compartilha a internet do PC com o aparelho
quando o Windows permite (WinNAT), e serve a imagem. Quando o aparelho subir:

```powershell
ssh user@10.21.0.2
```

Desligue o aparelho antes de apertar Ctrl-C na janela do script. O Ctrl-C
remove de novo a regra do firewall e o compartilhamento de internet.

## Para onde vão as mudanças do aparelho

A imagem em si nunca é gravada. Tudo o que o aparelho muda vai para dois
arquivos ao lado dela, `rootfs-o1s.img.ovl.idx` e `rootfs-o1s.img.ovl.dat`.

- **ver quanto mudou:** `py C:\o1s\repo\tools\o1s-nbd-server.py info C:\o1s\rootfs-o1s.img`
- **começar do zero:** apague os dois arquivos `.ovl.*` (aparelho desligado, script parado)
- **manter as mudanças de vez:** `py C:\o1s\repo\tools\o1s-nbd-server.py merge C:\o1s\rootfs-o1s.img`
  grava-as na imagem e apaga o overlay

## Chave SSH e scripts do aparelho

O Windows já vem com um cliente SSH. Crie uma chave uma vez e copie-a para o
aparelho (ele pede o PIN do usuário do aparelho):

```powershell
ssh-keygen -t ed25519 -f $env:USERPROFILE\.ssh\o1s_phone -N '""'
type $env:USERPROFILE\.ssh\o1s_phone.pub | ssh user@10.21.0.2 "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys"
```

Os scripts `tools/*.sh` do aparelho (teste de vibração, add-ons no aparelho e
assim por diante) são scripts bash: rode-os pelo Git Bash
(`winget install Git.Git`), a partir da pasta do repositório.

## Console serial

O aparelho também aparece como uma porta COM (serial USB, `usbser`). Qualquer
terminal serial (PuTTY, Windows Terminal com um perfil serial) a 115200 baud
mostra um prompt de login, o que ajuda quando a parte de rede não sobe.

## Se não funcionar

- **O script fica esperando o aparelho:** abra o Gerenciador de Dispositivos. Em
  *Adaptadores de rede* deve aparecer um *UsbNcm Host Device*. Se o aparelho
  aparecer como dispositivo desconhecido, o recovery provavelmente é um build
  antigo (CDC ECM), ou o Windows 10 é anterior à versão 2004.
- **"internet for the phone: off":** o WinNAT não está disponível nessa
  instalação do Windows. O aparelho dá boot e funciona pelo USB; só falta o
  acesso dele à internet.
- **O aparelho congela:** olhe a janela do script. Uma queda no link USB aparece
  lá como o aparelho desconectando. Tente outra porta (direto no PC, sem hub) e
  outro cabo, e coloque a *suspensão seletiva de USB* em *Desabilitada* nas
  opções de energia.
