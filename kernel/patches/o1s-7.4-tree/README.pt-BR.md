# Mudanças na árvore do kernel (Linux 7.4)

> 🇺🇸 [English](README.md)

O kernel usado nos builds do o1s é o Linux v7.4 mais estes patches. Aplique-os
em ordem num checkout limpo do `v7.4`:

O jeito fácil: na raiz do repositório, rode `tools/apply-kernel-patches.sh`
sobre um `git clone --depth 1 --branch v7.4` novo do Linux em `linux/`. Ele não
precisa de identidade do git e se recupera de uma tentativa anterior que falhou.
Na mão:

```bash
git checkout v7.4
git am --keep-cr 000*.patch   # --keep-cr: alguns headers do sensor hub têm linhas CRLF
git apply 9999-o1s-working-tree.patch
```

- `0001`..`0009`: o porte como está commitado na árvore do kernel. O `0001`
  traz os drivers, a DTS e a config da pasta `kernel/` deste repositório.
- `9999-o1s-working-tree.patch`: trabalho posterior, ainda não commitado:
  - driver do sensor hub da Samsung (SSP/BBD) com as correções do 7.4 e a
    retenção do vdd_mcu_1p8
  - driver de digital qbt2000 e tzdev (TEEGRIS), compilados só fora da árvore
  - limite de duty do háptico MAX77705 e a correção do clock do PWM no PERIC0
    (`exynos-s2mpu.c`)
  - a DTS atual (nós da vibração e do TEEGRIS) na cópia dentro da árvore; o
    build em si usa `kernel/dts/exynos2100-o1s.dts`
  - as pequenas correções restantes

Os módulos fora da árvore compilam com:

```bash
make ARCH=arm64 LLVM=1 M=drivers/fingerprint modules
make ARCH=arm64 LLVM=1 M=drivers/misc/tzdev modules
```
