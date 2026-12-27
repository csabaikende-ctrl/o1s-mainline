# Status do projeto

> 🇺🇸 [English](../STATUS.md)

## Estado atual (2026-12-25)
O Linux mainline `7.4.0-o1s4+` inicia no Samsung Galaxy S21 (`SM-G991B`, `o1s`) pela partição
RECOVERY (Volume Up + Power), então o Android continua no `BOOT` e segue funcionando. O sistema
de arquivos raiz é servido pelo PC pelo USB (tethered, `tools/tether-root.sh`) ou é uma imagem
loop no userdata do Android (nativo, instalado pelo app S21 Linux Helper). O aparelho roda Arch
Linux ARM com o shell Denial Mobile.

### Testado no aparelho
- Tela a 120 Hz, toque, luz de fundo
- GPU: Panfrost na Mali-G78 com o Mesa corrigido para a G78 (OpenGL ES 3.1); apps X11 também a
  usam depois do rebuild do Mesa com X11
- Vulkan (experimental): PanVK para Bifrost v9, por app com `panvk-run`
- Wi-Fi e Bluetooth (endereço Bluetooth próprio de cada aparelho, a partir do número de série)
- Controle Xbox sem fio por Bluetooth (modelo 1708): funciona no Big Picture do Steam com `tools/controller/install-hid-microsoft.sh`, que corrige o descritor HID cortado incluindo a vibração (testado em 27/12/2026)
- Alto-falantes (os dois amplificadores)
- Sensor hub: rotação automática, brilho automático, proximidade
- Bateria, carregamento, limitação térmica (`o1s-thermald`)
- Apps Android e Google Play (Droidloom), Steam (cliente nativo ARM64, Big Picture)
- Acesso remoto: SSH pelo USB ou Tailscale. O wayvnc só funciona na sessão Phosh: no Denial ele sai ao iniciar ("Virtual Pointer protocol not supported by compositor") e reinicia em loop
- Reiniciar para o Android pela grade de apps (testado em 27/12/2026); modo download com `o1s-reboot download` (nó `reboot-mode` na DT)
- Vibração: háptico MAX77705 pelo PWM do Exynos, com o gate de clock do PWM no PERIC0 ligado no
  boot ([`VIBRATOR.md`](VIBRATOR.md); confirmado com `tools/haptics/test-vibrator.sh` em 26/12/2026)

### Compilado, ainda não testado no aparelho
- Instalação nativa completa numa ROM sem criptografia de metadados (testada só num emulador e
  no QEMU, veja [`USER-GUIDE.md`](USER-GUIDE.md))
- Scripts de limite de carga e de sonda da câmera em `tools/charging/` e `tools/camera/`
- Lado do kernel da digital (qbt2000 e TEEGRIS `tzdev` só compilam; veja Bloqueios)

### Ainda não funciona
- Microfone (parado no projeto original também: a captura não recebe dados, com `ERROR_OF_MIC`)
- Câmeras
- Modem: chamadas, SMS, dados móveis

## Bloqueios
- O hipervisor EL2 original da Samsung reserva ~1,42 GiB de RAM (`el2_earlymem`) e impede o KVM.
- Digital: no mesmo chip, o projeto t2s descobriu que os TAs do TEEGRIS carregados de arquivo
  são rejeitados pela checagem ACSD do EL3 e que o barramento SPI da digital é protegido pelo
  TZASC ([`FINGERPRINT-NOTES.md`](FINGERPRINT-NOTES.md)).
- A instalação nativa precisa de uma build da Miku-Picked UI com
  `EXYNOS2100_METADATA_ENCRYPTION=false` ([`ROM.md`](ROM.md)); trocar entre builds com e sem
  criptografia apaga os dados.

## Próximos passos
- Rodar de novo o build do Mesa com X11 no aparelho (`tools/mesa-g78-x11.sh`) e depois refazer a
  imagem nativa.
- Puxar os arquivos do TEE original, só leitura, com o aparelho no Android
  (`tools/fingerprint/pull-stock-tee.sh`), só para pesquisa.
- Gerar a imagem de release (`tools/make-release-image.sh`) quando tudo acima estiver pronto.

## Histórico
As seções abaixo são os registros do porte anterior, o 7.3, que iniciava pelo `BOOT` com GNOME.
Elas ficam como referência e estão desatualizadas.

### Registros de verificação (porte 7.3)
| Sistema | Commit | Verificações | Resultado |
| --- | --- | --- | --- |
| Host Arch Linux (`x86_64`) | `265474a` | `bash -n tools/build.sh`, `python3 -m py_compile bootloader/pack.py`, kernel `Image`, `exynos2100-o1s.dtb`, `boot-o1s-mainline.img` | Passou |
| Galaxy S21 (`SM-G991B`, `aarch64`) | `265474a` | Boot nativo pelo UFS `/dev/sda34`, touchscreen (`sec_touchscreen`), Wi-Fi (`wlp1s0`), Bluetooth (`hci0`), GDM/GNOME ativos | Passou |
| Host Windows (só docs) | `522da0f` | `git diff --check`, checagem dos links internos, comparação de blobs/commits do projeto original para o `docs/UPSTREAM.md` | Passou |
| Galaxy S21 (`SM-G991B`, `aarch64`) | `205fc56` | Instalação headless aplicada no aparelho; reboot verificado (`gdm` inativo, watcher ativo, luz de fundo 0, vtcon desvinculado, SSH no ar). A simulação de DP forçado foi abortada: o mutter travou/caiu sem um monitor real; teste com monitor físico pendente (#8) | Passou (headless), DP pendente |
| Host Windows (só docs) | `308ffad` | `git diff --check`, checagem dos links internos, auditoria commit a commit do projeto original `f473778..9fa628b` (áudio, DVFS/GPU, NFC/TEE, câmera/modem/desligamento, divergência por arquivo) com conferências locais | Passou |
| Arch Linux (`x86_64`) no WSL (branch `beta`) | `f9f72f9` (#10) | Harness completo do `tools/build.sh` na árvore fixada `e767a4ea` (imagem original falsa + firmware de mentira, só compilação): `Image`, módulos (incl. `t2s_poweroff`), DTB, imagem de boot empacotada | Passou (base de compilação) |
| Arch Linux (`x86_64`) no WSL (branch `beta`) | `dfab44a` (#5/#6/#7/#11/#12) | Mesmo harness com todos os patches beta (`0001`-`0008`, `0099`, `0100`, `0101`, `0200`, `0300`-`0303`), checagens de config (`schedutil`, devfreq da GPU, ABOX desligado, módulos de áudio), checagens da DTB (quirk do DWC3); `Image` sha256 `39152f0c…` | Passou (só compilação; imagem original/firmware falsos — recompilar com a imagem de referência real antes de gravar) |
| Arch Linux (`x86_64`) no WSL (branch `beta`) | `27a703e` (correções da revisão antes do merge) | Mesmo harness após as correções da revisão (gate do fw-hook, mudança do ramoops, QCH em `late_initcall` + checagem do SYSPOWER, PA do SLOG, checagem de NULL no vts-slif, restauração CRLF do BBD, correções do pushroot/gpu-profile); `Image` sha256 `79435522…` | Passou (só compilação; imagem original/firmware falsos) |
| Arch Linux (`x86_64`) no WSL (branch `beta`) | `7a66259` (final antes do merge) | Mesmo harness após a correção da realocação do pstore no stub (ramoops `0x9a000000`) e a terceira revisão limpa; `Image` sha256 `19beabc2…`, DTB inalterada `456474d5…` | Passou (só compilação; imagem original/firmware falsos) |

### Próximos passos na época
- Validar o branch `beta` no aparelho (aparelho indisponível na época): recompilar no host Arch com a imagem de boot original real e os firmwares, gravar só o `boot` e rodar cada lista de aceitação — #10 desligamento com/sem VBUS, #5 strobe/fdinfo/devfreq sob carga/ZRAM + reteste do hub (#3), #6 primeiro boot só com tela e depois teste longo com frequência fixa/`schedutil` antes de ligar `live_dvfs=1`, #11 os dois amplificadores (conferir o banco do `abox_rmem` na DTB original antes de gravar), #12 DEV_UP limpo + leitura de tag real, #7 Wi-Fi/BT em instalação nova + convergência do instalador. Depois, fazer o merge do `beta` no `main` e fechar #5/#6/#7/#10/#11/#12.
- Verificar o modo headless com um monitor DP/HDMI físico (#8): o GNOME precisa subir na tela externa com o painel do aparelho apagado; o DP-out no `o1s` ainda não foi confirmado no hardware. Aumentar também o intervalo de nova tentativa do GDM no watcher: a simulação de DP forçado deixou o mutter reiniciando sem parar (sem monitor do outro lado) e travou jobs do D-Bus por minutos.
- Melhorias opcionais ainda não feitas: porte do carregamento rápido com PDO fixo do MUIC (`UPSTREAM.md` 3.15), compilar o `nvtop` a partir de patch (Fase 5), incluir os `.ko`/polld compilados no tarball de provisionamento em vez do passo de cópia do `pushroot` (polimento do #7).

### Bloqueios na época
- O hipervisor EL2 original da Samsung reserva ~1,42 GiB de RAM (`el2_earlymem`) e impede o KVM (containers por namespaces/cgroups funcionam).
- Alto-falantes ABOX internos: pilha AP-direct portada no `beta` (#11, só compilação verificada); validação no aparelho pendente, e a mudança do `abox_rmem` para o banco baixo precisa ser conferida na DTB original ao vivo antes de gravar. O microfone interno continua parado no projeto original. Enquanto isso, Bluetooth A2DP e áudio USB funcionam.
- DVFS da CPU: `schedutil` síncrono v4 portado no `beta` (#6), mas sai só com tela (`live_dvfs=0`) até o teste longo no aparelho validar as temperaturas; ligar `live_dvfs=1` é um commit pós-validação. Nenhum limite térmico está ligado ao cpufreq/devfreq em nenhuma das árvores.
- NFC PN547: correção completa portada no `beta` (#12, só compilação verificada); validação no aparelho (DEV_UP limpo, sem NTF de PLL destravado, tag real) pendente.
- `CONFIG_USER_NS` está ausente, então serviços com `PrivateUsers=` não iniciam (`colord`, `upower` atualmente `failed`); `CONFIG_CGROUP_PIDS` está ausente (`pids.max` ignorado pelo systemd).
