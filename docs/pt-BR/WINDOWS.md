# Boot tethered direto do Windows (sem WSL, sem usbipd)

O build do kernel e da imagem raiz continua no WSL ([`WSL.md`](WSL.md)). Para
rodar o aparelho a partir de um PC com Windows, o WSL não é mais necessário: o
kernel tethered do aparelho aparece como um adaptador de rede USB comum, que o
Windows controla com o próprio driver, e um pequeno programa em Python serve o
disco raiz.

Isso substitui o caminho pelo usbipd, em que toda leitura de disco passava por
aparelho → Windows → usbipd → WSL, e uma queda no link USB congelava o aparelho.

> **Status: testado numa máquina virtual Windows, ainda não num PC de verdade
> com o aparelho de verdade.** O que foi verificado (26/12/2026, VM com Windows
> Server 2025, Windows PowerShell 5.1 e Python 3.12):
> - `o1s.ps1 tether` achou uma placa de rede com o endereço MAC do aparelho,
>   configurou 10.21.0.1, criou a regra de firewall e o compartilhamento de
>   internet, e serviu a imagem. Um sistema ARM emulado (no lugar do aparelho)
>   deu boot até o login a partir desse disco. Conexões de qualquer outro
>   endereço foram bloqueadas. Ctrl-C parou o servidor e removeu a regra e o
>   compartilhamento.
> - `image-import`, `image-info` e `image-merge` funcionaram com uma imagem de
>   tamanho real.
> - Comandos do aparelho (`perf`, `charger-status`, `run`, `install-thermald`,
>   `install-reboot-android`, `vibrator`) rodaram nesse sistema ARM emulado por
>   SSH, incluindo sudo, arquivos com quebras de linha do Windows e argumentos
>   difíceis.
>
> Ainda não testado: um aparelho de verdade num PC com Windows 10/11 de verdade.
> Ou seja, o lado USB (o Windows carregar o próprio driver de rede NCM e o driver
> de porta serial para o aparelho) e comandos no hardware de verdade. Os comandos
> de build pelo WSL também não foram rodados. Por favor, conte como foi.

## O mais fácil: o `setup.ps1` faz tudo

No PowerShell **como administrador**, a partir do repositório (ou de uma cópia
baixada de `tools\windows\setup.ps1`):

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\setup.ps1
```

Ele liga os recursos do Windows para o WSL (reinicie uma vez quando ele pedir e
rode de novo), instala o WSL da Microsoft (a assinatura é conferida), a
distribuição Arch Linux do WSL, o adb, o cliente OpenSSH e o Python (tethered
pelo Windows) ou o usbipd-win (tethered pelo WSL). Depois clona o repositório
dentro do WSL e roda lá o `tools/setup.sh`, que pergunta o resto e compila tudo.
No fim copia a chave SSH do aparelho para o Windows, copia a imagem raiz para
`C:\o1s` para o boot tethered e mostra os próximos passos. Rodar de novo
continua de onde parou.

Testado numa VM com Windows Server 2025 até instalar o WSL e o Arch; a parte da
compilação dentro do WSL não deu para rodar lá (a VM de teste era pequena
demais), então a primeira execução real ainda pode encontrar problemas. Os
passos manuais abaixo fazem o mesmo à mão.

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

## Instalação nativa: SSH pelo Windows

Com o Linux instalado no aparelho (`USER-GUIDE.md`, "Instalação nativa") não
há disco para servir, então o `o1s-tether.ps1` não é necessário. O aparelho
continua subindo o mesmo adaptador de rede USB e é sempre `10.21.0.2`; dê o
endereço ao PC à mão. Ainda não testado num PC de verdade.

1. Dê boot no Linux do aparelho com o cabo USB conectado. No *Gerenciador de
   Dispositivos* → *Adaptadores de rede* aparece um *UsbNcm Host Device*.
2. No PowerShell **como administrador**, ache esse adaptador pelo endereço MAC
   fixo e dê a ele o `10.21.0.1`:

   ```powershell
   $a = Get-NetAdapter | Where-Object MacAddress -eq '02-21-00-00-00-01'
   New-NetIPAddress -InterfaceIndex $a.ifIndex -IPAddress 10.21.0.1 -PrefixLength 24
   ```

3. Entre (PowerShell normal serve):

   ```powershell
   ssh -i $env:USERPROFILE\.ssh\o1s_phone user@10.21.0.2
   ```

4. Termine a configuração (chave SSH, hub de sensores, térmico, Wi-Fi,
   Bluetooth; pede o PIN do aparelho para o sudo):

   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\o1s\repo\tools\windows\o1s.ps1 finish
   ```

Para tirar o endereço de novo (como administrador):
`Remove-NetIPAddress -IPAddress 10.21.0.1 -Confirm:$false`. Quando o Wi-Fi
funcionar, o SSH pelo Wi-Fi ou pelo Tailscale também funciona, sem o cabo.

## Todos os comandos pelo PowerShell: `o1s.ps1`

O `tools\windows\o1s.ps1` é o ponto de entrada no Windows para todos os
comandos do o1s. Rode-o sem argumentos para ver a lista completa. Se o
PowerShell se recusar a rodar scripts, coloque
`powershell -ExecutionPolicy Bypass -File` na frente de cada comando.

```powershell
cd C:\o1s\repo
.\tools\windows\o1s.ps1
```

- **Comandos do aparelho** (teste de vibração, instaladores, add-ons, Steam,
  Mesa, PanVK, gravação de tela e assim por diante) rodam de forma nativa. Eles
  usam o `ssh`/`scp` do próprio Windows e os mesmos scripts do lado do
  aparelho (`tools\phone\`) que as ferramentas do Linux.
- **Boot tethered** é `o1s.ps1 tether C:\o1s\rootfs-o1s.img` (PowerShell
  como administrador), o mesmo que o `o1s-tether.ps1` acima.
- **Comandos de build** (`build-kernel`, `build-rootfs`, `build-recovery`,
  `add-denial` e assim por diante) rodam dentro do WSL2, iniciados pelo
  PowerShell. O kernel e o sistema raiz Arch não podem ser compilados no
  próprio Windows: o sistema de build do kernel, o chroot ARM e a imagem ext4
  precisam de Linux. Defina `O1S_WSL_REPO` se o repositório no WSL não estiver
  em `~/o1s-mainline`.

A chave SSH, uma vez (pede o PIN do usuário do aparelho):

```powershell
.\tools\windows\o1s.ps1 setup-key
```

Depois do primeiro boot do Linux, o `finish` faz a chave e os instaladores do
sensor hub, do controle térmico, da correção do religamento do Wi-Fi/Bluetooth
e do endereço Bluetooth de uma vez:

```powershell
.\tools\windows\o1s.ps1 finish
```

Depois, por exemplo:

```powershell
.\tools\windows\o1s.ps1 vibrator
.\tools\windows\o1s.ps1 addon denial
.\tools\windows\o1s.ps1 reboot
```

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
  opções de energia. Linhas que começam com `!!` significam que ler ou gravar o
  arquivo de imagem no PC falhou, e dizem o motivo.
- **`!! read ... failed: No space left on device`:** o disco onde está a imagem
  está cheio, ou o Windows acha que está. Libere espaço. Nos testes, isso
  aconteceu uma vez logo depois do `image-merge`: o Windows mostrou o disco como
  cheio mesmo com o espaço livre, e reiniciar o Windows resolveu. Se acontecer
  depois de um merge, reinicie o Windows antes de dar boot no aparelho.
