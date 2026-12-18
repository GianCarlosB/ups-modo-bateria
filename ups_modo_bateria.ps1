# ups_modo_bateria.ps1  (projeto ups-modo-bateria)
# Monitora o nobreak Ragtech pela API local do Supervise 8.
#
# Quando o nobreak entra no modo bateria, reduz o consumo do PC nesta ordem:
#   1) limita o FPS dos jogos pelo RivaTuner Statistics Server, na hora, com o jogo aberto
#   2) troca o perfil do MSI Afterburner (placa de video em economia)
#   3) reduz o brilho do monitor (DDC/CI)
#   4) ativa o esquema de energia "Economia de energia" do Windows (CPU no minimo)
#   (sem nenhuma leitura previa; brilho e esquema de energia em paralelo;
#   o log mostra so o estado aplicado)
#   5) mostra a janela "Hibernar agora" (sem tirar o foco do jogo); enquanto ela
#      esta aberta, o atalho configurado (padrao: Pause) hiberna o PC de qualquer
#      lugar, inclusive dentro do jogo. Antes de hibernar, troca o esquema de
#      energia para "Alto desempenho" (a hibernacao compacta a memoria usando a
#      CPU) e fecha a forca os programas configurados (padrao: Google Chrome),
#      para gravar menos memoria no disco
# Quando a energia volta, tudo volta as configuracoes do modo rede, lendo antes
# cada item e alterando so o que estiver diferente, e a janela de hibernacao fecha.
# Ao iniciar com energia normal, aplica as configuracoes do modo rede (para nao
# ficar preso no modo economia depois de desligar o PC durante uma queda),
# pulando o que ja estiver correto.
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
    [int]$IntervaloMs = 100,             # intervalo entre leituras
    [int]$TimeoutMs = 1000,              # espera maxima por resposta da API
    [int]$LeiturasParaConfirmar = 1,     # leituras iguais seguidas antes de trocar de modo

    # ----- Recursos (liga/desliga) -----
    [bool]$UsarRivaTunerStatisticsServer = $true,
    [string]$RivaTunerStatisticsServerHooks = "${env:ProgramFiles(x86)}\RivaTuner Statistics Server\RTSSHooks64.dll",
    [bool]$UsarMsiAfterburner = $true,
    [string]$MsiAfterburner = "${env:ProgramFiles(x86)}\MSI Afterburner\MSIAfterburner.exe",
    [bool]$TrocarEsquema = $true,
    [bool]$AjustarBrilho = $true,
    [int]$ReleituraBrilhoSeg = 60,       # releitura do brilho com energia normal
    [bool]$OferecerHibernacao = $true,   # janela "Hibernar agora" no fim do modo bateria
    [string]$AtalhoHibernacao = "Pause", # tecla que hiberna enquanto a janela esta aberta ("" = sem atalho)
    # Antes de hibernar: esquema de energia para acelerar a hibernacao ("" = nao troca)
    # e programas fechados a forca para liberar memoria (nomes separados por virgula; "" = nenhum)
    [string]$EsquemaAntesDeHibernar = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c",   # Alto desempenho
    [string]$FecharAntesDeHibernar = "chrome",

    # ----- Modo rede (energia normal) -----
    [int]$FpsRede = 165,                                              # limite de FPS do RivaTuner Statistics Server (0 = sem limite)
    [string]$PerfilRede = "1",                                        # perfil do MSI Afterburner (1 a 5)
    [string]$EsquemaRede = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c",    # Alto desempenho
    [int]$BrilhoRede = 90,               # so se nao der para ler o brilho antes da queda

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
    "msiAfterburner.modoRede.perfil"                  = "PerfilRede"
    "msiAfterburner.modoBateria.perfil"               = "PerfilBateria"
    "esquemaEnergia.ativo"                            = "TrocarEsquema"
    "esquemaEnergia.modoRede.esquema"                 = "EsquemaRede"
    "esquemaEnergia.modoBateria.esquema"              = "EsquemaBateria"
    "brilhoMonitor.ativo"                             = "AjustarBrilho"
    "brilhoMonitor.releituraSeg"                      = "ReleituraBrilhoSeg"
    "brilhoMonitor.modoRede.brilho"                   = "BrilhoRede"
    "brilhoMonitor.modoBateria.brilho"                = "BrilhoBateria"
    "hibernacao.ativo"                                = "OferecerHibernacao"
    "hibernacao.atalho"                               = "AtalhoHibernacao"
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

$url = "$ApiBase/$DeviceId"

# Prioridade alta: com um jogo usando 100% da CPU, o script nao fica "na fila"
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'High' } catch {}

# Cliente HTTP reaproveitado entre as leituras (evita abrir conexao nova a cada consulta)
Add-Type -AssemblyName System.Net.Http
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)

# ---------- Log ----------
# Durante uma troca de modo, as linhas ficam em memoria (com o horario exato de
# cada acao) e so sao gravadas no arquivo no fim, para nao atrasar as acoes.
$script:bufferLog = $null
$script:cronoTroca = $null

function Escrever-Log([string]$msg) {
    $linha = "{0:yyyy-MM-dd HH:mm:ss.fff}  {1}" -f (Get-Date), $msg
    if ($null -ne $script:bufferLog) { [void]$script:bufferLog.Add($linha); return }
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

# Resumo padrao da leitura do nobreak
function Resumo-Nobreak($r) {
    "entrada {0} V, bateria {1}%, saida {2}" -f (Num $r.device.vars.vInput), (Num $r.device.vars.cBattery), (Num $r.device.vars.pOutput)
}

# Registra uma acao com o tempo decorrido desde a deteccao da mudanca
function Log-Acao([string]$msg) {
    if ($script:cronoTroca) {
        Escrever-Log ("  [+{0,5} ms] {1}" -f $script:cronoTroca.ElapsedMilliseconds, $msg)
    } else {
        Escrever-Log $msg
    }
}

function Iniciar-Troca([string]$titulo) {
    $script:bufferLog  = New-Object System.Collections.Generic.List[string]
    $script:cronoTroca = [Diagnostics.Stopwatch]::StartNew()
    Escrever-Log $titulo
}

function Concluir-Troca([string]$titulo) {
    Log-Acao $titulo
    $linhas = $script:bufferLog
    $script:bufferLog  = $null
    $script:cronoTroca = $null
    if ($linhas -and $linhas.Count) {
        Atualizar-ArquivoLog
        $linhas | ForEach-Object { Write-Host $_ }
        try { Add-Content -Path $Log -Value $linhas -Encoding UTF8 } catch {}
    }
}

Limpar-Logs

function Ler-Nobreak {
    try {
        $json = $http.GetStringAsync($url).GetAwaiter().GetResult()
        return $json | ConvertFrom-Json
    } catch {
        return $null
    }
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
using System.Runtime.InteropServices;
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
}
"@
    }
    $script:rivaTunerStatisticsServerDisponivel = $true
}

$script:fpsConhecido = -1   # ultimo limite de FPS conhecido (lido com energia normal ou aplicado)

function Texto-Fps([int]$fps) { if ($fps -eq 0) { "sem limite" } elseif ($fps -lt 0) { "?" } else { "$fps fps" } }

function Ler-LimiteFps {
    if (-not $script:rivaTunerStatisticsServerDisponivel) { return -1 }
    try { return [RivaTunerStatisticsServer]::LerLimite() } catch { return -1 }
}

# Define o limite global de FPS.
#  Sem -LerAntes (modo bateria): aplica direto, sem leitura previa; o log mostra
#  so o valor aplicado.
#  Com -LerAntes (modo rede): le o valor atual e so altera se for diferente.
function Definir-LimiteFps([int]$fps, [switch]$LerAntes) {
    if (-not $UsarRivaTunerStatisticsServer) { return }
    if (-not $script:rivaTunerStatisticsServerDisponivel) { Log-Acao "ERRO: limite de FPS nao alterado: $($script:rivaTunerStatisticsServerMotivo)"; return }
    $t = [Diagnostics.Stopwatch]::StartNew()
    if ($LerAntes) {
        $de = Ler-LimiteFps
        if ($de -eq $fps) {
            $script:fpsConhecido = $de
            Log-Acao "Limite de FPS (RivaTuner Statistics Server): ja estava em $(Texto-Fps $fps) (lido em $($t.ElapsedMilliseconds) ms)"
            return
        }
    }
    try {
        if ([RivaTunerStatisticsServer]::DefinirLimite($fps)) {
            $script:fpsConhecido = $fps
            if ($LerAntes) {
                Log-Acao ("Limite de FPS (RivaTuner Statistics Server): {0} -> {1} ({2} ms)" -f (Texto-Fps $de), (Texto-Fps $fps), $t.ElapsedMilliseconds)
            } else {
                Log-Acao ("Limite de FPS (RivaTuner Statistics Server): {0} ({1} ms)" -f (Texto-Fps $fps), $t.ElapsedMilliseconds)
            }
        } else {
            Log-Acao "ERRO: o RivaTuner Statistics Server nao aceitou o limite de FPS ($fps)"
        }
    } catch {
        Log-Acao "ERRO ao alterar o limite de FPS no RivaTuner Statistics Server: $($_.Exception.Message)"
    }
}

# ---------- Esquema de energia e brilho do monitor ----------
if (-not ("Brilho" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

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
        public int De = -1;          // brilho lido antes (-1 = nao lido)
        public int Para;
        public bool Alterado;
        public bool Ok;
        public long Ms;
    }

    // Aplica o brilho em segundo plano (em paralelo com o esquema de energia).
    // lerAntes = true: le o brilho atual e so altera se for diferente.
    public static System.Threading.Tasks.Task<Resultado> AplicarAsync(uint alvo, bool lerAntes) {
        return System.Threading.Tasks.Task.Run(() => {
            System.Diagnostics.Stopwatch sw = System.Diagnostics.Stopwatch.StartNew();
            Resultado r = new Resultado();
            r.Para = (int)alvo;
            if (lerAntes) {
                r.De = Ler();
                if (r.De == (int)alvo) { r.Ok = true; r.Ms = sw.ElapsedMilliseconds; return r; }
            }
            r.Ok = Definir(alvo);
            r.Alterado = r.Ok;
            r.Ms = sw.ElapsedMilliseconds;
            return r;
        });
    }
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

$script:esquemaAntesDaQueda = $null
$script:esquemaConhecido    = $null                   # ultimo esquema conhecido (lido com energia normal ou aplicado)
$script:cronoValores        = [Diagnostics.Stopwatch]::StartNew()
$script:brilhoAntesDaQueda  = -1
$script:brilhoConhecido     = -1                      # ultimo brilho lido com energia normal
$script:cronoBrilho         = [Diagnostics.Stopwatch]::StartNew()

function Ativar-Esquema([string]$de, [string]$para) {
    $t = [Diagnostics.Stopwatch]::StartNew()
    $r = [EsquemaEnergia]::Ativar([guid]$para)
    if ($r -eq 0) {
        $script:esquemaConhecido = $para
        if ($de) {
            Log-Acao ("Esquema de energia: {0} -> {1} ({2} ms)" -f (Nome-Esquema $de), (Nome-Esquema $para), $t.ElapsedMilliseconds)
        } else {
            Log-Acao ("Esquema de energia: {0} ({1} ms)" -f (Nome-Esquema $para), $t.ElapsedMilliseconds)
        }
        return $true
    }
    Log-Acao ("ERRO ao ativar o esquema de energia {0} (codigo {1}). Confira os GUIDs com: powercfg /list" -f (Nome-Esquema $para), $r)
    return $false
}

# Modo bateria: aplica direto, sem leitura previa (o log mostra so o esquema aplicado).
# Guarda o ultimo esquema conhecido para o caso de o esquema de rede nao existir.
function Entrar-EsquemaBateria {
    if (-not $TrocarEsquema) { return }
    $script:esquemaAntesDaQueda = $script:esquemaConhecido
    [void](Ativar-Esquema "" $EsquemaBateria)
}

# Modo rede: le o esquema atual e so altera se for diferente
function Entrar-EsquemaRede {
    if (-not $TrocarEsquema) { return }
    $t = [Diagnostics.Stopwatch]::StartNew()
    $atual = Esquema-Atual
    $script:esquemaConhecido = $atual
    if ($atual -eq $EsquemaRede) {
        Log-Acao "Esquema de energia: ja estava em $(Nome-Esquema $EsquemaRede) (lido em $($t.ElapsedMilliseconds) ms)"
        return
    }
    if (-not (Ativar-Esquema $atual $EsquemaRede)) {
        # Esquema de rede nao existe neste PC: volta para o que estava ativo antes da queda
        if ($script:esquemaAntesDaQueda -and $script:esquemaAntesDaQueda -ne $EsquemaBateria) {
            [void](Ativar-Esquema $atual $script:esquemaAntesDaQueda)
        }
    }
}

# Rele o brilho de tempos em tempos (so com energia normal), para a queda nao
# precisar esperar uma leitura do monitor
# Com energia normal, mantem atualizados os valores que o modo bateria usa sem
# ler na hora: brilho (para restaurar na volta) a cada $ReleituraBrilhoSeg e
# esquema de energia (reserva, caso o esquema de rede nao exista) a cada 5 s.
# Com -Forcar (inicializacao) tambem le o limite de FPS, para a situacao atual.
function Atualizar-BrilhoConhecido([switch]$Forcar) {
    if ($Forcar -and $script:rivaTunerStatisticsServerDisponivel) { $v = Ler-LimiteFps; if ($v -ge 0) { $script:fpsConhecido = $v } }
    if ($Forcar -or ($TrocarEsquema -and $script:cronoValores.Elapsed.TotalSeconds -ge 5)) {
        $script:esquemaConhecido = Esquema-Atual
        $script:cronoValores.Restart()
    }
    if (-not $AjustarBrilho -and -not $Forcar) { return }
    if ($Forcar -or $script:cronoBrilho.Elapsed.TotalSeconds -ge $ReleituraBrilhoSeg) {
        $v = [Brilho]::Ler()
        if ($v -ge 0) { $script:brilhoConhecido = $v }
        $script:cronoBrilho.Restart()
    }
}

# Inicia o ajuste de brilho em segundo plano e devolve a tarefa (ou $null)
#  Modo bateria: sem leitura previa (guarda o ultimo brilho conhecido para restaurar)
#  Modo rede: le o brilho atual e so altera se for diferente
function Iniciar-BrilhoBateria {
    if (-not $AjustarBrilho) { return $null }
    if ($script:brilhoConhecido -ge 0 -and $script:brilhoConhecido -ne $BrilhoBateria) {
        $script:brilhoAntesDaQueda = $script:brilhoConhecido
    }
    return [Brilho]::AplicarAsync([uint32]$BrilhoBateria, $false)
}

function Iniciar-BrilhoRede {
    if (-not $AjustarBrilho) { return $null }
    $alvo = if ($script:brilhoAntesDaQueda -ge 0) { $script:brilhoAntesDaQueda } else { $BrilhoRede }
    return [Brilho]::AplicarAsync([uint32]$alvo, $true)
}

# Espera o ajuste de brilho terminar e registra o resultado
function Concluir-Brilho($tarefa, [switch]$Rede) {
    if ($null -eq $tarefa) { return }
    $r = $tarefa.GetAwaiter().GetResult()
    if (-not $r.Ok) {
        Log-Acao "ERRO: o monitor nao aceitou o comando de brilho (DDC/CI ligado?)"
    } elseif (-not $r.Alterado) {
        Log-Acao "Brilho do monitor: ja estava em $($r.Para) (lido em $($r.Ms) ms)"
        $script:brilhoConhecido = $r.Para
    } elseif ($Rede) {
        $de = if ($r.De -ge 0) { $r.De } else { "?" }
        Log-Acao ("Brilho do monitor: {0} -> {1} ({2} ms)" -f $de, $r.Para, $r.Ms)
        $script:brilhoConhecido = $r.Para
    } else {
        Log-Acao ("Brilho do monitor: {0} ({1} ms)" -f $r.Para, $r.Ms)
        $script:brilhoConhecido = $r.Para
    }
    if ($Rede) {
        $script:brilhoAntesDaQueda = -1
        $script:cronoBrilho.Restart()
    }
}

# ---------- MSI Afterburner ----------
# Inicia a troca de perfil sem esperar (as outras acoes rodam em paralelo)
function Iniciar-Perfil([string]$perfil) {
    if (-not $UsarMsiAfterburner) { return $null }
    if (-not (Test-Path $MsiAfterburner)) {
        Log-Acao "ERRO: MSI Afterburner nao encontrado em '$MsiAfterburner'"
        return $null
    }
    $t = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $MsiAfterburner -ArgumentList (Argumento-Perfil $perfil) -PassThru
    try { $p.PriorityClass = 'High' } catch {}
    Log-Acao "MSI Afterburner: comando do $(Nome-Perfil $perfil) enviado"
    return [pscustomobject]@{ Processo = $p; Tempo = $t; Perfil = $perfil }
}

function Concluir-Perfil($troca) {
    if ($null -eq $troca) { return }
    while (-not $troca.Processo.HasExited -and $troca.Tempo.ElapsedMilliseconds -lt 5000) {
        Start-Sleep -Milliseconds 10
    }
    if ($troca.Processo.HasExited) {
        Log-Acao ("MSI Afterburner: {0} aplicado ({1} ms)" -f (Nome-Perfil $troca.Perfil), $troca.Tempo.ElapsedMilliseconds)
    } else {
        Log-Acao ("MSI Afterburner: {0} enviado, sem confirmacao em 5 s (o MSI Afterburner estava aberto?)" -f (Nome-Perfil $troca.Perfil))
    }
}

# Deteccao do perfil atual: o MSI Afterburner nao informa o perfil ativo, entao o
# script le o limite de potencia em vigor na placa (nvidia-smi, instalado com o
# driver da NVIDIA; so leitura) e compara com o PowerLimit de cada perfil salvo
# no arquivo de perfis do MSI Afterburner (Profiles\VEN_10DE*.cfg).
function Numero-Perfil([string]$p) { if ($p -match '(\d)$') { [int]$Matches[1] } else { $null } }

function Ler-LimitePotencia {
    # Devolve o limite de potencia em vigor, em % do limite padrao da placa, ou $null
    $exe = (Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue).Source
    if (-not $exe) { $exe = "$env:SystemRoot\System32\nvidia-smi.exe" }
    if (-not (Test-Path $exe)) { return $null }
    $ic = [Globalization.CultureInfo]::InvariantCulture
    foreach ($campo in @("enforced.power.limit", "power.limit")) {
        try {
            $linha = & $exe "--query-gpu=$campo,power.default_limit" "--format=csv,noheader,nounits" 2>$null |
                Select-Object -First 1
            $partes = @("$linha".Split(',') | ForEach-Object { $_.Trim() })
            if ($partes.Count -lt 2) { continue }
            $atual  = [double]::Parse($partes[0], $ic)
            $padrao = [double]::Parse($partes[1], $ic)
            if ($padrao -gt 0) { return [int][math]::Round($atual / $padrao * 100) }
        } catch { }
    }
    return $null
}

function Ler-LimitesPerfis {
    # Devolve @{ numeroDoPerfil = PowerLimit } lido do arquivo de perfis do MSI Afterburner
    $limites = @{}
    $pasta = Join-Path (Split-Path -Parent $MsiAfterburner) "Profiles"
    $arq = Get-ChildItem -Path $pasta -Filter "VEN_10DE*.cfg" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $arq) { return $limites }
    $secao = $null
    foreach ($l in (Get-Content -Path $arq.FullName -ErrorAction SilentlyContinue)) {
        if ($l -match '^\[Profile(\d)\]') { $secao = [int]$Matches[1]; continue }
        if ($l -match '^\[') { $secao = $null; continue }
        if ($null -ne $secao -and $l -match '^PowerLimit=(\d+)') { $limites[$secao] = [int]$Matches[1] }
    }
    return $limites
}

function Detectar-Perfil {
    $res = [pscustomobject]@{ Perfil = $null; Limite = $null; Texto = "" }
    $res.Limite = Ler-LimitePotencia
    if ($null -eq $res.Limite) { $res.Texto = "desconhecido (nao foi possivel ler o limite de potencia)"; return $res }
    $limites = Ler-LimitesPerfis
    if ($limites.Count -eq 0) { $res.Texto = "desconhecido (arquivo de perfis nao encontrado; limite de potencia $($res.Limite)%)"; return $res }
    $iguais = @($limites.Keys | Where-Object { [math]::Abs($limites[$_] - $res.Limite) -le 1 } | Sort-Object)
    if ($iguais.Count -eq 1) {
        $res.Perfil = $iguais[0]
        $res.Texto  = "perfil $($iguais[0]) (limite de potencia $($res.Limite)%)"
    } elseif ($iguais.Count -gt 1) {
        $res.Texto = "indefinido: perfis $($iguais -join ', ') tem o mesmo limite de potencia ($($res.Limite)%)"
    } else {
        $res.Texto = "nenhum perfil salvo (limite de potencia $($res.Limite)%)"
    }
    return $res
}

# Modo rede: detecta o perfil atual (leitura) e so envia o comando se for diferente.
# Devolve a troca iniciada (ou $null).
function Iniciar-PerfilRede($deteccao) {
    if (-not $UsarMsiAfterburner) { return $null }
    if ($null -eq $deteccao) { $deteccao = Detectar-Perfil }
    if ($null -ne $deteccao.Perfil -and $deteccao.Perfil -eq (Numero-Perfil $PerfilRede)) {
        Log-Acao "MSI Afterburner: $(Nome-Perfil $PerfilRede) ja estava aplicado (limite de potencia $($deteccao.Limite)%)"
        return $null
    }
    if ($null -ne $deteccao.Perfil) {
        Log-Acao ("MSI Afterburner: perfil atual detectado = {0}; enviando o {1}" -f $deteccao.Texto, (Nome-Perfil $PerfilRede))
    } else {
        Log-Acao ("MSI Afterburner: perfil atual nao identificado ({0}); enviando o {1} por seguranca" -f $deteccao.Texto, (Nome-Perfil $PerfilRede))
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

# Sequencias completas de cada modo
function Aplicar-ModoBateria {
    Definir-LimiteFps $FpsBateria                  # 1) limite de FPS (primeira acao, sem leitura)
    $troca = Iniciar-Perfil $PerfilBateria         # 2) MSI Afterburner (em paralelo)
    $tarefaBrilho = Iniciar-BrilhoBateria          # 3) brilho do monitor (em paralelo)
    Entrar-EsquemaBateria                          # 4) esquema de energia
    Concluir-Brilho $tarefaBrilho
    Concluir-Perfil $troca
    Mostrar-JanelaHibernacao                       # 5) janela de hibernacao
}

function Aplicar-ModoRede($deteccao) {
    Definir-LimiteFps $FpsRede -LerAntes           # 1) limite de FPS
    $troca = Iniciar-PerfilRede $deteccao          # 2) MSI Afterburner (em paralelo)
    $tarefaBrilho = Iniciar-BrilhoRede             # 3) brilho do monitor (em paralelo)
    Entrar-EsquemaRede                             # 4) esquema de energia
    Concluir-Brilho $tarefaBrilho -Rede
    Concluir-Perfil $troca
    Fechar-JanelaHibernacao                        # 5) fecha a janela de hibernacao
}

# ---------- Modo teste do modo bateria (sem MSI Afterburner) ----------
if ($TestarEconomia) {
    $UsarMsiAfterburner = $false
    Atualizar-BrilhoConhecido -Forcar
    Write-Host ("Limite de FPS: {0} | esquema de energia: {1} | brilho: {2}" -f `
        (Texto-Fps $script:fpsConhecido), (Nome-Esquema $script:esquemaConhecido), $script:brilhoConhecido)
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
    $r = Ler-Nobreak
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
        $r = Ler-Nobreak
        if ($null -ne $r) {
            $atual = $r.device.vars | ConvertTo-Json -Compress -Depth 5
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
Atualizar-BrilhoConhecido -Forcar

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
if ($null -ne $leituraInicial -and $null -ne $leituraInicial.device.vars.vInput) {
    $modoInicial = if ([double]$leituraInicial.device.vars.vInput -lt $TensaoMinimaRede) { "bateria" } else { "rede" }
    Escrever-Item "Modo atual" $modoInicial
    Escrever-Item "Nobreak" (Resumo-Nobreak $leituraInicial)
} else {
    Escrever-Item "Modo atual" "desconhecido"
    Escrever-Item "Nobreak" "sem resposta da API do Supervise ($url)"
}
Escrever-Item "Limite de FPS" $(if ($script:rivaTunerStatisticsServerDisponivel) { "$(Texto-Fps $script:fpsConhecido) (RivaTuner Statistics Server, perfil Global)" } else { $script:rivaTunerStatisticsServerMotivo })
$script:perfilDetectado = if ($UsarMsiAfterburner) { Detectar-Perfil } else { $null }
Escrever-Item "MSI Afterburner" $(if ($script:perfilDetectado) { $script:perfilDetectado.Texto } else { "(troca de perfil desativada)" })
Escrever-Item "Esquema de energia" (Nome-Esquema $script:esquemaConhecido)
Escrever-Item "Brilho do monitor" $(if ($script:brilhoConhecido -ge 0) { "$($script:brilhoConhecido)" } else { "? (DDC/CI sem resposta)" })
Escrever-Item "Hibernacao" (Texto-Hibernacao)

# Aplica o modo rede na inicializacao (energia normal), pulando o que ja estiver correto
$script:redeInicialAplicada = $false
function Aplicar-RedeAoIniciar($r) {
    if (-not $AplicarRedeAoIniciar -or $script:redeInicialAplicada) { return }
    $script:redeInicialAplicada = $true
    Iniciar-Troca "=== MODO REDE: APLICADO NA INICIALIZACAO ($(Resumo-Nobreak $r)) ==="
    Aplicar-ModoRede $script:perfilDetectado       # usa a deteccao feita na situacao atual
    Concluir-Troca "Modo rede aplicado"
}

if ($null -ne $leituraInicial -and $modoInicial -eq "rede") { Aplicar-RedeAoIniciar $leituraInicial }

$estadoAtual    = $null   # "rede" ou "bateria"
$candidato      = $null
$contagem       = 0
$falhasSeguidas = 0
$limiteFalhas   = [math]::Max(1, [int](5000 / $IntervaloMs))   # ~5 s sem resposta
$ultimaVolta    = [DateTime]::UtcNow

while ($true) {
    # Volta da hibernacao: o loop fica parado enquanto o PC esta hibernado
    $agoraUtc = [DateTime]::UtcNow
    if ($script:hibernacaoPronta -and [Hibernacao]::Solicitada -and ($agoraUtc - $ultimaVolta).TotalSeconds -gt 5) {
        [Hibernacao]::Solicitada = $false
        Escrever-Log "=== HIBERNACAO: PC RETOMADO (hibernado por cerca de $(Texto-Duracao ($agoraUtc - $ultimaVolta).TotalSeconds)) ==="
    }
    $ultimaVolta = $agoraUtc

    $r = Ler-Nobreak

    if ($null -eq $r -or $null -eq $r.device.vars.vInput) {
        $falhasSeguidas++
        if ($falhasSeguidas -eq $limiteFalhas) { Escrever-Log "Aviso: API do Supervise sem resposta (mantendo o modo atual)" }
        Start-Sleep -Milliseconds $IntervaloMs
        continue
    }
    if ($falhasSeguidas -ge $limiteFalhas) { Escrever-Log "API do Supervise respondendo novamente" }
    $falhasSeguidas = 0

    $vIn     = [double]$r.device.vars.vInput
    $leitura = if ($vIn -lt $TensaoMinimaRede) { "bateria" } else { "rede" }
    if ($script:hibernacaoPronta -and $leitura -eq "bateria") { [Hibernacao]::Resumo = (Resumo-Nobreak $r) }

    if ($leitura -eq $candidato) { $contagem++ } else { $candidato = $leitura; $contagem = 1 }

    if ($contagem -ge $LeiturasParaConfirmar -and $leitura -ne $estadoAtual) {
        $anterior = $estadoAtual
        $estadoAtual = $leitura

        if ($leitura -eq "bateria") {
            Iniciar-Troca "=== MODO BATERIA: QUEDA DE ENERGIA ($(Resumo-Nobreak $r)) ==="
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

    if ($estadoAtual -ne "bateria") { Atualizar-BrilhoConhecido }

    Start-Sleep -Milliseconds $IntervaloMs
}
