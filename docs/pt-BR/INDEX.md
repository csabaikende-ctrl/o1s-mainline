# Índice da documentação

[English](../INDEX.md)

- [`USER-GUIDE.md`](USER-GUIDE.md): como iniciar, instalar, usar e remover o Linux no aparelho (slot recovery, tethered e nativo, app helper).
- [`WSL.md`](WSL.md): compilar e usar as ferramentas no Windows pelo WSL2, com o usbipd-win para o boot tethered.
- [`WINDOWS.md`](WINDOWS.md): o boot tethered e os comandos do aparelho direto no Windows, sem WSL.
- [`STATUS.md`](STATUS.md): o que funciona, o que está compilado mas não testado, bloqueios e próximos passos.
- [`ARCHITECTURE.md`](ARCHITECTURE.md): fluxo de boot (slot recovery, raízes tethered e nativa), organização do repositório e fatos importantes do hardware.
- [`PITFALLS.md`](PITFALLS.md): armadilhas do bring-up do hardware, suas causas e como evitá-las.
- [`ROM.md`](ROM.md): as branches da árvore de dispositivo da Miku-Picked UI para o app helper e a opção de criptografia.
- [`VIBRATOR.md`](VIBRATOR.md): o háptico MAX77705 pelo PWM do Exynos, testes e solução de problemas.
- [`FINGERPRINT-NOTES.md`](FINGERPRINT-NOTES.md): o bloqueio no EL3 e os ports do qbt2000 e do tzdev do TEEGRIS (só compilação).
- [`../MODEM.md`](../MODEM.md): plano do port do modem Shannon e mapa do hardware (só em inglês).
- [`../UPSTREAM.md`](../UPSTREAM.md): catálogo do trabalho do projeto original `t2s-mainline-linux`, por subsistema, com o plano de port (só em inglês).

Em outras partes do repositório:
- [`../../README.pt-BR.md`](../../README.pt-BR.md): apresentação do projeto.
- [`../../firmware/README.pt-BR.md`](../../firmware/README.pt-BR.md): firmwares e arquivos de runtime originais de que a imagem precisa (nenhum no repositório).
- [`../../mesa/README.pt-BR.md`](../../mesa/README.pt-BR.md): o patch do Mesa para a Mali-G78 e como a imagem compila o Mesa.
- [`../../kernel/patches/o1s-7.4-tree/README.pt-BR.md`](../../kernel/patches/o1s-7.4-tree/README.pt-BR.md): como aplicar os patches do kernel.
- [`../../CHANGELOG.pt-BR.md`](../../CHANGELOG.pt-BR.md): registro de mudanças.
