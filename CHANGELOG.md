# Changelog

## 1.3.0 — 2026-12-13
- Projeto renomeado para **Gil Studio** (antigo Studio Flow), repositório `gil-studio`
- A webcam passa a ser aberta pelo caminho fixo `/dev/v4l/by-id`, então não quebra ao reconectar a câmera
- Matting: o buffer da câmera não corta mais o fps pela metade
- `iniciar-estudio.sh`: nova opção `--sem-ia` para abrir só o OBS
- Novo **modo gravação** nos iniciadores (`iniciar-estudio.sh` e o novo `iniciar-estudio.bat` para Windows): energia em alto desempenho, notificações sem balão, sem descanso de tela, NVIDIA em desempenho máximo e webcam com fps fixo. Tudo volta ao normal quando o OBS fecha, sem pedir senha. Desliga com `--sem-otimizar`
- Novo **selo animado** na tela cheia: pílula com o seu @, etiqueta "Segue aí!" e mãozinha apontando para o @. Seu @, a chamada, o tempo na tela e o liga/desliga ficam no painel do script, com o botão "Testar selo agora"
- As teclas de layout voltam sozinhas para a cena principal (antes a saída ficava preta se o OBS estivesse em outra cena)
- Extra: `extras/dynamic-boost-linux.sh` liga o Dynamic Boost da NVIDIA em notebooks no Linux (ex.: RTX 3060 Laptop de 115 W para 130 W), e desfaz sozinho se o notebook não suportar
- Voz profissional: novo portão de ruído depois da redução de ruído, para silenciar ventilador e ar-condicionado entre as frases

## 1.2.2 — 2026-12-09
- Matting: novo modo **original** (tecla M ou `--modo original`): a câmera passa sem remover o fundo e sem rodar o modelo, para ficar mais rápido ou comparar

## 1.2.1 — 2026-12-01
- Matting: a escolha automática da webcam prefere a câmera USB externa à embutida do notebook
- Matting: ao fechar, salva só as escolhas da prévia e não apaga ajustes feitos no config.json
- Nome da câmera virtual corrigido ("Gil Studio Cam")

## 1.2.0 — 2026-11-30
- Nova identidade visual: logo e ícones do Gil Studio (PNG de 16 a 512 px e .ico para Windows)
- Fundos separados: cenário e atrás da pessoa, escolhidos no painel do OBS (5 fundos de tecnologia inclusos ou imagem própria)
- Desfoque e escurecer o fundo atrás da pessoa (no OBS e pelas teclas D e S no Matting)
- Instalador Linux completo: copia para ~/gil-studio, detecta a webcam, registra o script e monta o cenário sozinho ao abrir o OBS
- Atalho "Gil Studio Estúdio": abre o Matting e o OBS na placa NVIDIA
- O instalador do Matting já troca a webcam do OBS para a Gil Studio Cam

## 1.1.1 — 2026-11-30
- Corrige o fechamento do OBS ao abrir Ferramentas → Scripts no Linux: a interface não usa mais emojis, que travam o Qt 6.4 com a fonte de emojis coloridos nova

## 1.1.0 — 2026-11-30
- Novo: **Gil Studio Matting**, remoção de fundo de alta qualidade com Robust Video Matting na GPU, entregue por câmera virtual (Windows e Linux)
- Modos fundo / verde / desfoque / cor, troca de fundo pela tecla F, ajuste de borda
- Instaladores `instalar-matting-linux.sh` (com v4l2loopback) e `instalar-matting-windows.bat`
- Script: opção para usar o plugin do OBS ou o Gil Studio Matting
- Suporte ao plugin Live Background Removal Lite

## 1.0.1 — 2026-11-30
- Corrige fechamento do OBS ao abrir Ferramentas → Scripts (painel sem grupos)
- Instalador Linux detecta sozinho se o OBS Flatpak é system ou user

## 1.0.0 — 2026-11-30
- Layouts animados: 4 cantos, centro inferior, tela cheia, lado a lado (esq./dir.), só a tela
- Formatos da câmera: círculo, quadrado e retângulo (troca animada), cantos arredondados e borda
- Zoom que segue o mouse (Windows, Linux X11; macOS experimental)
- Atalhos padrão no teclado numérico
- Botão "Montar cenário completo" com remoção de fundo e imagem de tecnologia
- Botão "Voz profissional" (redução de ruído RNNoise, compressor e limitador)
- Dois fundos de tecnologia inclusos (azul e laranja)
