# Mudanças na Miku-Picked UI (Android 16) para o helper

> 🇺🇸 [English](../ROM.md)

O lado da ROM do S21 Linux Helper fica nos branches `picked-16` de dois forks
de árvores de dispositivo:

| Caminho do repositório na árvore da ROM | Branch |
|---|---|
| `device/samsung/o1s` | [csabaikende-ctrl/android_device_samsung_o1s @ picked-16](https://github.com/csabaikende-ctrl/android_device_samsung_o1s/tree/picked-16) |
| `device/samsung/universal2100-common` | [csabaikende-ctrl/android_device_samsung_universal2100-common @ picked-16](https://github.com/csabaikende-ctrl/android_device_samsung_universal2100-common/tree/picked-16) |

- **o1s:** adiciona o `S21LinuxHelper`, seu serviço com root, o init rc, as
  permissões privapp, a política SELinux e `ro.o1s.linux_helper=1`.
- **universal2100-common:** adiciona o `EXYNOS2100_METADATA_ENCRYPTION`. O
  padrão é `true`, que não muda nada. Compile com
  `export EXYNOS2100_METADATA_ENCRYPTION=false` para tirar a camada de
  metadados do disco inteiro (a criptografia por arquivo continua), que o Linux
  no userdata precisa. Trocar entre os dois exige formatar os dados.

As fontes do app ficam em `helper-app/`. O `helper-app/sync-to-rom.sh` as copia
para uma árvore da ROM.
