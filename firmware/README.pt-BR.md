# Firmware (SM-G991B / o1s)

> 🇺🇸 [English](README.md)

Nenhum blob proprietário é distribuído neste repositório. Eles vêm do seu
próprio aparelho ou da sua própria cópia dos arquivos vendor originais. O
`tools/build-rootfs.sh` os lê de `FW_DIR` (padrão:
`../sources/proprietary_vendor_samsung_o1s/proprietary/vendor/firmware`).

| Arquivo(s) original(is) (`/vendor/firmware/`) | Necessário para | Instalado como (`/usr/lib/firmware/`) |
| --- | --- | --- |
| `bcmdhd_sta.bin_b1`, `bcmdhd_clm.blob`, `nvram.txt_CS01_semco_b1` | Wi-Fi BCM4375B1 | `brcm/brcmfmac43752-pcie.samsung,o1s.{bin,clm_blob,txt}` |
| `bcm4375B1_semco_sem.hcd` | Bluetooth BCM4375B1 | `brcm/BCM4375B1.hcd` (+ links `BCM.hcd`) |
| `y792_o1.bin` | Touchscreen SLSI | `y792_o1.bin` |
| `calliope_sram.bin`, `calliope_dram.bin`, `calliope_sram_2.bin`, `calliope_dram_2.bin` | DSP de áudio ABOX (os dois núcleos) | mesmos nomes |

O `tools/build.sh` também embute os quatro arquivos `calliope_*.bin` no kernel
quando você os copia para esta pasta (`firmware/`). Sem eles o kernel compila
mesmo assim, e o driver de áudio os carrega da imagem raiz.

O sensor hub precisa do daemon `lhd` da Samsung e das bibliotecas Android dele,
das partições vendor/system originais (`lhd`, `linker64`, `lib64/*.so`,
`lhd.conf`). Eles são reunidos em `artifacts/android-lhd-root/` e instalados em
`/opt/lhd-root` pelo `tools/sensorhub/install-sensorhub.sh`. O patch de
firmware do hub embutido no driver do kernel precisa bater com esse `lhd`
(CRC 220, tamanho 387535).

Não faça commit de nenhum binário de firmware, arquivo NVRAM ou biblioteca
Android. O `.gitignore` exclui os tipos de arquivo de firmware e a pasta
`artifacts/` inteira.
