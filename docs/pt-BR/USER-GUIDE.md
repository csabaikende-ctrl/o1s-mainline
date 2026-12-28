# S21 Linux: guia do usuário

[English](../USER-GUIDE.md)

Linux mainline 7.4 com Arch Linux ARM no Galaxy S21 (SM-G991B, `o1s`), ao lado
do Android. Este guia cobre a configuração atual.

> Experimental. Grave somente a partição **recovery** (e, na instalação
> nativa, arquivos dentro do `/data` do Android). Nunca escreva em `sboot`,
> `pit`, `modem`, `efs`, `sec_efs` ou `cpefs`. Grave com o
> [Brokkr](https://github.com/Gabriel2392/brokkr-flash), **somente no slot AP**.

## Como ele inicia

O Linux fica no slot **recovery**. O Android continua no `boot`, intocado.

| Você faz | O aparelho inicia |
| --- | --- |
| Liga normalmente | Android |
| Liga segurando **Volume Up + Power** | Linux |
| No Android: app helper, **Quickboot to Linux** | Linux |
| No Linux: app **Reboot to Android** | Android |
| No Linux: um reboot normal | Linux de novo |
| No Linux: `systemctl reboot download` | Modo download (para o Brokkr) |

O sistema de arquivos raiz do Linux vem de um de dois lugares:

- **Tethered:** do PC, pelo cabo USB (`tools/tether-root.sh`). Nada muda no
  Android. O PC precisa ficar conectado.
- **Nativo:** de `/data/o1s-linux/rootfs.img` no próprio aparelho. Precisa de
  uma ROM compilada sem criptografia de metadados (veja abaixo) e do app helper.

## O que funciona

| Funciona | Observações |
| --- | --- |
| Tela, toque, GPU (Mali-G78, OpenGL ES 3.1) | Panfrost com Mesa corrigido para a G78 em `/opt/mesa-g78` |
| Vulkan 1.4 (experimental) | Por app: `panvk-run <app>` |
| Wi-Fi, Bluetooth | |
| Alto-falantes | Ligados por padrão; ainda há um leve chiado em alguns volumes. Desligar: `sudo systemctl disable --now t2s-audio` |
| Acelerômetro (rotação), sensor de luz (brilho automático), proximidade | Sensor hub da Samsung |
| Bateria, carregamento, limitação térmica | Limites de corrente do carregador: veja os itens em aberto |
| Shell Denial Mobile, Phosh como alternativa | |
| Apps Android e Google Play | Droidloom |
| Steam (cliente nativo ARM64) | O Big Picture funciona; a maioria dos jogos de Windows não (o Vulkan é experimental) |
| Área de trabalho remota | wayvnc, só na sessão Phosh; a senha fica em `artifacts/vnc-password.txt` no PC de build. O Tailscale precisa do seu próprio login (`sudo tailscale up`) |
| Vibração | `tools/haptics/test-vibrator.sh`, veja [`VIBRATOR.md`](VIBRATOR.md) |

Ainda não: microfone, câmeras, modem (chamadas/SMS/dados móveis), digital.

## Uso tethered (sem mudar o Android)

1. Grave o kernel tethered uma vez: Brokkr, slot AP,
   `artifacts/odin/o1s-recovery-tethered.tar.md5`.
2. No PC: `sudo tools/tether-root.sh` e deixe rodando.
3. Conecte o cabo, desligue o aparelho e segure **Volume Up + Power**.
4. SSH: `ssh -i ~/.ssh/o1s_phone user@10.21.0.2`.
5. Para parar: desligue o aparelho (ou use **Reboot to Android**) e aperte
   Ctrl-C no terminal do tether.

No Windows, o boot tethered roda direto no Windows, com um recovery compilado
depois da mudança para o gadget NCM: veja [`WINDOWS.md`](WINDOWS.md). O caminho
antigo, dentro do WSL2 com o usbipd-win, está em [`WSL.md`](WSL.md).

## Instalação nativa (Linux no aparelho, sem PC)

1. Compile a ROM com `EXYNOS2100_METADATA_ENCRYPTION := false`
   (`universal2100-common`). Trocar entre builds com e sem criptografia exige
   **uma** formatação dos dados. O Android continua com a criptografia por
   arquivo.
2. Grave a ROM e formate os dados uma vez.
3. Gere a cópia para o aparelho no PC: `tools/merge-native-image.sh`. Ele
   pega o estado atual do aparelho tethered (imagem raiz + overlay do tether),
   confere e encolhe para os dados + 2 GB, assim você não copia espaço vazio
   pelo USB. O resultado é `artifacts/native/rootfs.img` +
   `recovery-o1s-native.img`. O `tools/setup.sh` faz isso sozinho quando você
   escolhe nativo. Para outra imagem:
   `IMG=artifacts/full/rootfs-o1s.img tools/merge-native-image.sh`
   (Windows: `o1s.ps1 merge-native artifacts/full/rootfs-o1s.img`).
4. Copie os dois arquivos para o aparelho, com o Android ligado e a depuração
   USB ativada:
   `adb push artifacts/native/rootfs.img artifacts/native/recovery-o1s-native.img /sdcard/Download/`.
   Durante a instalação o aparelho precisa de cerca do dobro do tamanho da
   imagem + 1 GB livres: o app copia o `rootfs.img` para a pasta dele. Depois
   apague as cópias em Download.
5. No app **S21 Linux Helper**:
   - **Install Linux**: escolha o `rootfs.img`, quanto armazenamento o Linux
     recebe e um PIN.
   - **Flash Linux kernel**: escolha o `recovery-o1s-native.img`. O app faz
     backup do seu recovery original primeiro e confere cada gravação.
   - **Quickboot to Linux**.
6. **Restore original recovery** no app coloca o recovery normal de volta.
   **Remove Linux** apaga a imagem.

O helper funciona sem root nas builds da Miku-Picked UI que o incluem; em
outras ROMs ele precisa de root (su). Ele se recusa a rodar em qualquer
aparelho que não seja o S21 (o1s).

### SSH numa instalação nativa

O Linux nativo sobe a mesma rede USB do boot tethered: o aparelho é sempre
`10.21.0.2`. Sem o `tether-root.sh` rodando, dê o endereço ao PC à mão, uma
vez a cada vez que conectar o cabo:

1. Conecte o aparelho e ache a nova interface de rede USB (por exemplo
   `enp0s20u2`; o nome depende da porta): `ip -br link`
2. Tire ela do NetworkManager: `sudo nmcli device set enp0s20u2 managed no`
3. Dê o endereço ao PC:
   `sudo ip addr add 10.21.0.1/24 dev enp0s20u2`, depois
   `sudo ip link set enp0s20u2 up`
4. Entre: `ssh -i ~/.ssh/o1s_phone -o IdentitiesOnly=yes user@10.21.0.2`.
   A imagem nativa foi feita a partir da sua imagem tethered, então sua chave
   já funciona.
5. Termine a configuração pelo repositório (chave SSH, hub de sensores,
   térmico, Wi-Fi, Bluetooth): `tools/setup.sh finish`

O endereço some quando você desconecta o aparelho ou reinicia o PC. Quando o
Wi-Fi funcionar, o SSH pelo Wi-Fi ou pelo Tailscale também funciona. No
Windows: veja "Instalação nativa: SSH pelo Windows" no `WINDOWS.md`.

## No dia a dia

- **PIN / sudo:** o PIN que você escolheu também é a senha do sudo.
- **Brilho automático:** o app "Auto brightness" na grade de apps liga e
  desliga.
- **App Vulkan:** `panvk-run vkcube`.
- **Steam:** `tools/steam/install-steam.sh` a partir do PC (cerca de 3-4 GB,
  30-60 minutos uma vez). Depois abra "Steam" na grade de apps.
- **Vulkan para jogos x86 (experimental, ainda não testado com um jogo):** os
  jogos x86 rodam pelo FEX-Emu da Valve e, por padrão, o Vulkan deles vai para
  o Mesa x86 do RootFS do FEX. Com o PanVK instalado
  (`tools/build-panvk-v9.sh`), coloque `o1s-fex-vk %command%` nas opções de
  inicialização do jogo (Steam: jogo -> Propriedades -> Opções de
  inicialização). Os thunks de Vulkan do FEX passam então as chamadas Vulkan
  do jogo para o PanVK. Só jogos de 64 bits (o FEX não traz thunk de Vulkan de
  32 bits). No aparelho, `o1s-fex-vk --check` mostra o que ele encontrou. Se
  faltar algo, o jogo roda sem mudanças; `O1S_FEX_VK=0` desliga.
- **Gravar a tela (pelo PC):** `tools/phone-record.sh`.
- **Escolha do shell:** `echo phosh | sudo tee /etc/o1s-shell` (ou `denial`,
  `auto`) e reinicie. O `o1s-shell-select.service` lê isso uma vez por boot e
  escreve `/run/o1s-shell/<shell>`; se o Denial não iniciar, o aparelho usa o
  Phosh naquele boot.

## Voltando ao original

- O Linux nunca mexe no Android: ligue normalmente.
- Recovery original: **Restore original recovery** no app helper, ou grave
  `artifacts/odin/o1s-recovery-RESTORE-lineage.tar.md5` com o Brokkr (slot AP).

## Compartilhando uma imagem

`artifacts/native/rootfs.img` é **pessoal** (senhas de Wi-Fi, chaves SSH,
login do Tailscale, contas). Para outras pessoas, gere uma cópia limpa com
`sudo tools/make-release-image.sh`. Ele remove tudo isso, pede um PIN a cada
novo usuário no primeiro boot e só termina se a varredura de dados pessoais
passar. A imagem ainda contém arquivos de firmware da Samsung e partes do
Google Play; verifique se você pode redistribuí-los antes de publicar.

## Capturas de tela e demonstração

- `docs/screenshots/helper-*.png`: todas as telas do app helper (feitas num
  emulador Android configurado como um S21 com Miku-Picked UI).
- `docs/screenshots/linux-*.png`: a mesma imagem raiz iniciada no QEMU.
- `docs/demo/s21-linux-demo.mp4`: gravar o kernel, instalar o Linux, Quickboot
  e depois o boot no QEMU até a tela de bloqueio do Phosh.

## Itens em aberto

- Limites de corrente do carregador: `tools/charging/` (primeiro uma checagem
  só de leitura).
- Câmera frontal: `tools/camera/run-cam-probe.sh` (primeiro só leitura).
- Boot nativo: ainda nunca testado no aparelho.
- Instalações antigas: imagens geradas antes do Mesa com X11, da correção da
  corrida do shell no boot ou das correções de reset e energia do sensor hub
  recebem essas mudanças com `tools/mesa-g78-x11.sh`,
  `tools/shell-fix/install-shell-fix.sh` e `tools/sensorhub/install-sensorhub.sh`,
  e depois um reinício (o driver do hub nunca é descarregado).
- Digital: os drivers do kernel compilam (qbt2000, tzdev), nada é instalado.
  O projeto t2s descobriu que o firmware EL3 a bloqueia no mesmo chip; veja
  [`FINGERPRINT-NOTES.md`](FINGERPRINT-NOTES.md).
- Microfone: ainda não funciona (a captura não recebe dados, também sem solução
  no port t2s).
