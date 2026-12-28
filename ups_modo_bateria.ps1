# ups_modo_bateria.ps1  (projeto ups-modo-bateria)
# Monitora o nobreak Ragtech pela API local do Supervise 8.
#
# Quando o nobreak entra no modo bateria, reduz o consumo do PC com quatro acoes
# que comecam ao mesmo tempo, em segundo plano, sem nenhuma leitura previa (o log
# mostra so o estado aplicado e o momento em que cada acao terminou):
#   1) limita o FPS dos jogos pelo RivaTuner Statistics Server, na hora, com o jogo aberto
#   2) troca o perfil do MSI Afterburner (placa de video em economia)
#   3) reduz o brilho do monitor (DDC/CI)
#   4) ativa o esquema de energia "Economia de energia" do Windows
# Quando as quatro terminam:
#   5) mostra a janela "Hibernar agora" (sem tirar o foco do jogo); enquanto ela
#      esta aberta, o atalho configurado (padrao: Pause) hiberna o PC de qualquer
#      lugar, inclusive dentro do jogo. Antes de hibernar, troca o esquema de
#      energia para "Alto desempenho" (a hibernacao compacta a memoria usando a
#      CPU) e fecha a forca os programas configurados (padrao: Google Chrome),
#      para gravar menos memoria no disco
# Quando a energia volta, tudo volta as configuracoes do modo rede, lendo antes
# cada item e alterando so o que estiver diferente, e a janela de hibernacao fecha.
# Ao voltar da hibernacao, espera 60 s (configuravel), para o Supervise voltar a
# mandar dados atuais e o monitor terminar de acordar, e reaplica o modo do
# momento: o modo bateria inteiro, com a janela, se a queda continua, ou o modo
# rede, se a energia voltou.
# Ao iniciar com energia normal, aplica as configuracoes do modo rede (para nao
# ficar preso no modo economia depois de desligar o PC durante uma queda),
# pulando o que ja estiver correto.
# O Supervise atualiza os dados do nobreak a cada 3 s; o script os le a cada 50 ms
# (configuravel), entao a queda e percebida logo depois da atualizacao seguinte.
#
# Configuracoes: arquivo ups_modo_bateria.json na mesma pasta do script
# (ou outro arquivo com -Config). Os parametros passados na linha de comando
# tem prioridade sobre o arquivo; sem o arquivo, valem os valores padrao abaixo,
# exceto o ID do nobreak, que nao tem valor padrao e precisa ser informado.
#
# Log: um arquivo por mes na pasta logs (ex.: logs\ups_modo_bateria_2026-12.log).
# Por padrao, todos os meses sao mantidos (nenhum log e apagado).
#
# Uso:
#   1) Teste/descoberta (mostra o JSON que a API devolve e sai):
#        powershell -ExecutionPolicy Bypass -File .\ups_modo_bateria.ps1 -Mostrar
#   2) Medir a frequencia com que o Supervise atualiza os dados (Ctrl+C para sair):
#        powershell -ExecutionPolicy Bypass -File .\ups_modo_bateria.ps1 -Medir
#   3) Testar o modo bateria sem o MSI Afterburner (limite de FPS, brilho,
#      esquema de energia e janela de hibernacao; aplica, espera Enter e volta
#      ao normal; clicar em "Hibernar agora" no teste hiberna o PC de verdade):
#        powershell -ExecutionPolicy Bypass -File .\ups_modo_bateria.ps1 -TestarEconomia
#   4) Monitoramento continuo:
#        powershell -ExecutionPolicy Bypass -File .\ups_modo_bateria.ps1
#
# Precisa rodar ELEVADO (o MSI Afterburner e o RivaTuner Statistics Server
# exigem administrador), por isso o ideal e agenda-lo no Agendador de Tarefas
# com "Executar com privilegios mais altos".

param(
    # Arquivo de configuracao (padrao: ups_modo_bateria.json ao lado do script)
    [string]$Config = "",

    # ----- Nobreak -----
    # ID do nobreak: aparece no fim da URL da pagina de monitoramento do Supervise (http://localhost:4470).
    # Sem valor padrao: informe em nobreak.deviceId no arquivo de configuracao (ou com -DeviceId)
    [string]$DeviceId = "",
    [string]$ApiBase = "http://127.0.0.1:4470/mon/1.1/device",
    [double]$TensaoMinimaRede = 90,      # abaixo disso (V) = modo bateria
    [int]$IntervaloMs = 50,              # intervalo entre leituras (o Supervise atualiza os dados a cada 3 s)
    [int]$TimeoutMs = 500,               # espera maxima por resposta da API
    [int]$LeiturasParaConfirmar = 1,     # leituras iguais seguidas antes de trocar de modo

    # ----- Recursos (liga/desliga) -----
    [bool]$UsarRivaTunerStatisticsServer = $true,
    [string]$RivaTunerStatisticsServerHooks = "${env:ProgramFiles(x86)}\RivaTuner Statistics Server\RTSSHooks64.dll",
    [bool]$UsarMsiAfterburner = $true,
    [string]$MsiAfterburner = "${env:ProgramFiles(x86)}\MSI Afterburner\MSIAfterburner.exe",
    [int]$EsperaMsiAfterburnerMs = 2000, # espera maxima pela confirmacao da troca de perfil (0 = nao espera)
    [bool]$TrocarEsquema = $true,
    [bool]$AjustarBrilho = $true,
    [bool]$OferecerHibernacao = $true,   # janela "Hibernar agora" no fim do modo bateria
    [string]$AtalhoHibernacao = "Pause", # tecla que hiberna enquanto a janela esta aberta ("" = sem atalho)
    [int]$EsperaAoRetomarSeg = 60,       # ao ligar o PC hibernado pela janela, espera antes de voltar a ler o nobreak (0 = nao espera)
    # Antes de hibernar: esquema de energia para acelerar a hibernacao ("" = nao troca)
    # e programas fechados a forca para liberar memoria (nomes separados por virgula; "" = nenhum)
    [string]$EsquemaAntesDeHibernar = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c",   # Alto desempenho
    [string]$FecharAntesDeHibernar = "chrome",

    # ----- Modo rede (energia normal) -----
    [int]$FpsRede = 165,                                              # limite de FPS do RivaTuner Statistics Server (0 = sem limite)
    [string]$PerfilRede = "1",                                        # perfil do MSI Afterburner (1 a 5)
    [string]$EsquemaRede = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c",    # Alto desempenho
    [int]$BrilhoRede = 90,               # aplicado ao iniciar e ao voltar da queda

    # ----- Modo bateria (queda de energia) -----
    [int]$FpsBateria = 20,
    [string]$PerfilBateria = "2",
    [string]$EsquemaBateria = "a1841308-3541-4fab-bc81-f71556f20b4a", # Economia de energia
    [int]$BrilhoBateria = 0,

    # Ao iniciar com energia normal, aplica as configuracoes do modo rede
    # (limite de FPS, perfil do MSI Afterburner, esquema de energia e brilho)
    [bool]$AplicarRedeAoIniciar = $true,

    # Arquivo de log (vazio = pasta "logs" ao lado do script). E o nome base:
    # o script grava um arquivo por mes, com o mes no nome (ex.: ups_modo_bateria_2026-12.log)
    [string]$Log = "",
    [int]$MesesLogMantidos = 0,          # quantos arquivos mensais manter (0 = todos, nunca apaga)

    # Modos de teste/diagnostico (so pela linha de comando)
    [switch]$Mostrar,
    [switch]$Medir,
    [switch]$TestarEconomia,

    # Se o script parar por erro, espera Enter antes de fechar a janela
    # (usado pelo iniciar_ups_modo_bateria.cmd; nao use na tarefa agendada)
    [switch]$PausarEmErro
)

# Qualquer erro que faca o script parar aparece na tela e fica registrado no log
trap {
    $msg = "{0:yyyy-MM-dd HH:mm:ss.fff}  ERRO FATAL: {1} (linha {2}: {3})" -f (Get-Date), $_.Exception.Message,
        $_.InvocationInfo.ScriptLineNumber, $_.InvocationInfo.Line.Trim()
    Write-Host $msg -ForegroundColor Red
    if ($Log) { try { Add-Content -Path $Log -Value $msg -Encoding UTF8 } catch {} }
    if ($PausarEmErro) { [void](Read-Host "Pressione Enter para fechar") }
    break
}

$pastaScript = Split-Path -Parent $MyInvocation.MyCommand.Path

# ---------- Arquivo de configuracao (JSON) ----------
if (-not $Config) { $Config = Join-Path $pastaScript "ups_modo_bateria.json" }

# Caminho no JSON -> parametro do script
$mapaConfig = [ordered]@{
    "nobreak.deviceId"                                = "DeviceId"
    "nobreak.apiBase"                                 = "ApiBase"
    "nobreak.tensaoMinimaRede"                        = "TensaoMinimaRede"
    "nobreak.intervaloLeituraMs"                      = "IntervaloMs"
    "nobreak.timeoutMs"                               = "TimeoutMs"
    "nobreak.leiturasParaConfirmar"                   = "LeiturasParaConfirmar"
    "rivaTunerStatisticsServer.ativo"                 = "UsarRivaTunerStatisticsServer"
    "rivaTunerStatisticsServer.biblioteca"            = "RivaTunerStatisticsServerHooks"
    "rivaTunerStatisticsServer.modoRede.limiteFps"    = "FpsRede"
    "rivaTunerStatisticsServer.modoBateria.limiteFps" = "FpsBateria"
    "msiAfterburner.ativo"                            = "UsarMsiAfterburner"
    "msiAfterburner.executavel"                       = "MsiAfterburner"
    "msiAfterburner.esperaConfirmacaoMs"              = "EsperaMsiAfterburnerMs"
    "msiAfterburner.modoRede.perfil"                  = "PerfilRede"
    "msiAfterburner.modoBateria.perfil"               = "PerfilBateria"
    "esquemaEnergia.ativo"                            = "TrocarEsquema"
    "esquemaEnergia.modoRede.esquema"                 = "EsquemaRede"
    "esquemaEnergia.modoBateria.esquema"              = "EsquemaBateria"
    "brilhoMonitor.ativo"                             = "AjustarBrilho"
    "brilhoMonitor.modoRede.brilho"                   = "BrilhoRede"
    "brilhoMonitor.modoBateria.brilho"                = "BrilhoBateria"
    "hibernacao.ativo"                                = "OferecerHibernacao"
    "hibernacao.atalho"                               = "AtalhoHibernacao"
    "hibernacao.esperaAoRetomarSeg"                   = "EsperaAoRetomarSeg"
    "hibernacao.antesDeHibernar.esquemaEnergia"       = "EsquemaAntesDeHibernar"
    "hibernacao.antesDeHibernar.fecharProgramas"      = "FecharAntesDeHibernar"
    "inicializacao.aplicarModoRede"                   = "AplicarRedeAoIniciar"
    "log.mesesMantidos"                               = "MesesLogMantidos"
    "log.arquivo"                                     = "Log"
}

$origemConfig = "valores padrao (arquivo nao encontrado: $Config)"
if (Test-Path $Config) {
    try {
        $json = Get-Content -Path $Config -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        throw "Arquivo de configuracao invalido ($Config): $($_.Exception.Message)"
    }
    foreach ($chave in $mapaConfig.Keys) {
        $nome = $mapaConfig[$chave]
        if ($PSBoundParameters.ContainsKey($nome)) { continue }   # linha de comando tem prioridade

        $valor = $json
        foreach ($parte in $chave.Split('.')) {
            if ($null -eq $valor) { break }
            $prop = $valor.PSObject.Properties[$parte]
            $valor = if ($prop) { $prop.Value } else { $null }
        }
        if ($null -eq $valor) { continue }
        if ($valor -is [array]) { $valor = @($valor | ForEach-Object { "$_" }) -join "," }   # lista -> "a,b"

        $var = Get-Variable -Name $nome
        try {
            if ($var.Value -is [bool]) {
                if ($valor -is [string]) { $valor = @("true", "1", "sim") -contains $valor.ToLower() }
                $var.Value = [bool]$valor
            } elseif ($var.Value -is [int]) {
                $var.Value = [int]$valor
            } elseif ($var.Value -is [double]) {
                $var.Value = [double]$valor
            } else {
                $var.Value = [string]$valor
            }
        } catch {
            throw "Valor invalido em '$chave' no arquivo de configuracao: $valor"
        }
    }
    $origemConfig = $Config
}

# Normalizacoes: perfil 1 a 5 -> argumento -ProfileN do MSI Afterburner
function Argumento-Perfil([string]$p) { if ($p -match '^\d$') { "-Profile$p" } else { $p } }
function Nome-Perfil([string]$p) { if ($p -match '(\d)$') { "perfil " + $Matches[1] } else { $p } }
$MsiAfterburner = [Environment]::ExpandEnvironmentVariables($MsiAfterburner)
$RivaTunerStatisticsServerHooks = [Environment]::ExpandEnvironmentVariables($RivaTunerStatisticsServerHooks)

# Nome base do log; o arquivo real e o do mes atual (ex.: ups_modo_bateria_2026-12.log)
if (-not $Log) {
    $Log = Join-Path $pastaScript "logs\ups_modo_bateria.log"
} elseif (-not [IO.Path]::IsPathRooted($Log)) {
    $Log = Join-Path $pastaScript $Log
}
$script:logBase      = $Log
$script:pastaLog     = Split-Path -Parent $Log
$script:nomeLog      = [IO.Path]::GetFileNameWithoutExtension($Log)
$script:extensaoLog  = [IO.Path]::GetExtension($Log)
$script:mesLog       = ""
$script:padraoLogMes = "^{0}_\d{{4}}-\d{{2}}{1}$" -f [regex]::Escape($script:nomeLog), [regex]::Escape($script:extensaoLog)
if ($script:pastaLog -and -not (Test-Path $script:pastaLog)) {
    New-Item -ItemType Directory -Path $script:pastaLog -Force | Out-Null
}

function Caminho-LogDoMes([string]$mes) {
    Join-Path $script:pastaLog ("{0}_{1}{2}" -f $script:nomeLog, $mes, $script:extensaoLog)
}

# Apaga os arquivos mensais alem dos N mais recentes (so com mesesMantidos > 0)
function Limpar-Logs {
    if ($MesesLogMantidos -le 0) { return }
    Get-ChildItem -Path $script:pastaLog -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $script:padraoLogMes } |
        Sort-Object Name -Descending |
        Select-Object -Skip $MesesLogMantidos |
        ForEach-Object {
            $arquivo = $_
            try { Remove-Item -LiteralPath $arquivo.FullName -ErrorAction Stop; Escrever-Log "Log antigo apagado: $($arquivo.Name)" }
            catch { Escrever-Log "ERRO ao apagar o log antigo $($arquivo.Name): $($_.Exception.Message)" }
        }
}

# Troca para o arquivo do mes atual quando o mes muda (custo desprezivel por chamada)
function Atualizar-ArquivoLog {
    $mes = [DateTime]::Now.ToString("yyyy-MM")
    if ($mes -eq $script:mesLog) { return }
    $script:mesLog = $mes
    $script:Log = Caminho-LogDoMes $mes
    if ($script:hibernacaoPronta) { [Hibernacao]::ArquivoLog = $script:Log }
    Limpar-Logs
}

# Log de versoes anteriores (arquivo unico, sem o mes no nome): vira o arquivo
# do mes da sua ultima gravacao; se esse arquivo ja existir, o conteudo antigo
# vai para o inicio dele
if (Test-Path -LiteralPath $script:logBase -PathType Leaf) {
    try {
        $destino = Caminho-LogDoMes ((Get-Item -LiteralPath $script:logBase).LastWriteTime.ToString("yyyy-MM"))
        if (Test-Path -LiteralPath $destino) {
            $conteudo = [IO.File]::ReadAllText($script:logBase) + [IO.File]::ReadAllText($destino)
            [IO.File]::WriteAllText($destino, $conteudo, (New-Object Text.UTF8Encoding($false)))
            Remove-Item -LiteralPath $script:logBase
        } else {
            Move-Item -LiteralPath $script:logBase -Destination $destino
        }
    } catch {}
}

# Arquivo do mes atual (a limpeza dos meses antigos, se ativada, e feita mais abaixo)
$script:mesLog = [DateTime]::Now.ToString("yyyy-MM")
$Log = Caminho-LogDoMes $script:mesLog

# O ID do nobreak e obrigatorio (fica so no arquivo de configuracao, que nao e versionado)
if ([string]::IsNullOrWhiteSpace($DeviceId)) {
    throw "ID do nobreak nao informado: preencha nobreak.deviceId em $Config (ou use -DeviceId). O ID aparece no fim da URL da pagina do nobreak no Supervise (http://localhost:4470)."
}
$DeviceId = $DeviceId.Trim()

# Um valor negativo faria o script esperar o MSI Afterburner para sempre
if ($EsperaMsiAfterburnerMs -lt 0) {
    throw "Espera invalida em msiAfterburner.esperaConfirmacaoMs: $EsperaMsiAfterburnerMs (use 0 ou mais; 0 = nao espera; padrao: 2000)"
}
if ($EsperaAoRetomarSeg -lt 0) {
    throw "Espera invalida em hibernacao.esperaAoRetomarSeg: $EsperaAoRetomarSeg (use 0 ou mais; 0 = nao espera; padrao: 60)"
}

$url = "$ApiBase/$DeviceId"

# Prioridade alta: com um jogo usando 100% da CPU, o script nao fica "na fila"
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'High' } catch {}

# Cliente HTTP reaproveitado entre as leituras (evita abrir conexao nova a cada consulta)
Add-Type -AssemblyName System.Net.Http
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)

# ---------- Log ----------
# Durante uma troca de modo, as linhas ficam em memoria (com o momento exato de
# cada acao) e so sao gravadas no arquivo no fim, para nao atrasar as acoes. Como
# as acoes rodam em paralelo, cada uma informa quando terminou, e as linhas sao
# gravadas na ordem desses momentos.
$script:bufferLog   = $null
$script:cronoTroca  = $null
$script:dataTroca   = $null
$script:inicioTroca = [Diagnostics.Stopwatch]::GetTimestamp()   # deteccao da troca (relogio das acoes)

# $ms: momento da linha, em ms desde a deteccao da troca (padrao: agora)
function Escrever-Log([string]$msg, $ms = $null) {
    if ($null -ne $script:bufferLog) {
        if ($null -eq $ms) { $ms = $script:cronoTroca.ElapsedMilliseconds }
        $linha = "{0:yyyy-MM-dd HH:mm:ss.fff}  {1}" -f $script:dataTroca.AddMilliseconds($ms), $msg
        [void]$script:bufferLog.Add([pscustomobject]@{ Ms = [long]$ms; Ordem = $script:bufferLog.Count; Linha = $linha })
        return
    }
    $linha = "{0:yyyy-MM-dd HH:mm:ss.fff}  {1}" -f (Get-Date), $msg
    Atualizar-ArquivoLog
    Write-Host $linha
    try { Add-Content -Path $Log -Value $linha -Encoding UTF8 } catch {}
}

# Linha "item: valor" no formato padrao do output
function Escrever-Item([string]$item, [string]$valor) {
    Escrever-Log ("  {0,-20} {1}" -f $item, $valor)
}

# Formata valores numericos com duas casas decimais (ex.: 126,14). Vazio = "?"
function Num($v) {
    if ($null -eq $v -or "$v" -eq "") { return "?" }
    try { return ([double]$v).ToString("F2") } catch { return "$v" }
}

# Resumo padrao da leitura do nobreak ($r: objeto com vInput, cBattery e pOutput)
function Resumo-Nobreak($r) {
    "entrada {0} V, bateria {1}%, saida {2}" -f (Num $r.vInput), (Num $r.cBattery), (Num $r.pOutput)
}

# Registra uma acao com o tempo decorrido desde a deteccao da mudanca.
# $ms: momento em que a acao terminou (padrao: agora)
function Log-Acao([string]$msg, $ms = $null) {
    if ($null -eq $script:bufferLog) { Escrever-Log $msg; return }
    if ($null -eq $ms) { $ms = $script:cronoTroca.ElapsedMilliseconds }
    Escrever-Log ("  [+{0,5} ms] {1}" -f $ms, $msg) $ms
}

function Iniciar-Troca([string]$titulo) {
    $script:inicioTroca = [Diagnostics.Stopwatch]::GetTimestamp()
    $script:cronoTroca  = [Diagnostics.Stopwatch]::StartNew()
    $script:dataTroca   = Get-Date
    $script:bufferLog   = New-Object System.Collections.Generic.List[object]
    Escrever-Log $titulo
}

function Concluir-Troca([string]$titulo) {
    Log-Acao $titulo
    $linhas = @($script:bufferLog | Sort-Object Ms, Ordem | ForEach-Object { $_.Linha })
    $script:bufferLog  = $null
    $script:cronoTroca = $null
    if ($linhas.Count) {
        Atualizar-ArquivoLog
        $linhas | ForEach-Object { Write-Host $_ }
        try { Add-Content -Path $Log -Value $linhas -Encoding UTF8 } catch {}
    }
}

Limpar-Logs

# ---------- Leitura do nobreak ----------
# Resposta da API do Supervise (texto JSON) ou $null se nao responder
function Ler-RespostaNobreak {
    try { return $http.GetStringAsync($url).GetAwaiter().GetResult() } catch { return $null }
}

# Leitura rapida: extrai so os valores usados (device.vars: vInput, cBattery e
# pOutput) direto do texto, sem converter o JSON inteiro a cada leitura.
# Devolve $null se nao encontrar o vInput depois de "vars".
$script:regexVars = New-Object System.Text.RegularExpressions.Regex(
    '"(vInput|cBattery|pOutput)"\s*:\s*"?(-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?)',
    [System.Text.RegularExpressions.RegexOptions]::Compiled)
function Extrair-Vars([string]$json) {
    $i = $json.IndexOf('"vars"')
    if ($i -lt 0) { return $null }
    $v = @{}
    $m = $script:regexVars.Match($json, $i)
    while ($m.Success -and $v.Count -lt 3) {
        $nome = $m.Groups[1].Value
        if (-not $v.ContainsKey($nome)) { $v[$nome] = [double]::Parse($m.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture) }
        $m = $m.NextMatch()
    }
    if (-not $v.ContainsKey('vInput')) { return $null }
    [pscustomobject]@{ vInput = $v['vInput']; cBattery = $v['cBattery']; pOutput = $v['pOutput'] }
}

# Leitura completa: converte o JSON inteiro (usada se a rapida nao servir)
function Converter-Vars([string]$json) {
    try { $vars = ($json | ConvertFrom-Json).device.vars } catch { return $null }
    if ($null -eq $vars) { return $null }
    [pscustomobject]@{ vInput = $vars.vInput; cBattery = $vars.cBattery; pOutput = $vars.pOutput }
}

# Na primeira resposta, confere se a leitura rapida encontra os mesmos valores que
# a completa; se nao encontrar, passa a usar sempre a completa
$script:leituraRapida   = $true
$script:leituraConferida = $false
function Conferir-LeituraRapida([string]$json) {
    $completa = Converter-Vars $json
    if ($null -eq $completa -or $null -eq $completa.vInput) { return }   # sem dados: confere na proxima
    $script:leituraConferida = $true
    $rapida = Extrair-Vars $json
    $iguais = $null -ne $rapida
    foreach ($campo in 'vInput', 'cBattery', 'pOutput') {
        if (-not $iguais) { break }
        $a = $rapida.$campo; $b = $completa.$campo
        if ($null -eq $a -or $null -eq $b) { $iguais = ($null -eq $a) -and ($null -eq $b); continue }
        try { $iguais = [math]::Abs([double]$a - [double]$b) -le 1e-6 } catch { $iguais = $false }
    }
    if (-not $iguais) {
        $script:leituraRapida = $false
        Escrever-Log "Aviso: resposta do Supervise num formato diferente do esperado; usando a leitura completa do JSON"
    }
}

# Leitura do nobreak: objeto com vInput, cBattery e pOutput, ou $null
function Ler-Nobreak {
    $json = Ler-RespostaNobreak
    if ($null -eq $json) { return $null }
    if (-not $script:leituraConferida) { Conferir-LeituraRapida $json }
    if ($script:leituraRapida) {
        $r = Extrair-Vars $json
        if ($null -ne $r) { return $r }
    }
    return Converter-Vars $json
}

# ---------- RivaTuner Statistics Server (limite de FPS) ----------
# O limite global do RivaTuner Statistics Server e alterado pela propria
# biblioteca do programa (RTSSHooks64.dll) e vale na hora, inclusive em jogos
# ja abertos.
$script:rivaTunerStatisticsServerDisponivel = $false
$script:rivaTunerStatisticsServerMotivo     = ""
if (-not $UsarRivaTunerStatisticsServer) {
    $script:rivaTunerStatisticsServerMotivo = "(desativado)"
} elseif (-not (Test-Path $RivaTunerStatisticsServerHooks)) {
    $script:rivaTunerStatisticsServerMotivo = "RivaTuner Statistics Server nao encontrado ($RivaTunerStatisticsServerHooks)"
} else {
    if (-not ("RivaTunerStatisticsServer" -as [type])) {
        $dll = $RivaTunerStatisticsServerHooks
        Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading.Tasks;

public class ResultadoFps {
    public bool Lido;            // leu o valor antes de alterar (modo rede)
    public int De = -1;          // valor lido (-1 = nao lido)
    public int Para;
    public bool Alterado;
    public bool Ok;
    public string Erro = "";
    public long Ms;              // duracao da acao
    public long FimMs;           // momento em que terminou, desde a deteccao da troca
}

public static class RivaTunerStatisticsServer {
    const string DLL = @"$dll";
    [DllImport(DLL, CharSet = CharSet.Ansi)] static extern bool LoadProfile(string profile);
    [DllImport(DLL, CharSet = CharSet.Ansi)] static extern bool SaveProfile(string profile);
    [DllImport(DLL, CharSet = CharSet.Ansi)] static extern bool GetProfileProperty(string name, ref int data, uint size);
    [DllImport(DLL, CharSet = CharSet.Ansi)] static extern bool SetProfileProperty(string name, ref int data, uint size);
    [DllImport(DLL)] static extern void UpdateProfiles();

    // Limite de FPS do perfil Global ("" = Global). -1 se nao conseguir ler.
    public static int LerLimite() {
        LoadProfile("");
        int v = 0;
        return GetProfileProperty("FramerateLimit", ref v, 4) ? v : -1;
    }

    // Grava o limite no perfil Global e avisa o RivaTuner Statistics Server para aplicar na hora
    public static bool DefinirLimite(int fps) {
        LoadProfile("");
        int v = fps;
        bool ok = SetProfileProperty("FramerateLimit", ref v, 4);
        SaveProfile("");
        UpdateProfiles();
        return ok;
    }

    // Define o limite em segundo plano. lerAntes = true: le o valor atual e so
    // altera se for diferente. inicio: momento da deteccao da troca (Stopwatch)
    public static Task<ResultadoFps> DefinirLimiteAsync(int fps, bool lerAntes, long inicio) {
        return Task.Run(() => {
            Stopwatch sw = Stopwatch.StartNew();
            ResultadoFps r = new ResultadoFps();
            r.Para = fps;
            try {
                if (lerAntes) { r.Lido = true; r.De = LerLimite(); r.Ok = r.De == fps; }
                if (!r.Ok) { r.Ok = DefinirLimite(fps); r.Alterado = r.Ok; }
            } catch (Exception e) {
                r.Ok = false;
                r.Erro = e.Message;
            }
            r.Ms = sw.ElapsedMilliseconds;
            r.FimMs = (Stopwatch.GetTimestamp() - inicio) * 1000 / Stopwatch.Frequency;
            return r;
        });
    }
}
"@
    }
    $script:rivaTunerStatisticsServerDisponivel = $true
}

function Texto-Fps([int]$fps) { if ($fps -eq 0) { "sem limite" } elseif ($fps -lt 0) { "?" } else { "$fps fps" } }

function Ler-LimiteFps {
    if (-not $script:rivaTunerStatisticsServerDisponivel) { return -1 }
    try { return [RivaTunerStatisticsServer]::LerLimite() } catch { return -1 }
}

# Inicia a troca do limite global de FPS em segundo plano e devolve a tarefa (ou $null).
#  Sem -LerAntes (modo bateria): aplica direto, sem leitura previa; o log mostra
#  so o valor aplicado.
#  Com -LerAntes (modo rede): le o valor atual e so altera se for diferente.
function Iniciar-LimiteFps([int]$fps, [switch]$LerAntes) {
    if (-not $UsarRivaTunerStatisticsServer) { return $null }
    if (-not $script:rivaTunerStatisticsServerDisponivel) { Log-Acao "ERRO: limite de FPS nao alterado: $($script:rivaTunerStatisticsServerMotivo)"; return $null }
    return [RivaTunerStatisticsServer]::DefinirLimiteAsync($fps, [bool]$LerAntes, $script:inicioTroca)
}

# Espera a troca do limite de FPS terminar e registra o resultado
function Concluir-LimiteFps($tarefa) {
    if ($null -eq $tarefa) { return }
    $r = $tarefa.GetAwaiter().GetResult()
    $nome = "Limite de FPS (RivaTuner Statistics Server)"
    if ($r.Erro) {
        Log-Acao "ERRO ao alterar o limite de FPS no RivaTuner Statistics Server: $($r.Erro)" $r.FimMs
    } elseif (-not $r.Ok) {
        Log-Acao "ERRO: o RivaTuner Statistics Server nao aceitou o limite de FPS ($($r.Para))" $r.FimMs
    } elseif (-not $r.Alterado) {
        Log-Acao "${nome}: ja estava em $(Texto-Fps $r.Para) (lido em $($r.Ms) ms)" $r.FimMs
    } elseif ($r.Lido) {
        Log-Acao ("{0}: {1} -> {2} ({3} ms)" -f $nome, (Texto-Fps $r.De), (Texto-Fps $r.Para), $r.Ms) $r.FimMs
    } else {
        Log-Acao ("{0}: {1} ({2} ms)" -f $nome, (Texto-Fps $r.Para), $r.Ms) $r.FimMs
    }
}

# ---------- Esquema de energia e brilho do monitor ----------
if (-not ("Brilho" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading.Tasks;

// Brilho do monitor principal via DDC/CI (dxva2.dll, parte do Windows)
public static class Brilho {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct PHYSICAL_MONITOR { public IntPtr h; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string desc; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x, y; }
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(POINT pt, uint flags);
    [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMon, out uint n);
    [DllImport("dxva2.dll")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMon, uint n, [Out] PHYSICAL_MONITOR[] arr);
    [DllImport("dxva2.dll")] static extern bool GetMonitorBrightness(IntPtr h, out uint min, out uint cur, out uint max);
    [DllImport("dxva2.dll")] static extern bool SetMonitorBrightness(IntPtr h, uint value);
    [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitors(uint n, PHYSICAL_MONITOR[] arr);

    static PHYSICAL_MONITOR[] Abrir() {
        IntPtr hMon = MonitorFromPoint(new POINT(), 1);   // ponto (0,0) = monitor principal
        uint n;
        if (!GetNumberOfPhysicalMonitorsFromHMONITOR(hMon, out n) || n == 0) return null;
        PHYSICAL_MONITOR[] m = new PHYSICAL_MONITOR[n];
        if (!GetPhysicalMonitorsFromHMONITOR(hMon, n, m)) return null;
        return m;
    }

    // Devolve o brilho atual (0-100) ou -1 se o monitor nao responder
    public static int Ler() {
        PHYSICAL_MONITOR[] m = Abrir();
        if (m == null) return -1;
        uint min, cur, max;
        bool ok = GetMonitorBrightness(m[0].h, out min, out cur, out max);
        DestroyPhysicalMonitors((uint)m.Length, m);
        return ok ? (int)cur : -1;
    }

    public static bool Definir(uint valor) {
        PHYSICAL_MONITOR[] m = Abrir();
        if (m == null) return false;
        bool ok = SetMonitorBrightness(m[0].h, valor);
        DestroyPhysicalMonitors((uint)m.Length, m);
        return ok;
    }

    public class Resultado {
        public bool Lido;            // leu o brilho antes de alterar (modo rede)
        public int De = -1;          // brilho lido (-1 = nao lido)
        public int Para;
        public bool Alterado;
        public bool Ok;
        public string Erro = "";
        public long Ms;              // duracao da acao
        public long FimMs;           // momento em que terminou, desde a deteccao da troca
    }

    // Aplica o brilho em segundo plano. lerAntes = true: le o brilho atual e so
    // altera se for diferente. inicio: momento da deteccao da troca (Stopwatch)
    public static Task<Resultado> AplicarAsync(uint alvo, bool lerAntes, long inicio) {
        return Task.Run(() => {
            Stopwatch sw = Stopwatch.StartNew();
            Resultado r = new Resultado();
            r.Para = (int)alvo;
            try {
                if (lerAntes) { r.Lido = true; r.De = Ler(); r.Ok = r.De == (int)alvo; }
                if (!r.Ok) { r.Ok = Definir(alvo); r.Alterado = r.Ok; }
            } catch (Exception e) {
                r.Ok = false;
                r.Erro = e.Message;
            }
            r.Ms = sw.ElapsedMilliseconds;
            r.FimMs = (Stopwatch.GetTimestamp() - inicio) * 1000 / Stopwatch.Frequency;
            return r;
        });
    }
}

public class ResultadoEsquema {
    public bool Lido;                // leu o esquema ativo antes de alterar (modo rede)
    public string De = "";           // esquema lido ("" = nao lido)
    public string Para = "";
    public bool Alterado;
    public bool Ok;
    public uint Codigo;              // codigo de erro do Windows (0 = ok)
    public string Erro = "";
    public long Ms;                  // duracao da acao
    public long FimMs;               // momento em que terminou, desde a deteccao da troca
}

// Esquema de energia ativo do Windows (powrprof.dll, parte do Windows)
public static class EsquemaEnergia {
    [DllImport("powrprof.dll")] static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr guid);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveScheme(IntPtr root, ref Guid guid);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr h);

    public static Guid Atual() {
        IntPtr p;
        if (PowerGetActiveScheme(IntPtr.Zero, out p) != 0) return Guid.Empty;
        Guid g = (Guid)Marshal.PtrToStructure(p, typeof(Guid));
        LocalFree(p);
        return g;
    }

    // Devolve 0 se deu certo, ou o codigo de erro do Windows
    public static uint Ativar(Guid g) { return PowerSetActiveScheme(IntPtr.Zero, ref g); }

    // Ativa o esquema em segundo plano. lerAntes = true: le o esquema ativo e so
    // altera se for diferente. inicio: momento da deteccao da troca (Stopwatch)
    public static Task<ResultadoEsquema> AtivarAsync(string esquema, bool lerAntes, long inicio) {
        return Task.Run(() => {
            Stopwatch sw = Stopwatch.StartNew();
            ResultadoEsquema r = new ResultadoEsquema();
            r.Para = esquema ?? "";
            try {
                Guid alvo = new Guid(r.Para.Trim());
                if (lerAntes) { Guid atual = Atual(); r.Lido = true; r.De = atual.ToString(); r.Ok = atual == alvo; }
                if (!r.Ok) { r.Codigo = Ativar(alvo); r.Ok = r.Codigo == 0; r.Alterado = r.Ok; }
            } catch (Exception e) {
                r.Ok = false;
                r.Erro = e.Message;
            }
            r.Ms = sw.ElapsedMilliseconds;
            r.FimMs = (Stopwatch.GetTimestamp() - inicio) * 1000 / Stopwatch.Frequency;
            return r;
        });
    }
}
"@
}

$nomesEsquemas = @{
    "a1841308-3541-4fab-bc81-f71556f20b4a" = "Economia de energia"
    "381b4222-f694-41f0-9685-ff5bb260df2e" = "Equilibrado"
    "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c" = "Alto desempenho"
    "e9a42b02-d5df-448d-aa00-03f14749eb61" = "Desempenho maximo"
}
function Nome-Esquema([string]$guid) {
    if (-not $guid) { return "?" }
    $g = $guid.ToLower()
    if ($nomesEsquemas.ContainsKey($g)) { return $nomesEsquemas[$g] } else { return $g }
}
function Esquema-Atual { return [EsquemaEnergia]::Atual().ToString() }

# Inicia a troca do esquema de energia em segundo plano e devolve a tarefa (ou $null).
#  Sem -LerAntes (modo bateria): aplica direto, sem leitura previa; o log mostra
#  so o esquema aplicado.
#  Com -LerAntes (modo rede): le o esquema ativo e so altera se for diferente.
function Iniciar-Esquema([string]$esquema, [switch]$LerAntes) {
    if (-not $TrocarEsquema) { return $null }
    return [EsquemaEnergia]::AtivarAsync($esquema, [bool]$LerAntes, $script:inicioTroca)
}

# Espera a troca do esquema de energia terminar e registra o resultado
function Concluir-Esquema($tarefa) {
    if ($null -eq $tarefa) { return }
    $r = $tarefa.GetAwaiter().GetResult()
    if (-not $r.Ok) {
        $motivo = if ($r.Erro) { $r.Erro } else { "codigo $($r.Codigo)" }
        Log-Acao ("ERRO ao ativar o esquema de energia {0} ({1}). Confira os GUIDs com: powercfg /list" -f (Nome-Esquema $r.Para), $motivo) $r.FimMs
    } elseif (-not $r.Alterado) {
        Log-Acao "Esquema de energia: ja estava em $(Nome-Esquema $r.Para) (lido em $($r.Ms) ms)" $r.FimMs
    } elseif ($r.Lido) {
        Log-Acao ("Esquema de energia: {0} -> {1} ({2} ms)" -f (Nome-Esquema $r.De), (Nome-Esquema $r.Para), $r.Ms) $r.FimMs
    } else {
        Log-Acao ("Esquema de energia: {0} ({1} ms)" -f (Nome-Esquema $r.Para), $r.Ms) $r.FimMs
    }
}

# Le o limite de FPS, o esquema de energia e o brilho do monitor atuais, so para
# o log da inicializacao e para o modo teste. Com energia normal o script nao
# rele nada alem do nobreak: na queda aplica direto os valores do modo bateria, e
# na volta aplica os valores do modo rede do arquivo de configuracao.
function Ler-SituacaoAtual {
    [pscustomobject]@{
        Fps     = Ler-LimiteFps      # -1 = nao foi possivel ler
        Esquema = Esquema-Atual
        Brilho  = [Brilho]::Ler()    # -1 = monitor sem resposta (DDC/CI)
    }
}

# Inicia o ajuste de brilho em segundo plano e devolve a tarefa (ou $null).
#  Sem -LerAntes (modo bateria): aplica direto, sem leitura previa.
#  Com -LerAntes (modo rede): le o brilho atual e so altera se for diferente.
function Iniciar-Brilho([int]$brilho, [switch]$LerAntes) {
    if (-not $AjustarBrilho) { return $null }
    return [Brilho]::AplicarAsync([uint32]$brilho, [bool]$LerAntes, $script:inicioTroca)
}

# Espera o ajuste de brilho terminar e registra o resultado
function Concluir-Brilho($tarefa) {
    if ($null -eq $tarefa) { return }
    $r = $tarefa.GetAwaiter().GetResult()
    if (-not $r.Ok) {
        $motivo = if ($r.Erro) { ": $($r.Erro)" } else { " (DDC/CI ligado?)" }
        Log-Acao "ERRO: o monitor nao aceitou o comando de brilho$motivo" $r.FimMs
    } elseif (-not $r.Alterado) {
        Log-Acao "Brilho do monitor: ja estava em $($r.Para) (lido em $($r.Ms) ms)" $r.FimMs
    } elseif ($r.Lido) {
        $de = if ($r.De -ge 0) { $r.De } else { "?" }
        Log-Acao ("Brilho do monitor: {0} -> {1} ({2} ms)" -f $de, $r.Para, $r.Ms) $r.FimMs
    } else {
        Log-Acao ("Brilho do monitor: {0} ({1} ms)" -f $r.Para, $r.Ms) $r.FimMs
    }
}

# ---------- Disparo de programas e aquecimento ----------
if (-not ("Lancador" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Threading.Tasks;

public class ResultadoProcesso {
    public bool Iniciado;
    public string Erro = "";
    public long EnviadoMs;       // momento em que o processo foi criado, desde a deteccao da troca
    public bool Encerrado;       // o processo terminou dentro da espera maxima
    public long Ms;              // duracao, do disparo ao fim do processo
    public long FimMs;           // momento em que terminou (ou a espera acabou), desde a deteccao
}

// Dispara um programa direto pelo Windows (sem o Start-Process do PowerShell, bem
// mais lento), com prioridade alta, e espera ele terminar em segundo plano
public static class Lancador {
    public static Task<ResultadoProcesso> IniciarAsync(string exe, string argumentos, long inicio, int esperaMaxMs) {
        return Task.Run(() => {
            ResultadoProcesso r = new ResultadoProcesso();
            Stopwatch sw = Stopwatch.StartNew();
            try {
                ProcessStartInfo psi = new ProcessStartInfo(exe, argumentos ?? "");
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WorkingDirectory = Path.GetDirectoryName(exe);
                using (Process p = Process.Start(psi)) {
                    try { p.PriorityClass = ProcessPriorityClass.High; } catch { }
                    r.Iniciado = true;
                    r.EnviadoMs = Decorrido(inicio);
                    r.Encerrado = p.WaitForExit(esperaMaxMs);
                }
            } catch (Exception e) {
                r.Erro = e.Message;
            }
            r.Ms = sw.ElapsedMilliseconds;
            r.FimMs = Decorrido(inicio);
            return r;
        });
    }

    static long Decorrido(long inicio) { return (Stopwatch.GetTimestamp() - inicio) * 1000 / Stopwatch.Frequency; }
}

// Prepara o codigo das acoes sem executar nenhuma: compila os metodos (JIT) e liga
// as funcoes das DLLs do Windows e do RivaTuner (P/Invoke). Devolve quantos preparou.
public static class Aquecimento {
    public static int Preparar(Type tipo) {
        const BindingFlags todos = BindingFlags.DeclaredOnly | BindingFlags.Public | BindingFlags.NonPublic |
                                   BindingFlags.Static | BindingFlags.Instance;
        int n = 0;
        Type[] tipos;
        try { tipos = tipo.Assembly.GetTypes(); } catch { return 0; }
        foreach (Type t in tipos) {
            if (t.ContainsGenericParameters) continue;
            foreach (MethodInfo m in t.GetMethods(todos)) {
                try {
                    if ((m.Attributes & MethodAttributes.PinvokeImpl) != 0) Marshal.Prelink(m);
                    else if (!m.IsAbstract && !m.ContainsGenericParameters) RuntimeHelpers.PrepareMethod(m.MethodHandle);
                    else continue;
                    n++;
                } catch { }
            }
            foreach (ConstructorInfo c in t.GetConstructors(todos)) {
                try { RuntimeHelpers.PrepareMethod(c.MethodHandle); n++; } catch { }
            }
        }
        return n;
    }
}
"@
}

# Dispara um programa em segundo plano e devolve a tarefa que espera ele terminar
# (por ate $esperaMs). E o mesmo caminho do aquecimento, para ele ja estar pronto.
function Iniciar-Processo([string]$exe, [string]$argumentos, [int]$esperaMs) {
    return [Lancador]::IniciarAsync($exe, $argumentos, $script:inicioTroca, $esperaMs)
}

# ---------- MSI Afterburner ----------
# A confirmacao da troca de perfil e o fim do processo disparado. O script espera
# por ela no maximo $EsperaMsiAfterburnerMs (msiAfterburner.esperaConfirmacaoMs,
# padrao 2 s). Nas quedas registradas no log ele aplicou o perfil em 600 a 700 ms;
# 2 s dao cerca de 3 vezes essa margem. Passado esse tempo, o script segue (no modo
# bateria, a janela de hibernacao deixa de esperar) e o MSI Afterburner continua
# aplicando o perfil sozinho: so a confirmacao no log se perde.

# Inicia a troca de perfil sem esperar (as outras acoes rodam em paralelo)
function Iniciar-Perfil([string]$perfil) {
    if (-not $UsarMsiAfterburner) { return $null }
    if (-not [IO.File]::Exists($MsiAfterburner)) {
        Log-Acao "ERRO: MSI Afterburner nao encontrado em '$MsiAfterburner'"
        return $null
    }
    $tarefa = Iniciar-Processo $MsiAfterburner (Argumento-Perfil $perfil) $EsperaMsiAfterburnerMs
    return [pscustomobject]@{ Tarefa = $tarefa; Perfil = $perfil }
}

# Espera o MSI Afterburner terminar de aplicar o perfil (ate $EsperaMsiAfterburnerMs) e registra o resultado
function Concluir-Perfil($troca) {
    if ($null -eq $troca) { return }
    $r = $troca.Tarefa.GetAwaiter().GetResult()
    $nome = Nome-Perfil $troca.Perfil
    if (-not $r.Iniciado) {
        Log-Acao "ERRO ao iniciar o MSI Afterburner: $($r.Erro)" $r.FimMs
        return
    }
    Log-Acao "MSI Afterburner: comando do $nome enviado" $r.EnviadoMs
    if ($r.Encerrado) {
        Log-Acao ("MSI Afterburner: {0} aplicado ({1} ms)" -f $nome, $r.Ms) $r.FimMs
    } elseif ($EsperaMsiAfterburnerMs -eq 0) {
        Log-Acao ("MSI Afterburner: {0} enviado (sem esperar a confirmacao)" -f $nome) $r.FimMs
    } else {
        Log-Acao ("MSI Afterburner: {0} enviado, sem confirmacao em {1:0.#} s (o MSI Afterburner estava aberto?)" -f $nome, ($EsperaMsiAfterburnerMs / 1000)) $r.FimMs
    }
}

# Verificacao do perfil do modo rede: o MSI Afterburner nao informa qual perfil esta
# ativo, mas, enquanto esta aberto, publica numa memoria compartilhada
# (MACMSharedMemory) os valores que tem aplicados na placa. O script le dela o limite
# de potencia, o offset de clock da memoria de video, o aumento de tensao e a curva VF
# do nucleo (so leitura, em menos de 1 ms) e compara com os mesmos campos do perfil
# do modo rede no arquivo de perfis do MSI Afterburner (Profiles\VEN_10DE*.cfg:
# PowerLimit, MemClkBoost, CoreVoltageBoost e VFCurve). Se tudo bater, o perfil ja
# esta aplicado e nao e enviado; se algo for diferente ou nao der para verificar
# (MSI Afterburner fechado, perfil nao salvo, erro de leitura), o perfil e enviado.
# O nucleo e comparado pela curva, e nao pelo controle de offset do nucleo
# (CoreClkBoost): com curva personalizada, o MSI Afterburner recalcula esse controle a
# partir da curva quando aplica as configuracoes ao iniciar com o Windows (um perfil
# salvo com +90 MHz apareceu como -810 MHz, o offset do topo da curva dele).
if ($UsarMsiAfterburner -and -not ("MemoriaAfterburner" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public class ValoresAfterburner {
    public bool Lido;
    public string Erro = "";
    public int Potencia;         // limite de potencia, em %
    public int MemoriaKhz;       // offset do clock da memoria de video, em kHz
    public int Tensao;           // aumento de tensao, em %
    public int[] CurvaKhz;       // offset de cada ponto da curva VF do nucleo, em kHz (null se ausente)
}

public static class MemoriaAfterburner {
    const uint FILE_MAP_READ = 4;
    const int ASSINATURA = 0x4D41434D;   // "MACM"
    const int ENCERRADA  = 0xDEAD;       // assinatura de memoria desativada (MSI Afterburner fechando)
    // Posicao de cada valor atual (em inteiros de 4 bytes) na entrada da placa, na
    // versao 2 da memoria (conferida na 2.3 com os perfis salvos de uma RTX 3070)
    const int TENSAO = 31, POTENCIA = 43, MEMORIA = 51;
    // Curva VF do nucleo: quantidade de pontos e, a partir da posicao seguinte, a tensao
    // (uV), a frequencia base (kHz) e o offset (kHz) de cada ponto
    const int CURVA_PONTOS = 71, CURVA_INICIO = 72, MAX_PONTOS = 256;

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr OpenFileMapping(uint acesso, bool herdar, string nome);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr MapViewOfFile(IntPtr secao, uint acesso, uint deslocamentoAlto, uint deslocamentoBaixo, UIntPtr bytes);
    [DllImport("kernel32.dll")]
    static extern bool UnmapViewOfFile(IntPtr endereco);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);

    // Le os valores da primeira placa; nao mantem nada aberto entre as leituras
    public static ValoresAfterburner Ler() {
        ValoresAfterburner r = new ValoresAfterburner();
        IntPtr secao = OpenFileMapping(FILE_MAP_READ, false, "MACMSharedMemory");
        if (secao == IntPtr.Zero) {
            int erro = Marshal.GetLastWin32Error();
            r.Erro = erro == 2 ? "MSI Afterburner fechado" : "memoria do MSI Afterburner inacessivel (erro " + erro + ")";
            return r;
        }
        IntPtr p = IntPtr.Zero;
        try {
            p = MapViewOfFile(secao, FILE_MAP_READ, 0, 0, UIntPtr.Zero);
            if (p == IntPtr.Zero) {
                r.Erro = "memoria do MSI Afterburner inacessivel (erro " + Marshal.GetLastWin32Error() + ")";
                return r;
            }
            int assinatura = Marshal.ReadInt32(p, 0);
            int versao     = Marshal.ReadInt32(p, 4);
            int cabecalho  = Marshal.ReadInt32(p, 8);
            int placas     = Marshal.ReadInt32(p, 12);
            int entrada    = Marshal.ReadInt32(p, 16);
            if (assinatura == ENCERRADA) { r.Erro = "MSI Afterburner fechado"; return r; }
            // Confere o formato antes de ler fora do cabecalho (um endereco invalido derrubaria o script)
            if (assinatura != ASSINATURA || (versao >> 16) != 2 || placas < 1 ||
                cabecalho < 20 || cabecalho > 4096 || entrada < (MEMORIA + 1) * 4 || entrada > 65536) {
                r.Erro = string.Format("memoria do MSI Afterburner em formato inesperado (versao {0:X8})", versao);
                return r;
            }
            r.Tensao     = Marshal.ReadInt32(p, cabecalho + TENSAO * 4);
            r.Potencia   = Marshal.ReadInt32(p, cabecalho + POTENCIA * 4);
            r.MemoriaKhz = Marshal.ReadInt32(p, cabecalho + MEMORIA * 4);
            int pontos = entrada >= (CURVA_INICIO * 4) ? Marshal.ReadInt32(p, cabecalho + CURVA_PONTOS * 4) : 0;
            if (pontos > 0 && pontos <= MAX_PONTOS && entrada >= (CURVA_INICIO + pontos * 3) * 4) {
                r.CurvaKhz = new int[pontos];
                for (int i = 0; i < pontos; i++)
                    r.CurvaKhz[i] = Marshal.ReadInt32(p, cabecalho + (CURVA_INICIO + i * 3 + 2) * 4);
            }
            r.Lido = true;
        } catch (Exception e) {
            r.Erro = "erro ao ler a memoria do MSI Afterburner: " + e.Message;
        } finally {
            if (p != IntPtr.Zero) UnmapViewOfFile(p);
            CloseHandle(secao);
        }
        return r;
    }

    // Offsets (MHz) da curva VF salva num perfil (campo VFCurve do arquivo de perfis, em
    // hexadecimal: cabecalho de 12 bytes, com a quantidade de pontos nos bytes 4 a 7, e
    // por ponto a tensao, a frequencia base e o offset, em float). null se for invalida.
    public static float[] CurvaDoPerfil(string hex) {
        if (string.IsNullOrEmpty(hex) || hex.Length % 2 != 0 || hex.Length < 24) return null;
        byte[] b = new byte[hex.Length / 2];
        try {
            for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(hex.Substring(i * 2, 2), 16);
        } catch { return null; }
        int pontos = BitConverter.ToInt32(b, 4);
        if (pontos <= 0 || pontos > MAX_PONTOS || b.Length < 12 + pontos * 12) return null;
        float[] offsets = new float[pontos];
        for (int i = 0; i < pontos; i++) offsets[i] = BitConverter.ToSingle(b, 12 + i * 12 + 8);
        return offsets;
    }

    // Quantos pontos da curva lida diferem da curva do perfil (mais de 1 MHz);
    // -1 se as duas tiverem quantidades de pontos diferentes
    public static int PontosDiferentes(int[] curvaKhz, float[] perfilMhz) {
        if (curvaKhz == null || perfilMhz == null || curvaKhz.Length != perfilMhz.Length) return -1;
        int n = 0;
        for (int i = 0; i < curvaKhz.Length; i++)
            if (Math.Abs(curvaKhz[i] / 1000.0 - perfilMhz[i]) > 1.0) n++;
        return n;
    }
}
"@
}

function Numero-Perfil([string]$p) { if ($p -match '(\d)$') { [int]$Matches[1] } else { $null } }

function Texto-Mhz([int]$khz) { "{0:+0;-0;0} MHz" -f [int][math]::Round($khz / 1000.0) }

# Campos de um perfil no arquivo de perfis do MSI Afterburner (@{} se o perfil nao
# estiver salvo; $null se o arquivo nao existir)
function Ler-CamposPerfil([int]$numero) {
    $pasta = Join-Path (Split-Path -Parent $MsiAfterburner) "Profiles"
    $arq = Get-ChildItem -Path $pasta -Filter "VEN_10DE*.cfg" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $arq) { return $null }
    $campos = @{}
    $naSecao = $false
    foreach ($l in [IO.File]::ReadAllLines($arq.FullName)) {
        if ($l.StartsWith("[")) { $naSecao = ($l.Trim() -eq "[Profile$numero]"); continue }
        if ($naSecao -and $l -match '^(\w+)=(.*)$') { $campos[$Matches[1]] = $Matches[2].Trim() }
    }
    return $campos
}

# Aplicado: $true (o perfil do modo rede esta em vigor), $false (algum valor difere)
# ou $null (nao deu para verificar). Texto: valores atuais da placa ou o motivo.
# Ms: duracao da verificacao (memoria do MSI Afterburner + arquivo de perfis).
function Verificar-PerfilRede {
    $t = [Diagnostics.Stopwatch]::StartNew()
    $res = [pscustomobject]@{ Aplicado = $null; Texto = ""; Ms = $null }
    $nome = Nome-Perfil $PerfilRede
    try {
        $lidos = [MemoriaAfterburner]::Ler()
        if (-not $lidos.Lido) { $res.Texto = $lidos.Erro; return $res }
        $campos = Ler-CamposPerfil (Numero-Perfil $PerfilRede)
        if ($null -eq $campos) { $res.Texto = "arquivo de perfis nao encontrado"; return $res }
        $faltam = @("PowerLimit", "MemClkBoost", "CoreVoltageBoost", "VFCurve" | Where-Object { "$($campos[$_])" -notmatch '\S' })
        if ($faltam.Count -eq 4) { $res.Texto = "$nome nao esta salvo no arquivo de perfis"; return $res }
        if ($faltam.Count -gt 0) { $res.Texto = "$nome sem $($faltam -join ', ') no arquivo de perfis"; return $res }
        $curva = [MemoriaAfterburner]::CurvaDoPerfil($campos.VFCurve)
        if ($null -eq $curva) { $res.Texto = "curva VF do $nome invalida no arquivo de perfis"; return $res }
        if ($null -eq $lidos.CurvaKhz) { $res.Texto = "curva VF nao encontrada na memoria do MSI Afterburner"; return $res }

        $curvaIgual = [MemoriaAfterburner]::PontosDiferentes($lidos.CurvaKhz, $curva) -eq 0
        $res.Aplicado = $lidos.Potencia -eq [int]$campos.PowerLimit -and
                        (Texto-Mhz $lidos.MemoriaKhz) -eq (Texto-Mhz ([int]$campos.MemClkBoost)) -and
                        $lidos.Tensao -eq [int]$campos.CoreVoltageBoost -and $curvaIgual
        # Valores atuais da placa (a curva so pode ser mostrada como igual ou diferente da do perfil)
        $res.Texto = "potencia $($lidos.Potencia)%, memoria $(Texto-Mhz $lidos.MemoriaKhz), tensao $($lidos.Tensao)%, " +
                     "curva do nucleo $(if ($curvaIgual) { 'igual' } else { 'diferente' })"
        return $res
    } catch {
        $res.Texto = "erro na verificacao: $($_.Exception.Message)"
        return $res
    } finally {
        $res.Ms = $t.ElapsedMilliseconds
    }
}

# Modo rede: verifica (leitura) se o perfil do modo rede ja esta aplicado e so envia o
# comando se nao estiver ou se nao der para verificar. Na inicializacao recebe a
# verificacao feita para o cabecalho do log (o tempo mostrado e o dela). Devolve a
# troca iniciada (ou $null).
function Iniciar-PerfilRede($verificacao) {
    if (-not $UsarMsiAfterburner) { return $null }
    if ($null -eq $verificacao) { $verificacao = Verificar-PerfilRede }
    $nome = Nome-Perfil $PerfilRede
    $detalhe = "$($verificacao.Texto), lido em $($verificacao.Ms) ms"
    if ($verificacao.Aplicado -eq $true) {
        Log-Acao "MSI Afterburner: $nome ja estava aplicado ($detalhe)"
        return $null
    }
    if ($verificacao.Aplicado -eq $false) {
        Log-Acao "MSI Afterburner: $nome nao estava aplicado ($detalhe); enviando o $nome"
    } else {
        Log-Acao "MSI Afterburner: nao foi possivel verificar o $nome ($detalhe); enviando o $nome por seguranca"
    }
    return Iniciar-Perfil $PerfilRede
}

# ---------- Hibernacao (janela exibida no modo bateria) ----------
# No fim do modo bateria aparece uma janela com o botao "Hibernar agora", por
# cima das outras janelas e sem tirar o foco do jogo. Enquanto ela esta aberta,
# o atalho configurado hiberna o PC de qualquer lugar, inclusive dentro do jogo.
# A janela fecha sozinha quando a energia volta.
$script:hibernacaoPronta = $false
$script:hibernacaoMotivo = "(janela desativada)"
if ($OferecerHibernacao -and -not ($Mostrar -or $Medir)) {
    if (-not ("Hibernacao" -as [type])) {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class Hibernacao {
    [DllImport("powrprof.dll")] [return: MarshalAs(UnmanagedType.I1)]
    static extern bool IsPwrHibernateAllowed();
    [DllImport("powrprof.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.I1)]
    static extern bool SetSuspendState([MarshalAs(UnmanagedType.I1)] bool hibernar,
        [MarshalAs(UnmanagedType.I1)] bool forcar, [MarshalAs(UnmanagedType.I1)] bool semEventosDeDespertar);
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mod, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr processo, uint acesso, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string sistema, string nome, out long luid);
    [StructLayout(LayoutKind.Sequential, Pack = 4)] struct Privilegio { public int Quantidade; public long Luid; public int Atributos; }
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool desativarTodos, ref Privilegio novo, int tamanho, IntPtr anterior, IntPtr tamanhoAnterior);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveScheme(IntPtr raiz, ref Guid esquema);

    const int ID_ATALHO = 0x5550;
    static Guid esquemaAntes;
    static bool trocarEsquemaAntes;
    static string nomeEsquemaAntes = "";
    static string[] programasAntes = new string[0];
    static JanelaHibernacao janela;
    static volatile string arquivoLog;
    public static string ArquivoLog { get { return arquivoLog; } set { arquivoLog = value; } }
    static uint modificadores, tecla;
    static bool atalhoRegistrado;
    static int ocupado;

    public static string Atalho = "";
    public static volatile string Resumo = "";      // ultima leitura do nobreak (para o log)
    public static volatile bool Solicitada = false;  // hibernacao pedida (o script registra o retorno)

    public static bool Permitida() { try { return IsPwrHibernateAllowed(); } catch { return false; } }

    // O que fazer antes de hibernar. esquema: GUID ("" = nao troca); programas: nomes separados por virgula
    public static string ConfigurarAntesDeHibernar(string esquema, string nomeEsquema, string programas) {
        string erro = "";
        trocarEsquemaAntes = false;
        if (!string.IsNullOrWhiteSpace(esquema)) {
            if (Guid.TryParse(esquema.Trim(), out esquemaAntes)) trocarEsquemaAntes = true;
            else erro = "esquema de energia invalido: " + esquema;
        }
        nomeEsquemaAntes = nomeEsquema ?? "";
        var lista = new System.Collections.Generic.List<string>();
        foreach (string parte in (programas ?? "").Split(',')) {
            string nome = parte.Trim();
            if (nome.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) nome = nome.Substring(0, nome.Length - 4);
            if (nome.Length > 0) lista.Add(nome);
        }
        programasAntes = lista.ToArray();
        return erro;
    }

    public static bool TrocaEsquemaAntes { get { return trocarEsquemaAntes; } }
    public static string ProgramasAntes { get { return string.Join(", ", programasAntes); } }

    // Prepara a janela (oculta) numa thread propria. Devolve "" ou a mensagem de erro.
    public static string Iniciar(string atalho, string log) {
        arquivoLog = log;
        Atalho = (atalho ?? "").Trim();
        modificadores = 0x4000;   // MOD_NOREPEAT
        tecla = 0;
        if (Atalho.Length > 0) {
            foreach (string parte in Atalho.Split('+')) {
                string p = parte.Trim();
                switch (p.ToLowerInvariant()) {
                    case "ctrl": case "control": modificadores |= 2; break;
                    case "alt":   modificadores |= 1; break;
                    case "shift": modificadores |= 4; break;
                    case "win":   modificadores |= 8; break;
                    default:
                        Keys k; int n;
                        if (int.TryParse(p, out n) || !Enum.TryParse(p, true, out k)) return "atalho invalido: " + Atalho;
                        tecla = (uint)k;
                        break;
                }
            }
            if (tecla == 0) return "atalho sem tecla: " + Atalho;
        }
        HabilitarPrivilegio();   // feito agora para nao gastar tempo na hora de hibernar

        var pronta = new ManualResetEvent(false);
        string erro = "";
        var thread = new Thread(() => {
            try {
                janela = new JanelaHibernacao();
                IntPtr h = janela.Handle;   // cria a janela, ainda oculta
            } catch (Exception e) {
                janela = null;
                erro = "nao foi possivel criar a janela: " + e.Message;
            } finally {
                pronta.Set();
            }
            if (janela != null) Application.Run();
        });
        thread.IsBackground = true;
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        pronta.WaitOne();
        return erro;
    }

    // Exibe a janela e registra o atalho. Devolve o texto para o log.
    public static string Mostrar() {
        return (string)janela.Invoke(new Func<string>(() => {
            Solicitada = false;
            if (tecla != 0 && !atalhoRegistrado)
                atalhoRegistrado = RegisterHotKey(janela.Handle, ID_ATALHO, modificadores, tecla);
            janela.Exibir(atalhoRegistrado ? Atalho : "");
            if (tecla == 0) return "exibida (sem atalho)";
            return atalhoRegistrado ? "exibida (atalho " + Atalho + ")"
                                    : "exibida (atalho " + Atalho + " indisponivel: ja usado por outro programa)";
        }));
    }

    // Fecha a janela e libera o atalho. Devolve true se ela estava aberta.
    public static bool Fechar() {
        return (bool)janela.Invoke(new Func<bool>(() => {
            bool estava = janela.Visible;
            Ocultar();
            return estava;
        }));
    }

    internal static void Ocultar() {
        if (atalhoRegistrado) { UnregisterHotKey(janela.Handle, ID_ATALHO); atalhoRegistrado = false; }
        janela.Hide();
    }

    internal static void Hibernar(string origem) {
        if (Interlocked.Exchange(ref ocupado, 1) == 1) return;
        try {
            Ocultar();
            string resumo = Resumo;
            var crono = Stopwatch.StartNew();
            Escrever("=== HIBERNACAO: SOLICITADA " + origem + (resumo.Length > 0 ? " (" + resumo + ")" : "") + " ===");
            if (trocarEsquemaAntes) AtivarEsquemaAntes(crono);
            if (programasAntes.Length > 0) FecharProgramas(crono);
            Acao(crono, "Hibernando");
            Solicitada = true;
            if (!SetSuspendState(true, false, false)) {
                Escrever("  ERRO: o Windows recusou a hibernacao (codigo " + Marshal.GetLastWin32Error() + "); tentando shutdown /h");
                try {
                    var psi = new ProcessStartInfo("shutdown.exe", "/h");
                    psi.UseShellExecute = false;
                    psi.CreateNoWindow = true;
                    Process.Start(psi);
                } catch (Exception e) {
                    Escrever("  ERRO: shutdown /h falhou: " + e.Message);
                }
            }
        } finally {
            Interlocked.Exchange(ref ocupado, 0);
        }
    }

    // A hibernacao compacta a memoria usando a CPU: com o esquema de economia
    // (processador no minimo), ela demora mais
    static void AtivarEsquemaAntes(Stopwatch crono) {
        var t = Stopwatch.StartNew();
        try {
            Guid g = esquemaAntes;
            uint r = PowerSetActiveScheme(IntPtr.Zero, ref g);
            if (r == 0) Acao(crono, "Esquema de energia: " + nomeEsquemaAntes + " (" + t.ElapsedMilliseconds + " ms)");
            else Acao(crono, "ERRO: esquema de energia nao alterado (codigo " + r + ")");
        } catch (Exception e) {
            Acao(crono, "ERRO ao alterar o esquema de energia: " + e.Message);
        }
    }

    // Fecha a forca (sem esperar o programa salvar nada) para liberar memoria
    // antes de hibernar. Espera no maximo 2 s pelo fim dos processos.
    static void FecharProgramas(Stopwatch crono) {
        var t = Stopwatch.StartNew();
        var encerrados = new System.Collections.Generic.List<Process>();
        foreach (string nome in programasAntes) {
            Process[] processos;
            try { processos = Process.GetProcessesByName(nome); } catch { continue; }
            foreach (Process p in processos) {
                try { p.Kill(); encerrados.Add(p); } catch { }
            }
        }
        int ainda = 0;
        foreach (Process p in encerrados) {
            long resta = 2000 - t.ElapsedMilliseconds;
            try { if (resta <= 0 || !p.WaitForExit((int)resta)) ainda++; } catch { }
        }
        string nomes = string.Join(", ", programasAntes);
        if (encerrados.Count == 0)
            Acao(crono, "Programas fechados: nenhum aberto (" + nomes + ")");
        else
            Acao(crono, string.Format("Programas fechados: {0} ({1} processos{2}, {3} ms)", nomes, encerrados.Count,
                ainda > 0 ? ", " + ainda + " ainda encerrando" : "", t.ElapsedMilliseconds));
    }

    static void Acao(Stopwatch crono, string msg) {
        Escrever(string.Format("  [+{0,5} ms] {1}", crono.ElapsedMilliseconds, msg));
    }

    static void HabilitarPrivilegio() {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return;   // ADJUST_PRIVILEGES | QUERY
        try {
            var p = new Privilegio();
            p.Quantidade = 1;
            p.Atributos = 2;                                                     // SE_PRIVILEGE_ENABLED
            if (LookupPrivilegeValue(null, "SeShutdownPrivilege", out p.Luid))
                AdjustTokenPrivileges(token, false, ref p, 0, IntPtr.Zero, IntPtr.Zero);
        } finally {
            CloseHandle(token);
        }
    }

    // Grava direto no log (a hibernacao pode comecar antes de o script ter a chance de gravar)
    static void Escrever(string msg) {
        string linha = string.Format("{0:yyyy-MM-dd HH:mm:ss.fff}  {1}", DateTime.Now, msg);
        try { Console.WriteLine(linha); } catch { }
        for (int i = 0; i < 3; i++) {
            try { File.AppendAllText(arquivoLog, linha + "\r\n", new UTF8Encoding(false)); return; }
            catch (IOException) { Thread.Sleep(5); }
            catch { return; }
        }
    }
}

public class JanelaHibernacao : Form {
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr depois, int x, int y, int cx, int cy, uint flags);

    readonly Label dica;
    readonly Button botao;

    public JanelaHibernacao() {
        Text = "UPS Modo Bateria";
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        MinimizeBox = false;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.None;
        BackColor = Color.FromArgb(32, 32, 32);
        ForeColor = Color.White;
        Font = new Font("Segoe UI", 11f);
        ClientSize = new Size(400, 160);

        var titulo = new Label();
        titulo.Text = "Queda de energia: nobreak na bateria";
        titulo.Font = new Font("Segoe UI", 12f, FontStyle.Bold);
        titulo.TextAlign = ContentAlignment.MiddleCenter;
        titulo.SetBounds(0, 12, 400, 30);

        botao = new Button();
        botao.Text = "Hibernar agora";
        botao.Font = new Font("Segoe UI", 13f, FontStyle.Bold);
        botao.FlatStyle = FlatStyle.Flat;
        botao.FlatAppearance.BorderSize = 0;
        botao.BackColor = Color.FromArgb(196, 43, 28);
        botao.ForeColor = Color.White;
        botao.Cursor = Cursors.Hand;
        botao.SetBounds(90, 52, 220, 54);
        botao.Click += (s, e) => BeginInvoke(new Action(() => Hibernacao.Hibernar("PELO BOTAO")));

        dica = new Label();
        dica.ForeColor = Color.FromArgb(190, 190, 190);
        dica.TextAlign = ContentAlignment.MiddleCenter;
        dica.SetBounds(0, 118, 400, 28);

        Controls.Add(titulo);
        Controls.Add(botao);
        Controls.Add(dica);
        AcceptButton = botao;   // com a janela em foco, Enter hiberna
    }

    // Nao tira o foco do jogo ao aparecer
    protected override bool ShowWithoutActivation { get { return true; } }

    // Sempre por cima das outras janelas (sem usar TopMost, que ativaria a janela)
    protected override CreateParams CreateParams {
        get { var cp = base.CreateParams; cp.ExStyle |= 0x00000008; return cp; }   // WS_EX_TOPMOST
    }

    public void Exibir(string atalho) {
        dica.Text = atalho.Length > 0 ? "ou pressione " + atalho : "";
        Rectangle area = Screen.PrimaryScreen.WorkingArea;
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Top + (area.Height - Height) / 2);
        if (!Visible) Show();
        // HWND_TOPMOST; NOSIZE | NOMOVE | NOACTIVATE | SHOWWINDOW
        SetWindowPos(Handle, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040);
    }

    protected override bool ProcessDialogKey(Keys tecla) {
        if (tecla == Keys.Escape) { Hibernacao.Ocultar(); return true; }   // Esc fecha
        return base.ProcessDialogKey(tecla);
    }

    protected override void OnFormClosing(FormClosingEventArgs e) {
        if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hibernacao.Ocultar(); }   // o X so esconde
        base.OnFormClosing(e);
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312) {   // WM_HOTKEY
            BeginInvoke(new Action(() => Hibernacao.Hibernar("PELO ATALHO (" + Hibernacao.Atalho + ")")));
            return;
        }
        base.WndProc(ref m);
    }
}
"@
    }
    $erro = [Hibernacao]::Iniciar($AtalhoHibernacao, $Log)
    if (-not $erro) {
        $erro = [Hibernacao]::ConfigurarAntesDeHibernar($EsquemaAntesDeHibernar, (Nome-Esquema $EsquemaAntesDeHibernar), $FecharAntesDeHibernar)
    }
    if ($erro) { $script:hibernacaoMotivo = "ERRO: $erro" } else { $script:hibernacaoPronta = $true }
}

function Texto-Hibernacao {
    if (-not $script:hibernacaoPronta) { return $script:hibernacaoMotivo }
    if (-not [Hibernacao]::Permitida()) { return "desativada no Windows (ative com: powercfg /h on)" }
    $atalho = if ([Hibernacao]::Atalho) { "atalho $([Hibernacao]::Atalho)" } else { "sem atalho" }
    $antes = @()
    if ([Hibernacao]::TrocaEsquemaAntes) { $antes += "esquema $(Nome-Esquema $EsquemaAntesDeHibernar)" }
    if ([Hibernacao]::ProgramasAntes) { $antes += "fecha $([Hibernacao]::ProgramasAntes)" }
    $textoAntes = if ($antes.Count) { "; antes de hibernar: " + ($antes -join ", ") } else { "" }
    "disponivel (janela no modo bateria, $atalho$textoAntes)"
}

function Mostrar-JanelaHibernacao {
    if (-not $script:hibernacaoPronta) { return }
    if (-not [Hibernacao]::Permitida()) {
        Log-Acao "Janela de hibernacao: nao exibida (hibernacao desativada no Windows; ative com: powercfg /h on)"
        return
    }
    $t = [Diagnostics.Stopwatch]::StartNew()
    try {
        $texto = [Hibernacao]::Mostrar()
        Log-Acao ("Janela de hibernacao: {0} ({1} ms)" -f $texto, $t.ElapsedMilliseconds)
    } catch {
        Log-Acao "ERRO ao exibir a janela de hibernacao: $($_.Exception.Message)"
    }
}

function Fechar-JanelaHibernacao {
    if (-not $script:hibernacaoPronta) { return }
    try { if ([Hibernacao]::Fechar()) { Log-Acao "Janela de hibernacao: fechada" } } catch {}
}

function Texto-Duracao([double]$seg) {
    $s = [int][math]::Round($seg)
    if ($s -lt 60) { return "$s s" }
    if ($s -lt 3600) { return "{0} min {1} s" -f [int][math]::Floor($s / 60), ($s % 60) }
    "{0} h {1} min" -f [int][math]::Floor($s / 3600), [int][math]::Floor(($s % 3600) / 60)
}

# Sequencias completas de cada modo. As quatro acoes comecam ao mesmo tempo, em
# segundo plano; a mais lenta (MSI Afterburner) e disparada primeiro. Cada acao
# registra no log o momento em que terminou.
function Aplicar-ModoBateria {
    $perfil  = Iniciar-Perfil $PerfilBateria       # MSI Afterburner (sem leitura previa)
    $fps     = Iniciar-LimiteFps $FpsBateria       # limite de FPS
    $esquema = Iniciar-Esquema $EsquemaBateria     # esquema de energia
    $brilho  = Iniciar-Brilho $BrilhoBateria       # brilho do monitor
    Concluir-Esquema $esquema
    Concluir-Brilho $brilho
    Concluir-LimiteFps $fps
    Concluir-Perfil $perfil
    Mostrar-JanelaHibernacao                       # janela de hibernacao, depois das acoes
}

function Aplicar-ModoRede($verificacao) {
    $fps     = Iniciar-LimiteFps $FpsRede -LerAntes       # cada acao le o valor atual
    $esquema = Iniciar-Esquema $EsquemaRede -LerAntes     # e so altera o que estiver
    $brilho  = Iniciar-Brilho $BrilhoRede -LerAntes       # diferente da configuracao
    $perfil  = Iniciar-PerfilRede $verificacao            # confere o perfil (memoria do MSI Afterburner) enquanto as outras rodam
    Concluir-Esquema $esquema
    Concluir-Brilho $brilho
    Concluir-LimiteFps $fps
    Concluir-Perfil $perfil
    Fechar-JanelaHibernacao                               # fecha a janela de hibernacao
}

# ---------- Aquecimento ----------
# Numa sessao nova, a primeira chamada de cada acao e bem mais lenta que as
# seguintes (carga e compilacao do codigo): no log, so disparar o MSI Afterburner
# levava 150 a 170 ms na primeira queda e 11 ms depois. Para a primeira queda nao
# pagar esse custo, o script prepara agora o codigo das acoes (sem executar
# nenhuma), dispara um processo inofensivo pelo mesmo caminho do MSI Afterburner
# e passa uma vez pelo registro de uma troca, que e descartado sem ir para o log.
if (-not ($Mostrar -or $Medir)) {
    $tiposAquecer = @([Brilho], [Lancador])
    if ($script:rivaTunerStatisticsServerDisponivel) { $tiposAquecer += [RivaTunerStatisticsServer] }
    if ($script:hibernacaoPronta) { $tiposAquecer += [Hibernacao] }
    if ($UsarMsiAfterburner) { $tiposAquecer += [MemoriaAfterburner] }
    foreach ($tipo in $tiposAquecer) { [void][Aquecimento]::Preparar($tipo) }
    Iniciar-Troca "aquecimento"
    [void](Iniciar-Processo "$env:SystemRoot\System32\cmd.exe" "/c exit" 2000).GetAwaiter().GetResult()
    Log-Acao "aquecimento"
    $script:bufferLog  = $null
    $script:cronoTroca = $null
}

# ---------- Modo teste do modo bateria (sem MSI Afterburner) ----------
if ($TestarEconomia) {
    $UsarMsiAfterburner = $false
    $situacao = Ler-SituacaoAtual
    Write-Host ("Limite de FPS: {0} | esquema de energia: {1} | brilho: {2}" -f `
        (Texto-Fps $situacao.Fps), (Nome-Esquema $situacao.Esquema), $(if ($situacao.Brilho -ge 0) { $situacao.Brilho } else { "?" }))
    Iniciar-Troca "=== TESTE: modo bateria ==="
    Aplicar-ModoBateria
    Concluir-Troca "Modo bateria aplicado"
    Read-Host "Pressione Enter para voltar ao normal"
    Iniciar-Troca "=== TESTE: modo rede ==="
    Aplicar-ModoRede $null
    Concluir-Troca "Modo rede restaurado"
    exit 0
}

# ---------- Modo descoberta ----------
if ($Mostrar) {
    $json = Ler-RespostaNobreak
    $r = if ($null -ne $json) { try { $json | ConvertFrom-Json } catch { $null } }
    if ($null -eq $r) {
        Write-Host "Nao consegui ler $url . O Supervise 8 esta rodando? O DeviceId esta certo?"
        exit 1
    }
    $r | ConvertTo-Json -Depth 8
    exit 0
}

# ---------- Modo medicao ----------
if ($Medir) {
    Write-Host "Consultando a cada 50 ms. Cada linha = os dados do Supervise mudaram. Ctrl+C para sair."
    $anterior = $null
    $ultimaMudanca = $null
    $intervalos = New-Object System.Collections.Generic.List[double]
    while ($true) {
        # Compara todos os dados de device.vars (nao so os tres usados pelo monitoramento)
        $json = Ler-RespostaNobreak
        $r = if ($null -ne $json) { try { ($json | ConvertFrom-Json).device.vars } catch { $null } }
        if ($null -ne $r) {
            $atual = $r | ConvertTo-Json -Compress -Depth 5
            if ($atual -ne $anterior) {
                $agora = Get-Date
                $delta = if ($ultimaMudanca) { ($agora - $ultimaMudanca).TotalMilliseconds } else { 0 }
                if ($ultimaMudanca) { $intervalos.Add($delta) }
                $media = if ($intervalos.Count) { ($intervalos | Measure-Object -Average).Average } else { 0 }
                "{0:HH:mm:ss.fff}  +{1,6:N0} ms  (media {2,6:N0} ms)  {3}" -f `
                    $agora, $delta, $media, (Resumo-Nobreak $r) | Write-Host
                $anterior = $atual
                $ultimaMudanca = $agora
            }
        }
        Start-Sleep -Milliseconds 50
    }
}

# ---------- Monitoramento ----------
$situacao = Ler-SituacaoAtual

# Situacao atual na inicializacao
$leituraInicial = $null
for ($i = 0; $i -lt 3 -and $null -eq $leituraInicial; $i++) {
    $leituraInicial = Ler-Nobreak
    if ($null -eq $leituraInicial) { Start-Sleep -Milliseconds 500 }
}

$modoInicial = $null
Escrever-Log "=== UPS-MODO-BATERIA: INICIANDO MONITORAMENTO DO NOBREAK ==="
Escrever-Item "Configuracao" $origemConfig
Escrever-Item "Log" ("{0} (mensal, {1})" -f $Log, $(if ($MesesLogMantidos -gt 0) { "mantendo $MesesLogMantidos meses" } else { "mantendo todos os meses" }))
if ($null -ne $leituraInicial -and $null -ne $leituraInicial.vInput) {
    $modoInicial = if ([double]$leituraInicial.vInput -lt $TensaoMinimaRede) { "bateria" } else { "rede" }
    Escrever-Item "Modo atual" $modoInicial
    Escrever-Item "Nobreak" (Resumo-Nobreak $leituraInicial)
} else {
    Escrever-Item "Modo atual" "desconhecido"
    Escrever-Item "Nobreak" "sem resposta da API do Supervise ($url)"
}
Escrever-Item "Limite de FPS" $(if ($script:rivaTunerStatisticsServerDisponivel) { "$(Texto-Fps $situacao.Fps) (RivaTuner Statistics Server, perfil Global)" } else { $script:rivaTunerStatisticsServerMotivo })
$script:perfilRedeVerificado = if ($UsarMsiAfterburner) { Verificar-PerfilRede } else { $null }
Escrever-Item "MSI Afterburner" $(if (-not $script:perfilRedeVerificado) { "(troca de perfil desativada)" } else {
    $situacaoPerfil = switch ($script:perfilRedeVerificado.Aplicado) { $true { "aplicado" } $false { "nao aplicado" } default { "nao verificado" } }
    "$(Nome-Perfil $PerfilRede) do modo rede $situacaoPerfil ($($script:perfilRedeVerificado.Texto))" })
Escrever-Item "Esquema de energia" (Nome-Esquema $situacao.Esquema)
Escrever-Item "Brilho do monitor" $(if ($situacao.Brilho -ge 0) { "$($situacao.Brilho)" } else { "? (DDC/CI sem resposta)" })
Escrever-Item "Hibernacao" (Texto-Hibernacao)

# Aplica o modo rede na inicializacao (energia normal), pulando o que ja estiver correto
$script:redeInicialAplicada = $false
function Aplicar-RedeAoIniciar($r) {
    if (-not $AplicarRedeAoIniciar -or $script:redeInicialAplicada) { return }
    $script:redeInicialAplicada = $true
    Iniciar-Troca "=== MODO REDE: APLICADO NA INICIALIZACAO ($(Resumo-Nobreak $r)) ==="
    Aplicar-ModoRede $script:perfilRedeVerificado  # usa a verificacao feita na situacao atual
    Concluir-Troca "Modo rede aplicado"
}

if ($null -ne $leituraInicial -and $modoInicial -eq "rede") { Aplicar-RedeAoIniciar $leituraInicial }

$estadoAtual    = $null   # "rede" ou "bateria"
$candidato      = $null
$contagem       = 0
$semResposta    = $null   # cronometro desde a primeira leitura sem resposta da API
$avisoFalhas    = $false  # ja avisou que a API esta sem resposta (depois de 5 s)
$ultimaVolta    = [DateTime]::UtcNow

while ($true) {
    # Volta da hibernacao: o loop fica parado enquanto o PC esta hibernado
    $agoraUtc = [DateTime]::UtcNow
    if ($script:hibernacaoPronta -and [Hibernacao]::Solicitada -and ($agoraUtc - $ultimaVolta).TotalSeconds -gt 5) {
        [Hibernacao]::Solicitada = $false
        $textoEspera = if ($EsperaAoRetomarSeg -gt 0) { "; verificacao do nobreak retomada em $EsperaAoRetomarSeg s" } else { "" }
        Escrever-Log "=== HIBERNACAO: PC RETOMADO (hibernado por cerca de $(Texto-Duracao ($agoraUtc - $ultimaVolta).TotalSeconds)$textoEspera) ==="
        # O script volta de onde parou, ainda no modo bateria, mas o PC nao esta mais
        # como ele deixou: antes de hibernar o esquema foi trocado, a janela e o atalho
        # foram desativados, e o monitor pode ter voltado ao proprio brilho. A proxima
        # leitura reaplica o modo do momento: o modo bateria inteiro, com a janela, se a
        # queda continua, ou o modo rede, se a energia voltou.
        if ($null -ne $estadoAtual) { $estadoAtual = "retomado" }
        $candidato = $null
        $contagem  = 0
        # Antes, espera $EsperaAoRetomarSeg (hibernacao.esperaAoRetomarSeg, padrao 60 s).
        # Logo depois de ligar, o Supervise ainda devolve os dados de antes de hibernar e
        # depois fica alguns segundos sem responder (cerca de 14 s nos testes), e o
        # monitor, ainda acordando, volta ao proprio brilho e perde o brilho enviado.
        if ($EsperaAoRetomarSeg -gt 0) {
            Start-Sleep -Seconds $EsperaAoRetomarSeg
            $agoraUtc = [DateTime]::UtcNow
        }
    }
    $ultimaVolta = $agoraUtc

    $r = Ler-Nobreak

    if ($null -eq $r -or $null -eq $r.vInput) {
        # Conta o tempo, e nao as leituras: cada leitura sem resposta pode levar o timeout inteiro
        if ($null -eq $semResposta) { $semResposta = [Diagnostics.Stopwatch]::StartNew() }
        if (-not $avisoFalhas -and $semResposta.ElapsedMilliseconds -ge 5000) {
            $avisoFalhas = $true
            Escrever-Log "Aviso: API do Supervise sem resposta (mantendo o modo atual)"
        }
        Start-Sleep -Milliseconds $IntervaloMs
        continue
    }
    if ($avisoFalhas) { Escrever-Log "API do Supervise respondendo novamente" }
    $semResposta = $null
    $avisoFalhas = $false

    $vIn     = [double]$r.vInput
    $leitura = if ($vIn -lt $TensaoMinimaRede) { "bateria" } else { "rede" }
    if ($script:hibernacaoPronta -and $leitura -eq "bateria") { [Hibernacao]::Resumo = (Resumo-Nobreak $r) }

    if ($leitura -eq $candidato) { $contagem++ } else { $candidato = $leitura; $contagem = 1 }

    if ($contagem -ge $LeiturasParaConfirmar -and $leitura -ne $estadoAtual) {
        $anterior = $estadoAtual
        $estadoAtual = $leitura

        if ($leitura -eq "bateria") {
            $titulo = if ($anterior -eq "retomado") { "QUEDA CONTINUA APOS RETOMAR" } else { "QUEDA DE ENERGIA" }
            Iniciar-Troca "=== MODO BATERIA: $titulo ($(Resumo-Nobreak $r)) ==="
            Aplicar-ModoBateria                            # sem leituras previas
            Concluir-Troca "Modo bateria concluido"
        } elseif ($null -ne $anterior) {
            # So volta ao normal se antes estava em bateria
            Iniciar-Troca "=== MODO REDE: ENERGIA RESTABELECIDA ($(Resumo-Nobreak $r)) ==="
            Aplicar-ModoRede $null                         # com leitura previa de cada item
            Concluir-Troca "Modo rede concluido"
        } elseif ($null -eq $leituraInicial) {
            # A API nao respondeu na inicializacao: registra o modo assim que ela responder
            Escrever-Item "Modo atual" $leitura
            Escrever-Item "Nobreak" (Resumo-Nobreak $r)
            if ($leitura -eq "rede") { Aplicar-RedeAoIniciar $r }
        }
    }

    Start-Sleep -Milliseconds $IntervaloMs
}
