# Launch-cost check: two simultaneous landings must charge the live core exactly once.
# Starts a throwaway coordinator on a fresh campaign, sets the home core to exactly one
# core-shard cost (copper 1000 / lead 800) through the server console, fires two /land
# requests at the same moment and reads the campaign info written by the autosave.
# Run: .\test-land.ps1
param(
    [string]$ServerJar = (Join-Path $PSScriptRoot 'libs\server-release.jar'),
    [string]$ModJar = (Join-Path $PSScriptRoot 'build\mp-sectors.jar'),
    [string]$Java = 'java',
    [string]$Moderator = 'LandHost',
    [int]$HttpPort = 8198,
    [int]$GamePort = 6698,
    [int]$InstanceBasePort = 6780,
    [int]$TimeoutSeconds = 90
)

# one core-shard tile, serialized the way the client's Schematics.writeBase64 does
$loadout = 'bXNjaAF4nGNgZGBkYmDLSUxKzSlmYIqOZeBKzs8rSc0r8U0sYGCqrmUECRSl6hZnJBalMDAwMDJAAAB6CwxJ'

$ErrorActionPreference = 'Stop'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('mp-sectors-land-test-' + [guid]::NewGuid().ToString('N'))
$coordinator = Join-Path $root 'coordinator'
$campaign = Join-Path $root 'campaign'
$proc = $null

function Fail($message){
    Write-Host "FAIL: $message" -ForegroundColor Red
    exit 1
}

function Stop-Coordinator($process){
    if($process -eq $null -or $process.HasExited) { return }
    Set-Content (Join-Path $coordinator 'stop.flag') 'stop' -NoNewline -Encoding ascii
    if(-not $process.WaitForExit(60000)){
        & taskkill /PID $process.Id /T /F 2>$null | Out-Null
    }
    Start-Sleep -Seconds 2
}

function Read-Items($file){
    $text = Get-Content $file -Raw
    $m = [regex]::Match($text, 'items:\{([^}]*)\}')
    if(-not $m.Success){ Fail "no items in $file" }
    $map = @{}
    foreach($pair in $m.Groups[1].Value.Split(',')){
        $kv = $pair.Split(':')
        if($kv.Count -eq 2){ $map[$kv[0].Trim()] = [int]$kv[1] }
    }
    return $map
}

try{
    New-Item -ItemType Directory -Force (Join-Path $coordinator 'config\mods') | Out-Null
    New-Item -ItemType Directory -Force $campaign | Out-Null
    #paused: no drills or production, so the core only changes when a launch is charged
    Set-Content (Join-Path $campaign 'paused.flag') 'paused' -NoNewline -Encoding ascii
    Copy-Item $ModJar (Join-Path $coordinator 'config\mods\mp-sectors.jar') -Force

    $cfg = @{
        campaign = $campaign.Replace('\', '/')
        httpPort = $HttpPort
        gamePort = $GamePort
        maxSectors = 3
        maxPlayers = 5
        playerLimit = 5
        idleStopSeconds = 600
        autosaveSeconds = 3
        instanceBasePort = $InstanceBasePort
        memoryMb = 512
        updateCheck = $false
        planet = 'serpulo'
        moderator = $Moderator
        serverJar = $ServerJar.Replace('\', '/')
        javaPath = $Java
    } | ConvertTo-Json
    Set-Content (Join-Path $coordinator 'config\mp-coordinator.json') $cfg -Encoding utf8

    #streams go through cmd so the process can also read server-console commands from stdin
    $out = Join-Path $coordinator 'out.log'
    $err = Join-Path $coordinator 'err.log'
    $cmd = '/c ""' + $Java + '" -Xmx512m -jar "' + $ServerJar + '" > "' + $out + '" 2> "' + $err + '""'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = $cmd
    $psi.WorkingDirectory = $coordinator
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()

    $status = $null
    for($i = 0; $i -lt $TimeoutSeconds; $i++){
        Start-Sleep -Seconds 1
        if($proc.HasExited){ break }
        try{
            $status = (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$HttpPort/status" -TimeoutSec 3).Content | ConvertFrom-Json
            break
        }catch{
        }
    }
    if($status -eq $null){ Fail 'coordinator did not start' }
    $homeKey = $status.home
    if($homeKey -notmatch '^([a-z]+)-(\d+)$'){ Fail "unexpected home '$homeKey'" }
    $planet = $Matches[1]
    $id = [int]$Matches[2]

    #pin the live core to exactly one launch cost, then let two autosaves publish it
    $proc.StandardInput.WriteLine('js var c = Vars.state.rules.defaultTeam.core(); c.items.clear(); c.items.add(Items.copper, 1000); c.items.add(Items.lead, 800);')
    $proc.StandardInput.Flush()
    Start-Sleep -Seconds 10

    $infoFile = Join-Path $campaign "info\$homeKey.json"
    if(-not (Test-Path $infoFile)){ Fail "no campaign info written: $infoFile (js command did not run?)" }
    $before = Read-Items $infoFile
    if($before['copper'] -ne 1000 -or $before['lead'] -ne 800){
        Fail "core setup failed: copper=$($before['copper']) lead=$($before['lead'])"
    }

    $body = @{
        planet = $planet
        id = $id
        player = 'LandTest'
        fromPlanet = $planet
        fromId = $id
        loadout = $loadout
        resources = ''
    } | ConvertTo-Json -Compress

    $client = [System.Net.Http.HttpClient]::new()
    $url = "http://127.0.0.1:$HttpPort/land"
    $tasks = @()
    foreach($n in 1..2){
        $content = [System.Net.Http.StringContent]::new($body, [System.Text.Encoding]::UTF8, 'application/json')
        $tasks += $client.PostAsync($url, $content)
    }
    [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks)
    $responses = @($tasks | ForEach-Object { $_.Result.Content.ReadAsStringAsync().Result })
    $client.Dispose()

    $okCount = @($responses | Where-Object { $_ -match '"ok":true' }).Count
    Write-Host ("responses: " + ($responses -join ' | ')) -ForegroundColor DarkGray
    if($okCount -ne 1){ Fail "expected exactly one charged landing, got $okCount" }

    Start-Sleep -Seconds 10
    $after = Read-Items $infoFile

    $copper = $before['copper'] - $after['copper']
    $lead = $before['lead'] - $after['lead']
    if($copper -ne 1000 -or $lead -ne 800){
        Fail "charged copper=$copper lead=$lead, expected copper=1000 lead=800 (double charge or no charge)"
    }

    Write-Host 'PASS: two simultaneous landings charged the core exactly once' -ForegroundColor Green
}finally{
    Stop-Coordinator $proc
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
