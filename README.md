# ups-modo-bateria

Script PowerShell para Windows que monitora um nobreak **Ragtech** pela API local do
**Supervise 8** e, assim que o Supervise informa uma queda de energia, coloca o PC em
modo de economia, mesmo com um jogo aberto. Em seguida oferece hibernar o PC com um botão
ou uma tecla de atalho. Quando a energia volta, tudo retorna às configurações normais.

## Como funciona

O script lê a tensão de entrada do nobreak a cada 50 ms (configurável). Abaixo de
`tensaoMinimaRede` (padrão: 90 V) ele entra no **modo bateria**; quando a tensão volta,
retorna ao **modo rede**.

O Supervise atualiza os dados do nobreak a cada 3 s, e isso não é configurável. Por isso a
queda chega ao script até 3 s depois de acontecer (1,5 s em média); a parte do script
nesse atraso é de no máximo uns 50 ms.

### Modo bateria (queda de energia)

Aplicado na hora, sem nenhuma leitura prévia:

1. **Limite de FPS** no RivaTuner Statistics Server (perfil Global). Vale na hora,
   inclusive em jogos já abertos.
2. **Perfil do MSI Afterburner** de economia para a placa de vídeo.
3. **Brilho do monitor** reduzido via DDC/CI.
4. **Esquema de energia** "Economia de energia" do Windows (CPU no mínimo).
5. **Janela "Hibernar agora"**, exibida por cima das outras janelas sem tirar o foco do
   jogo. Enquanto ela está aberta, o atalho configurado (padrão: `Pause`) hiberna o PC de
   qualquer lugar, inclusive dentro do jogo. Antes de hibernar, o script ativa o esquema
   "Alto desempenho" (a hibernação compacta a memória usando a CPU) e fecha à força os
   programas configurados (padrão: Google Chrome; o arquivo de exemplo também inclui o
   Microsoft Edge) para gravar menos memória no disco.

As ações 1 a 4 começam ao mesmo tempo, em segundo plano, e a janela de hibernação aparece
quando as quatro terminam, com sucesso ou não. O script espera no máximo 2 s
(configurável) pela confirmação do MSI Afterburner, que normalmente chega em menos de
1 s; depois disso a janela aparece e o MSI Afterburner continua aplicando o perfil sozinho.

Na inicialização, o script prepara o código dessas ações e o disparo do MSI Afterburner,
para a primeira queda não pagar o custo da primeira chamada.

Ao ligar o PC hibernado, o script espera 1 minuto (configurável) e reaplica o modo do
momento. A espera existe porque, logo depois de ligar, o Supervise ainda devolve os dados
de antes de hibernar e fica alguns segundos sem responder, e o monitor, ainda acordando,
ignora o brilho enviado. Se a queda continua, o script aplica de novo o modo bateria
inteiro, com a janela e o atalho (antes de hibernar o esquema foi trocado, e o monitor
volta ao próprio brilho ao acordar). Se a energia já voltou, aplica o modo rede.

### Modo rede (energia restabelecida)

Tudo volta às configurações do modo rede definidas no arquivo de configuração, inclusive o
brilho do monitor e o esquema de energia. As ações também rodam ao mesmo tempo; antes de
alterar, cada uma lê o estado atual e só muda o que estiver diferente. A janela de
hibernação fecha sozinha.

Para o MSI Afterburner, que não informa qual perfil está ativo, o script confere se o perfil
do modo rede já está aplicado: lê os valores que o MSI Afterburner tem aplicados na placa
(limite de potência, offset de clock da memória, aumento de tensão e curva VF do núcleo,
publicados por ele numa memória compartilhada enquanto está aberto) e compara com os mesmos
campos desse perfil no arquivo de perfis dele (`Profiles\VEN_10DE*.cfg`). Só deixa de enviar
o perfil quando tudo bate; se algo for diferente ou não der para conferir (MSI Afterburner
fechado, por exemplo), envia o perfil.

Com energia normal, o script não fica relendo brilho, esquema de energia ou limite de FPS:
a única leitura contínua é a do nobreak. Para mudar os valores normais, altere o arquivo
de configuração.

### Na inicialização

Com energia normal, o script aplica as configurações do modo rede, pulando o que já
estiver correto. Assim o PC não fica preso no modo economia se foi desligado durante uma
queda.

## Requisitos

- Windows com Windows PowerShell 5.1 (`powershell.exe`, já incluso no sistema).
- Execução **como administrador** (o MSI Afterburner e o RivaTuner Statistics Server
  exigem).
- Nobreak Ragtech com o **Supervise 8** rodando no PC (API local em
  `http://127.0.0.1:4470`).

Recursos opcionais (cada um pode ser desligado no arquivo de configuração):

| Recurso | Requisito |
| --- | --- |
| Limite de FPS | RivaTuner Statistics Server instalado |
| Troca de perfil da placa de vídeo | MSI Afterburner com os perfis salvos (ex.: 1 = normal, 2 = economia) |
| Conferência do perfil do modo rede no MSI Afterburner | MSI Afterburner aberto, com placa NVIDIA (arquivo de perfis `VEN_10DE*.cfg`) |
| Brilho do monitor | Monitor com DDC/CI ligado |
| Janela de hibernação | Hibernação ativada no Windows (`powercfg /h on`) |

## Instalação

1. Clone o repositório (ou copie a pasta) para o PC.
2. Crie o seu arquivo de configuração a partir do exemplo:

   ```powershell
   Copy-Item ups_modo_bateria.example.json ups_modo_bateria.json
   ```

3. Em `ups_modo_bateria.json`, preencha `nobreak.deviceId`: abra o Supervise em
   <http://localhost:4470>, entre na página de monitoramento do nobreak e copie o ID que
   aparece no fim da URL.
4. Confira os GUIDs dos esquemas de energia com `powercfg /list` e ajuste os demais
   valores conforme o seu PC (perfis do MSI Afterburner, limites de FPS, brilho etc.).
5. Teste a leitura do nobreak e o modo bateria (veja [Uso](#uso)).

## Uso

Para iniciar manualmente, execute `iniciar_ups_modo_bateria.cmd`. Ele abre o script como
administrador e, se o script parar por erro, mantém a janela aberta até você pressionar
Enter. `Ctrl+C` encerra o monitoramento.

Também é possível chamar o script diretamente:

```powershell
powershell -ExecutionPolicy Bypass -File .\ups_modo_bateria.ps1 [opções]
```

| Opção | O que faz |
| --- | --- |
| *(nenhuma)* | Monitoramento contínuo do nobreak |
| `-Mostrar` | Mostra o JSON devolvido pela API do Supervise e sai (útil para conferir o `deviceId`) |
| `-Medir` | Mede a frequência com que o Supervise atualiza os dados (`Ctrl+C` para sair) |
| `-TestarEconomia` | Aplica o modo bateria sem o MSI Afterburner, espera Enter e volta ao normal. Clicar em "Hibernar agora" durante o teste hiberna o PC de verdade |
| `-Config <arquivo>` | Usa outro arquivo de configuração no lugar do `ups_modo_bateria.json` |
| `-PausarEmErro` | Espera Enter antes de fechar a janela se o script parar por erro (usado pelo `.cmd`; não use na tarefa agendada) |

Qualquer valor da configuração também pode ser passado na linha de comando (ex.:
`-FpsBateria 30`); veja a tabela em [Configuração](#configuração).

### Iniciar junto com o Windows

O ideal é agendar o script no **Agendador de Tarefas**:

1. Crie uma tarefa (não uma "tarefa básica") com:
   - **Geral:** "Executar somente quando o usuário estiver conectado" (a janela de
     hibernação e o atalho precisam da sessão do usuário) e "Executar com privilégios
     mais altos".
   - **Disparadores:** "Ao fazer logon" do seu usuário.
   - **Ações:** programa `powershell.exe` com os argumentos
     `-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\caminho\para\ups-modo-bateria\ups_modo_bateria.ps1"`.
   - **Condições:** desmarque "Iniciar a tarefa somente se o computador estiver ligado na
     rede elétrica" e "Parar se o computador alternar para energia da bateria". Se o
     Windows enxergar o nobreak como bateria, a tarefa seria encerrada justamente na
     queda de energia.
   - **Configurações:** desmarque "Interromper a tarefa se ela for executada por mais de".
2. Confira o funcionamento no log após o próximo logon.

## Configuração

As configurações ficam em `ups_modo_bateria.json`, na mesma pasta do script. Esse arquivo
é pessoal de cada PC e **não é versionado** (está no `.gitignore`). O arquivo versionado
`ups_modo_bateria.example.json` serve de modelo e traz explicações em cada seção.

- Chaves que começam com `_` são apenas explicações e são ignoradas.
- Parâmetros passados na linha de comando têm prioridade sobre o arquivo.
- Sem o arquivo, valem os valores padrão definidos no bloco `param()` do script, exceto o
  `nobreak.deviceId`: ele não tem valor padrão (para o ID do seu nobreak ficar só no
  arquivo não versionado), e o script para com uma mensagem de erro se ele não for
  informado no arquivo ou em `-DeviceId`.

| Chave no JSON | Parâmetro | Descrição |
| --- | --- | --- |
| `nobreak.deviceId` | `-DeviceId` | **Obrigatório.** ID do nobreak no Supervise (fim da URL da página do nobreak) |
| `nobreak.apiBase` | `-ApiBase` | Endereço base da API do Supervise |
| `nobreak.tensaoMinimaRede` | `-TensaoMinimaRede` | Abaixo desta tensão de entrada (V) entra no modo bateria |
| `nobreak.intervaloLeituraMs` | `-IntervaloMs` | Intervalo entre leituras (ms) |
| `nobreak.timeoutMs` | `-TimeoutMs` | Espera máxima por resposta da API (ms) |
| `nobreak.leiturasParaConfirmar` | `-LeiturasParaConfirmar` | Leituras iguais seguidas antes de trocar de modo |
| `rivaTunerStatisticsServer.ativo` | `-UsarRivaTunerStatisticsServer` | Liga/desliga o limite de FPS |
| `rivaTunerStatisticsServer.biblioteca` | `-RivaTunerStatisticsServerHooks` | Caminho do `RTSSHooks64.dll` |
| `rivaTunerStatisticsServer.modoRede.limiteFps` | `-FpsRede` | Limite de FPS com energia normal (0 = sem limite) |
| `rivaTunerStatisticsServer.modoBateria.limiteFps` | `-FpsBateria` | Limite de FPS na queda de energia |
| `msiAfterburner.ativo` | `-UsarMsiAfterburner` | Liga/desliga a troca de perfil |
| `msiAfterburner.executavel` | `-MsiAfterburner` | Caminho do `MSIAfterburner.exe` |
| `msiAfterburner.esperaConfirmacaoMs` | `-EsperaMsiAfterburnerMs` | Espera máxima (ms) pela confirmação da troca de perfil; a janela de hibernação espera por ela (padrão: 2000; 0 = não espera) |
| `msiAfterburner.modoRede.perfil` | `-PerfilRede` | Perfil (1 a 5) com energia normal |
| `msiAfterburner.modoBateria.perfil` | `-PerfilBateria` | Perfil (1 a 5) na queda de energia |
| `esquemaEnergia.ativo` | `-TrocarEsquema` | Liga/desliga a troca de esquema de energia |
| `esquemaEnergia.modoRede.esquema` | `-EsquemaRede` | GUID do esquema com energia normal |
| `esquemaEnergia.modoBateria.esquema` | `-EsquemaBateria` | GUID do esquema na queda de energia |
| `brilhoMonitor.ativo` | `-AjustarBrilho` | Liga/desliga o ajuste de brilho |
| `brilhoMonitor.modoRede.brilho` | `-BrilhoRede` | Brilho (0 a 100) com energia normal, aplicado ao iniciar e ao voltar da queda |
| `brilhoMonitor.modoBateria.brilho` | `-BrilhoBateria` | Brilho (0 a 100) na queda de energia |
| `hibernacao.ativo` | `-OferecerHibernacao` | Liga/desliga a janela "Hibernar agora" |
| `hibernacao.atalho` | `-AtalhoHibernacao` | Tecla que hiberna (ex.: `Pause`, `F12`, `Ctrl+Alt+H`; vazio = sem atalho) |
| `hibernacao.esperaAoRetomarSeg` | `-EsperaAoRetomarSeg` | Segundos de espera, ao ligar o PC hibernado pela janela, antes de voltar a ler o nobreak e reaplicar o modo do momento (padrão: 60; 0 = não espera) |
| `hibernacao.antesDeHibernar.esquemaEnergia` | `-EsquemaAntesDeHibernar` | GUID do esquema ativado antes de hibernar (vazio = não troca) |
| `hibernacao.antesDeHibernar.fecharProgramas` | `-FecharAntesDeHibernar` | Processos fechados à força antes de hibernar (padrão: `chrome`; o arquivo de exemplo também traz `msedge`, o Microsoft Edge; no parâmetro, separados por vírgula) |
| `inicializacao.aplicarModoRede` | `-AplicarRedeAoIniciar` | Aplica o modo rede ao iniciar com energia normal |
| `log.arquivo` | `-Log` | Pasta e nome base do log (vazio = pasta `logs` ao lado do script) |
| `log.mesesMantidos` | `-MesesLogMantidos` | Quantos arquivos mensais manter (0 = todos) |

GUIDs dos esquemas de energia padrão do Windows:

| Esquema | GUID |
| --- | --- |
| Economia de energia | `a1841308-3541-4fab-bc81-f71556f20b4a` |
| Equilibrado | `381b4222-f694-41f0-9685-ff5bb260df2e` |
| Alto desempenho | `8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c` |
| Desempenho máximo | `e9a42b02-d5df-448d-aa00-03f14749eb61` |

## Logs

O script grava um arquivo por mês na pasta `logs` (ex.: `logs\ups_modo_bateria_2026-12.log`)
e troca de arquivo sozinho na virada do mês. Por padrão nenhum log é apagado; use
`log.mesesMantidos` para manter só os meses mais recentes. O conteúdo da pasta `logs` não
é versionado.

Cada troca de modo registra, para cada ação, o momento em que ela terminou (contado a
partir da detecção da queda) e, entre parênteses, quanto tempo ela levou. Como as ações
rodam ao mesmo tempo, as linhas saem na ordem em que cada uma terminou. Exemplo (valores
ilustrativos, montados com as durações medidas em quedas reais):

```text
2026-12-17 21:44:33.880  === MODO BATERIA: QUEDA DE ENERGIA (entrada 0,00 V, bateria 100,21%, saida 62,00) ===
2026-12-17 21:44:33.886    [+    6 ms] MSI Afterburner: comando do perfil 2 enviado
2026-12-17 21:44:33.950    [+   70 ms] Brilho do monitor: 0 (64 ms)
2026-12-17 21:44:33.977    [+   97 ms] Esquema de energia: Economia de energia (91 ms)
2026-12-17 21:44:34.052    [+  172 ms] Limite de FPS (RivaTuner Statistics Server): 20 fps (166 ms)
2026-12-17 21:44:34.560    [+  680 ms] MSI Afterburner: perfil 2 aplicado (674 ms)
2026-12-17 21:44:34.578    [+  698 ms] Janela de hibernacao: exibida (atalho Pause) (17 ms)
2026-12-17 21:44:34.579    [+  699 ms] Modo bateria concluido
```

## Estrutura do projeto

```text
ups-modo-bateria/
├── ups_modo_bateria.ps1             # script principal
├── iniciar_ups_modo_bateria.cmd     # inicia o script como administrador
├── ups_modo_bateria.example.json    # configuração de exemplo (versionada)
├── ups_modo_bateria.json            # sua configuração (não versionada)
└── logs/                            # logs mensais (conteúdo não versionado)
```

## Licença

Domínio público, sob [The Unlicense](LICENSE).
