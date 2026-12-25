# Patch do Mesa

> 🇺🇸 [English](README.md)

O `patch_mesa_g78.py` adiciona a Mali-G78 do Samsung Exynos 2100 (GPU_PROD_ID
0x9202, PAN_PROD_ID(9,2,2)) à tabela de modelos do Panfrost no Mesa
(`src/panfrost/model/pan_model.c`). Desenvolvido sobre o Mesa 26.2.4 e usado
com o Mesa 26.3.2.

## Como o porte o usa

O `tools/add-mesa-g78.sh` compila um Mesa 26.3.2 com o patch dentro da imagem
raiz e o instala em `/opt/mesa-g78`:

- Drivers Gallium `panfrost,llvmpipe`, plataformas `x11,wayland`,
  `-Dglx=dri`. O suporte a X11 importa: um build só com Wayland mandava os apps
  XWayland (Steam, muitos jogos) para renderização por software.
- O `/etc/environment.d/30-mesa-g78.conf` aponta os apps para ele.
- Num aparelho que já tem o build antigo só com Wayland, rode
  `tools/mesa-g78-x11.sh` para recompilá-lo com suporte a X11.

O Vulkan (PanVK para Bifrost v9) é compilado à parte pelo
`tools/build-panvk-v9.sh` e usado por app com `panvk-run <app>`.

## Usando o patch à mão

Na raiz do seu checkout do Mesa:

```sh
python3 /caminho/para/o1s-mainline/mesa/patch_mesa_g78.py
# depois compile o Mesa para arm64 (Panfrost) como de costume, por exemplo:
# meson setup build -Dplatforms=x11,wayland -Dglx=dri -Dgallium-drivers=panfrost,llvmpipe
# ninja -C build
```

O script faz backup do `pan_model.c` em `pan_model.c.pre-g78`, se recusa a
rodar duas vezes e exige que a linha âncora da G610 seja única. Se ele sair
com "anchor not unique", sua versão do Mesa é diferente demais. Os tamanhos e
taxas do tilebuffer na entrada da G78 foram copiados do modelo G57 e não foram
verificados para a G78 (veja o comentário no script).

Só este patch fica no repositório; a árvore completa do Mesa não é incluída.
