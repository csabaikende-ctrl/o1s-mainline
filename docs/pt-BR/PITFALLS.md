# Armadilhas

> 🇺🇸 [English](../PITFALLS.md)

Lições selecionadas e pegadinhas não óbvias de hardware/bring-up no `o1s` (SM-G991B).

## O host xHCI do DWC3 trava atrás de hubs USB 2.0
- **Sintoma:** Hubs USB 2.0 high-speed são enumerados (`usb 1-1`), mas endereçar um dispositivo HID full-speed ligado a eles (`usb 1-1.1`) trava por 10 segundos e derruba o controlador host (`xHCI host not responding to stop endpoint command`, `HC died; cleaning up`).
- **Causa:** Falta o `snps,quirk-frame-length-adjustment = <0x20>` original do DWC3 do Exynos 2100 (além das quirks `u1u2_exitfail`, `ux_exit_in_px` e `elastic_buf_mode`) em `usb@10e00000`, o que desregula o tempo dos microframes nas transações divididas HS para FS.
- **Prevenção:** Mantenha as quirks originais do DWC3 no `kernel/dts/exynos2100-o1s.dts` e confira se o `snps,quirk-frame-length-adjustment` está na DTB compilada pelo `tools/build.sh`.

## Flips de scanout substituídos não podem disparar o evento de conclusão cedo
- **Sintoma:** A tela inteira pisca em preto quando uma janela que redesenha muito força recomposições (e a metade de baixo pisca ao arrastar janelas).
- **Causa:** Disparar o evento de conclusão de um flip pendente para um buffer que nunca foi exibido corrompe o controle de dano por idade de buffer do mutter.
- **Prevenção:** Enfileire os flips que substituem outros para serem aplicados quando o flip pendente terminar (projeto original `522fe41`, veja `docs/UPSTREAM.md` 3.1); só conclua um evento quando o buffer dele for de fato programado, ou no descarte/desligamento como último recurso.

## Trocas de frequência no Exynos 2100
- **Sintoma (porte 7.3):** Erros fatais da JVM e segfaults do `gnome-shell` com governors de cpufreq dinâmicos; frequências fixas eram estáveis.
- **Causa:** As transições de DVFS do ACPM eram feitas de forma assíncrona, sem tempo de estabilização suficiente (descoberta do projeto original, 2026-12-10).
- **Prevenção:** O porte 7.4 usa o caminho síncrono do DVFS v4 do ACPM com `schedutil`. Trocas frequentes demais deixavam a interface engasgada, então o `rate_limit_us` sobe para 50 ms por policy (`tools/test-dvfs.sh enable`). Observe o `stats/total_trans` se os engasgos voltarem. Veja `docs/UPSTREAM.md` 3.7 e 3.12.

## Drivers copiados pelo `build.sh` sobrescrevem o patch da árvore sem avisar
- **Sintoma:** Uma correção de driver aplicada só no `kernel/patches/0100-t2s-intree.patch` não tem efeito no kernel compilado.
- **Causa:** O `tools/build.sh` copia vários arquivos de `kernel/drivers/**` para a árvore depois de aplicar os patches; as cópias vencem.
- **Prevenção:** Edite a cópia em `kernel/drivers/` (ou tire o passo de cópia daquele arquivo) e recompile; a variante com step-worker do cpufreq no projeto original é código morto exatamente por isso (`docs/UPSTREAM.md` 3.7).

## O `serial-getty@ttyGS0` bloqueia a troca de papel do DWC3 de `device` para `host`
- **Sintoma:** Escrever `host` em `/sys/class/usb_role/10e00000.usb-role-switch/role` trava o `__dwc3_set_mode` dentro do `gserial_free_port`.
- **Causa:** O `serial-getty@ttyGS0.service` mantém o `/dev/ttyGS0` aberto, impedindo o `dwc3_gadget_exit` de desmontar o `g_cdc`.
- **Prevenção:** Sempre pare o `serial-getty@ttyGS0.service` antes de trocar o papel USB de `device` para `host`.

## Ler o debugfs ou `/sys/bbd/*` no Android original reinicia o aparelho
- **Sintoma:** O aparelho reinicia na hora ao capturar dados do sensor hub ou de clocks na Lineage/Miku-Picked UI.
- **Causa:** O kernel da Samsung tem CFI; vários nós do debugfs e os arquivos sysfs do `bbd` disparam uma falha de CFI e um panic.
- **Prevenção:** No original, nunca leia o debugfs e nunca leia nem escreva `/sys/bbd/*`. Os scripts de captura (`tools/capture-stock-sensorhub.sh`, `tools/fingerprint/pull-stock-tee.sh`) evitam os dois.

## Nunca descarregue o driver do sensor hub
- **Sintoma:** `rmmod broadcom_sensorhub` trava o kernel.
- **Causa:** O caminho de remoção do driver trava (o driver da Samsung nunca foi feito para ser descarregado).
- **Prevenção:** Reinicie o `o1s-sensorhub.service` ou o aparelho. O firmware do hub precisa bater com o runtime `lhd` original (CRC 220, tamanho 387535).

## Um Mesa só com Wayland manda os apps X11 para renderização por software
- **Sintoma:** Steam, Luanti no XWayland e outros apps X11 rodam a poucos fps.
- **Causa:** O Mesa da G78 em `/opt/mesa-g78` foi compilado com `-Dplatforms=wayland -Dglx=disabled`, então os clientes XWayland caíam no llvmpipe.
- **Prevenção:** Compile com `-Dplatforms=x11,wayland -Dglx=dri` (`tools/add-mesa-g78.sh`, `tools/mesa-g78-x11.sh`).

## Clocks de periféricos sem um driver de CMU
- **Sintoma:** O primeiro acesso a um registrador de um periférico trava ou gera um SError.
- **Causa:** O mainline não tem driver de CMU do Exynos 2100. Blocos atrás de um Q-channel em modo manual (ENABLE=0, CLOCK_REQ=0) ficam sem clock; o CAL da Samsung liga o CLOCK_REQ antes de usar.
- **Prevenção:** Procure o registrador `QCH_CON_*` do bloco no `cmucal-sfr.c` original e ligue o CLOCK_REQ cedo, como foi feito para os SysMMUs de áudio e de tela e para o PWM da vibração (`exynos-s2mpu.c`).

## Nunca escreva o registrador `SW_CONF` do USI2
- **Sintoma:** Todo o barramento trava.
- **Causa:** O USI2/SPI2 (barramento do sensor de digital) é protegido pelo TZASC (descoberta do t2s).
- **Prevenção:** Não mexa no USI2; a digital está bloqueada de qualquer forma ([`FINGERPRINT-NOTES.md`](FINGERPRINT-NOTES.md)).

## Não mude a imagem raiz base enquanto existir um overlay do tether
- **Sintoma:** A raiz tethered fica corrompida.
- **Causa:** O `artifacts/tether-overlay.qcow2` guarda só os blocos alterados por cima do `rootfs-o1s.img`; mudar a base por baixo dele quebra o overlay.
- **Prevenção:** Mude o sistema em uso pelo aparelho (ou pelo QEMU com o overlay) e só leia a imagem base (`debugfs`, `qemu-img convert -U`).
