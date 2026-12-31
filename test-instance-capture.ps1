# Instance capture check: a won sector server must fire SectorCaptureEvent -> save, mark the
# sector captured and exit at once (exit.reason=gameover), so the coordinator does not keep its
# maxSectors slot occupied until the idle timeout.
#
# Starts one throwaway sector instance (no coordinator), triggers Call.sectorCapture() over the
# server console and checks the campaign files and exit reason.
# Run: .\test-instance-capture.ps1
param(
    [string]$ServerJar = (Join-Path $PSScriptRoot 'libs\server-release.jar'),
    [string]$ModJar = (Join-Path $PSScriptRoot 'build\mp-sectors.jar'),
    [string]$Java = 'java',
    [string]$Sector = 'serpulo-172',
    [int]$Port = 6957,
    [int]$TimeoutSeconds = 60
)

$ErrorActionPreference = 'Stop'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('mp-sectors-instance-capture-' + [guid]::NewGuid().ToString('N'))
$instance = Join-Path $root 'instance'
$campaign = Join-Path $root 'campaign'
$proc = $null

function Fail($message){
    Write-Host "FAIL: $message" -ForegroundColor Red
    exit 1
}

try{
    if(-not (Test-Path $ModJar)){ Fail "server mod not built: $ModJar (run .\build.ps1)" }
    New-Item -ItemType Directory -Force (Join-Path $instance 'config\mods'), $campaign | Out-Null
    Copy-Item $ModJar (Join-Path $instance 'config\mods\mp-sectors.jar') -Force

    $cfg = @{
        campaign = $campaign.Replace('\', '/')
        sector = $Sector; port = $Port; httpPort = 8099
        playerLimit = 5; autosaveSeconds = 2; allowDuplicateClients = $true
        loadout = ''; resources = ''; steam = $false; steamJar = ''; steamNative = ''; httpToken = ''
    } | ConvertTo-Json
    Set-Content (Join-Path $instance 'config\mp-sectors.json') $cfg -Encoding utf8

    $out = Join-Path $instance 'out.log'
    $err = Join-Path $instance 'err.log'
    $cmd = '/c ""' + $Java + '" -Xmx512m -jar "' + $ServerJar + '" > "' + $out + '" 2> "' + $err + '""'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = 'cmd.exe'; $psi.Arguments = $cmd; $psi.WorkingDirectory = $instance
    $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.CreateNoWindow = $true
    $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi; [void]$proc.Start()

    $loaded = $false
    for($i = 0; $i -lt $TimeoutSeconds; $i++){
        Start-Sleep -Seconds 1
        if($proc.HasExited){ break }
        if((Test-Path $out) -and ((Get-Content $out -Raw -Encoding oem) -match 'loaded on port')){
            $loaded = $true
            break
        }
    }
    if(-not $loaded){ Fail "instance did not load $Sector (see $out)" }

    $info = Join-Path $campaign "info\$Sector.json"
    if(-not (Test-Path $info)){ Fail "instance did not generate campaign info: $info" }

    $proc.StandardInput.WriteLine('js Call.sectorCapture();')
    $proc.StandardInput.Flush()

    if(-not $proc.WaitForExit(30000)){ Fail 'a captured instance did not exit within 30 s' }

    $log = Get-Content $out -Raw -Encoding oem
    if($log -notmatch 'captured, saving and stopping'){ Fail 'SectorCaptureEvent was not handled as a capture' }
    $reason = if(Test-Path (Join-Path $instance 'exit.reason')){ (Get-Content (Join-Path $instance 'exit.reason') -Raw).Trim() } else { '' }
    if($reason -ne 'gameover'){ Fail "exit.reason is '$reason', expected 'gameover'" }

    $text = Get-Content $info -Raw
    foreach($field in 'wasCaptured:true', 'waves:false'){
        if($text -notmatch [regex]::Escape($field)){ Fail "campaign info is missing $field" }
    }
    #Arc JSON omits default values, so attack:false is normally absent; it must never stay true
    if($text -match 'attack:true'){ Fail 'campaign info still marks the captured sector as attack:true' }

    Write-Host 'PASS: captured instance saved, marked captured and exited as gameover' -ForegroundColor Green
}finally{
    if($proc -ne $null -and -not $proc.HasExited){ & taskkill /PID $proc.Id /T /F 2>$null | Out-Null }
    Start-Sleep -Milliseconds 500
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
