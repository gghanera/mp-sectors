# Campaign completion check: on a throwaway coordinator, plays through every story sector and
# researches the whole tech tree of one or both planets.
#
# The headless test server simulates much faster than real time, so the home is disarmed after the
# start sector is captured, resources are stocked through the console, and a landed sector is
# stopped and marked captured instead of fighting its waves. Everything else goes through the
# real mod: /land boots every story sector, the console `anyresearch` command applies objectives,
# prerequisites and costs, and the core-item scan / unlock events persist raw resources.
#
# Run: .\test-campaign.ps1                 (both planets, about 5-6 minutes)
#      .\test-campaign.ps1 -Planet erekir  (one planet)
param(
    [ValidateSet('all', 'serpulo', 'erekir')]
    [string]$Planet = 'all',
    [string]$ServerJar = (Join-Path $PSScriptRoot 'libs\server-release.jar'),
    [string]$ModJar = (Join-Path $PSScriptRoot 'build\mp-sectors.jar'),
    [string]$Java = 'java',
    [int]$HttpPort = 8200,
    [int]$GamePort = 6710,
    [int]$InstanceBasePort = 6760,
    [int]$TimeoutSeconds = 90
)

$ErrorActionPreference = 'Stop'
$loadout = 'bXNjaAF4nGNgZGBkYmDLSUxKzSlmYIqOZeBKzs8rSc0r8U0sYGCqrmUECRSl6hZnJBalMDAwMDJAAAB6CwxJ'

function Wait-Until([scriptblock]$Cond, [int]$Seconds, [string]$What){
    $deadline = (Get-Date).AddSeconds($Seconds)
    while((Get-Date) -lt $deadline){
        try{
            $value = & $Cond
            if($value){ return $value }
        }catch{
        }
        Start-Sleep -Milliseconds 500
    }
    throw "timeout waiting for $What"
}

function Stop-Coordinator(){
    if($proc -eq $null -or $proc.HasExited){ return }
    Set-Content (Join-Path $coordinator 'stop.flag') 'stop' -NoNewline -Encoding ascii
    if(-not $proc.WaitForExit(45000)){
        & taskkill /PID $proc.Id /T /F 2>$null | Out-Null
    }
    Start-Sleep -Milliseconds 500
}

function Invoke-Campaign([string]$TargetPlanet, [int]$Http, [int]$Game, [int]$InstanceBase){
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('mp-sectors-campaign-test-' + [guid]::NewGuid().ToString('N'))
    $coordinator = Join-Path $root 'coordinator'
    $campaign = Join-Path $root 'campaign'
    $proc = $null
    $base = "http://127.0.0.1:$Http"
    $out = Join-Path $coordinator 'out.log'
    $err = Join-Path $coordinator 'err.log'
    $script:step = 0

    function Step([string]$Message){
        $script:step++
        Write-Host ("  [{0:00}] {1}" -f $script:step, $Message)
    }
    function Send-Line([string]$Line){
        $proc.StandardInput.WriteLine($Line)
        $proc.StandardInput.Flush()
    }
    function Send-Js([string]$Js){
        Send-Line ('js ' + (($Js -replace "`r?`n", ' ')))
    }
    function Get-Status(){
        (Invoke-WebRequest -UseBasicParsing "$base/status" -TimeoutSec 10).Content | ConvertFrom-Json
    }
    function Get-Sectors(){
        (Invoke-WebRequest -UseBasicParsing "$base/sectors" -TimeoutSec 15).Content | ConvertFrom-Json
    }
    function Post-Json([string]$Path, $Object){
        $body = $Object | ConvertTo-Json -Compress
        (Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$base/$Path" -ContentType 'application/json' `
            -Body $body -TimeoutSec 180).Content
    }
    function Admin([string]$Action, [hashtable]$Extra = @{}){
        $obj = @{ player = 'CampaignTest'; action = $Action } + $Extra
        Post-Json 'admin' $obj
    }
    function Read-Log(){
        if(Test-Path $out){ (Get-Content $out -Raw -Encoding oem) } else { '' }
    }
    function Read-Unlocks(){
        $file = Join-Path $campaign 'unlocks.json'
        $raw = $null
        for($i = 0; $i -lt 12 -and $null -eq $raw; $i++){
            try{
                if(Test-Path $file){ $raw = (Get-Content $file -Raw -ErrorAction Stop).Trim() }
                else{ Start-Sleep -Milliseconds 50 }
            }catch{
                Start-Sleep -Milliseconds 50
            }
        }
        if($null -eq $raw -or $raw -in @('', '[]')){ return @() }
        return @($raw | ConvertFrom-Json)
    }
    function Read-Items([string]$Text){
        $match = [regex]::Match($Text, 'items:\{([^}]*)\}')
        if(-not $match.Success){ return @{} }
        $map = @{}
        foreach($pair in $match.Groups[1].Value.Split(',')){
            $kv = $pair.Split(':')
            if($kv.Count -eq 2){ $map[$kv[0].Trim()] = $kv[1].Trim() }
        }
        return $map
    }
    function Restock(){
        # Fill the core with every item. The mod's dedicated-server core scan (not this script) has
        # to unlock the raw item tech nodes. Liquids have no core store, so simulate their production
        # the way Building.dumpLiquid does: content.unlock() -> UnlockEvent -> unlocks.json.
        Send-Js 'var c = Vars.state.rules.defaultTeam.core(); var its = Vars.content.items(); for(var i = 0; i < its.size; i++){ c.items.set(its.get(i), 1000000); } var liqs = Vars.content.liquids(); for(var j = 0; j < liqs.size; j++){ if(!liqs.get(j).unlockedHost()) liqs.get(j).unlock(); }'
        Start-Sleep -Milliseconds 900
    }
    function Mark-Captured([string]$Key){
        # Minimal Arc-JSON SectorInfo: a won base that is no longer attacked. Write a temp file and
        # replace with retries: the coordinator may be reading this info file for /sectors or attack
        # checks at the same moment (Windows refuses to replace an open file for a few milliseconds).
        $file = Join-Path $campaign "info\$Key.json"
        $text = '{hasCore:true,waves:false,attack:false,wasCaptured:true,items:{},wave:20,winWave:20,waveSpacing:60,storageCapacity:4000,lastPresetName:captured}'
        for($i = 0; $i -lt 20; $i++){
            $tmp = "$file.$([guid]::NewGuid().ToString('N')).tmp"
            try{
                Set-Content -Path $tmp -Value $text -Encoding ascii -NoNewline -ErrorAction Stop
                Move-Item -LiteralPath $tmp -Destination $file -Force -ErrorAction Stop
                return
            }catch{
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 50
            }
        }
        throw "could not mark $Key captured"
    }
    function Run-ResearchPass(){
        $have = @{}
        foreach($name in @(Read-Unlocks)){ $have[[string]$name] = $true }
        $pending = @($nodeNames | Where-Object { -not $have.ContainsKey($_) })
        if($pending.Count -eq 0){ return }

        $marker = '@@DONE' + [guid]::NewGuid().ToString('N') + '@@'
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach($name in $pending){ $lines.Add('anyresearch ' + $name) }
        $lines.Add('js Log.info("' + $marker + '")')
        foreach($line in $lines){ Send-Line $line }

        [void](Wait-Until { (Read-Log).Contains($marker) } 45 'research batch')
    }

    try{
        if(-not (Test-Path $ModJar)){ throw "server mod not built: $ModJar (run .\build.ps1)" }
        New-Item -ItemType Directory -Force (Join-Path $coordinator 'config\mods'), $campaign | Out-Null
        Copy-Item $ModJar (Join-Path $coordinator 'config\mods\mp-sectors.jar') -Force

        $cfg = @{
            campaign = $campaign.Replace('\', '/')
            httpPort = $Http; gamePort = $Game
            maxSectors = 5; maxPlayers = 10; idleStopSeconds = 600; autosaveSeconds = 3
            playerLimit = 5; instanceBasePort = $InstanceBase; memoryMb = 512
            updateCheck = $false; planet = $TargetPlanet; moderator = 'CampaignTest'
            serverJar = $ServerJar.Replace('\', '/'); javaPath = $Java
        } | ConvertTo-Json
        Set-Content (Join-Path $coordinator 'config\mp-coordinator.json') $cfg -Encoding utf8

        # Streams go through cmd so the game console can also be driven over stdin.
        $cmd = '/c ""' + $Java + '" -Xmx512m -jar "' + $ServerJar + '" > "' + $out + '" 2> "' + $err + '""'
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = 'cmd.exe'; $psi.Arguments = $cmd; $psi.WorkingDirectory = $coordinator
        $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.CreateNoWindow = $true
        $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi; [void]$proc.Start()

        Write-Host "[$TargetPlanet] starting fresh campaign..."
        $status = $null
        for($i = 0; $i -lt $TimeoutSeconds; $i++){
            Start-Sleep -Seconds 1
            if($proc.HasExited){ break }
            try{
                $s = Get-Status
                if($s.home){ $status = $s; break }
            }catch{
            }
        }
        if($status -eq $null){ throw 'coordinator did not become ready' }

        $homeKey = $status.home
        $homePlanet, $homeId = $homeKey -split '-'
        Step "coordinator ready, home=$homeKey"

        # Dump the target planet's tech nodes and story sectors, and every non-alwaysUnlocked
        # item/liquid whose unlock must eventually persist in unlocks.json.
        $nodesFile = Join-Path $root 'nodes.txt'
        $sectorsFile = Join-Path $root 'sectors.txt'
        $resourcesFile = Join-Path $root 'resources.txt'
        $nodesPath = $nodesFile.Replace('\', '/'); $sectorsPath = $sectorsFile.Replace('\', '/')
        $resourcesPath = $resourcesFile.Replace('\', '/')
        Send-Js ('var p = Vars.content.getByName(ContentType.planet, "' + $TargetPlanet + '"); var sb = new StringBuilder(); for(var t = 0; t < TechTree.all.size; t++){ var n = TechTree.all.get(t); if(n.rootNode == p.techTree) sb.append(n.content.name).append("\n"); } Core.files.absolute("' + $nodesPath + '").writeString(sb.toString()); var sb2 = new StringBuilder(); for(var j = 0; j < p.sectors.size; j++){ var s = p.sectors.get(j); if(s.preset != null && s.preset.requireUnlock) sb2.append(p.name).append("-").append(s.id).append(" ").append(s.preset.name).append("\n"); } Core.files.absolute("' + $sectorsPath + '").writeString(sb2.toString()); var sr = new StringBuilder(); var ri = Vars.content.items(); for(var a = 0; a < ri.size; a++){ if(!ri.get(a).alwaysUnlocked) sr.append(ri.get(a).name).append("\n"); } var rl = Vars.content.liquids(); for(var b = 0; b < rl.size; b++){ if(!rl.get(b).alwaysUnlocked) sr.append(rl.get(b).name).append("\n"); } Core.files.absolute("' + $resourcesPath + '").writeString(sr.toString());')
        [void](Wait-Until { (Test-Path $nodesFile) -and (Test-Path $sectorsFile) -and (Test-Path $resourcesFile) } 20 'tech tree, sector and resource dump')
        Start-Sleep -Milliseconds 300
        $nodeNames = @(Get-Content $nodesFile | ForEach-Object { ($_ -split ' ')[0] } | Where-Object { $_ } | Select-Object -Unique)
        $resourceNames = @(Get-Content $resourcesFile | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
        $storySectors = @{}
        Get-Content $sectorsFile | ForEach-Object {
            $parts = $_ -split ' '
            if($parts.Count -ge 2){ $storySectors[($parts[0] -replace '\.0$', '')] = $parts[1] }
        }
        if($nodeNames.Count -lt 50 -or $storySectors.Count -lt 5 -or $resourceNames.Count -lt 10){ throw 'tech tree / sector / resource dump is incomplete' }
        Step ("planet tree: {0} tech nodes, {1} story sectors, {2} raw resources" -f $nodeNames.Count, $storySectors.Count, $resourceNames.Count)

        # Capture the start sector: Ground Zero through the wave checkCapture path, Erekir's Onset
        # through the vanilla SectorCaptureEvent path (it is an attack sector).
        $infoHome = Join-Path $campaign "info\$homeKey.json"
        if($TargetPlanet -eq 'erekir'){
            $restoredBefore = ([regex]::Matches((Read-Log), 'campaign restored')).Count
            Send-Js 'Call.sectorCapture();'
            [void](Wait-Until { (Test-Path $infoHome) -and ((Get-Content $infoHome -Raw) -match 'wasCaptured:true') } 20 'Onset capture')
            [void](Wait-Until { ([regex]::Matches((Read-Log), 'campaign restored')).Count -gt $restoredBefore } 20 'home reload after capture')
            Step "start sector $homeKey captured by SectorCaptureEvent"
        }else{
            Send-Js 'Vars.state.wave = 10;'
            [void](Wait-Until { (Test-Path $infoHome) -and ((Get-Content $infoHome -Raw) -match 'wasCaptured:true') } 20 'Ground Zero capture')
            Step "start sector $homeKey captured by checkCapture"
        }

        # Fast headless simulation + no defenders: stop the endless home waves and clear enemies.
        Send-Js 'Vars.state.rules.waves = false; Vars.state.rules.waveTimer = false; Vars.state.wavetime = 999999; var arr = Groups.unit.copy(); for(var i = 0; i < arr.size; i++){ var u = arr.get(i); if(u.team == Vars.state.rules.waveTeam) u.kill(); }'

        $landed = [System.Collections.Generic.HashSet[string]]::new()
        $landCount = 0

        for($round = 1; $round -le 40; $round++){
            $before = @(Read-Unlocks)
            Restock
            for($pass = 0; $pass -lt 3; $pass++){ Run-ResearchPass }
            $after = @(Read-Unlocks)

            $sectors = Get-Sectors
            $allowedNew = @($sectors.sectors | Where-Object {
                $_.allowed -and -not $_.hasBase -and $storySectors.ContainsKey("$($_.planet)-$($_.id)") -and
                -not $landed.Contains("$($_.planet)-$($_.id)")
            })
            if($allowedNew.Count -eq 0){
                if($after.Count -eq $before.Count){ break }
                continue
            }

            foreach($entry in $allowedNew){
                $key = "$($entry.planet)-$($entry.id)"
                Restock
                $body = @{
                    planet = $entry.planet; id = $entry.id; player = 'CampaignTest'
                    fromPlanet = $homePlanet; fromId = [int]$homeId; loadout = $loadout; resources = ''
                }
                $response = Post-Json 'land' $body
                if($response -notmatch '"ok":true'){ throw "landing $key failed: $response" }
                $answer = $response | ConvertFrom-Json
                if($answer.home){ throw "unexpected home landing for $key" }
                [void]$landed.Add($key)
                $landCount++

                # Stop the sector, wait until the stop thread has removed it, then mark it as won.
                $stopFlag = Join-Path $coordinator "instances\$key\stop.flag"
                [void](Admin 'stop' @{ sector = $key })
                [void](Wait-Until { Test-Path $stopFlag } 15 "stop flag for $key")
                [void](Wait-Until { -not (Test-Path $stopFlag) } 45 "instance stop for $key")
                Start-Sleep -Milliseconds 700
                Mark-Captured $key
                Step "captured $key ($($storySectors[$key]))"
            }
        }

        # Every story sector of the planet must now have a captured base.
        $sectors = Get-Sectors
        $missingSectors = @($sectors.sectors | Where-Object {
            $key = "$($_.planet)-$($_.id)"
            $storySectors.ContainsKey($key) -and (-not $_.hasBase -or -not $_.captured)
        } | ForEach-Object { "$($_.planet)-$($_.id)" })
        if($missingSectors.Count -gt 0){ throw ('story sectors not completed: ' + ($missingSectors -join ', ')) }

        # Every tech node of the planet must be unlocked in memory too (not only listed in the file).
        $marker = '@@LOCKED' + [guid]::NewGuid().ToString('N') + '@@'
        Send-Js ('var p = Vars.content.getByName(ContentType.planet, "' + $TargetPlanet + '"); var locked = new StringBuilder(); var count = 0; for(var t = 0; t < TechTree.all.size; t++){ var n = TechTree.all.get(t); if(n.rootNode == p.techTree && !n.content.unlockedHost()){ count++; locked.append(n.content.name).append(","); } } Log.info("' + $marker + ' " + count + " " + locked.toString());')
        [void](Wait-Until { (Read-Log).Contains($marker) } 20 'locked-node check')
        $line = (Read-Log) -split "`r?`n" | Where-Object { $_ -match [regex]::Escape($marker) } | Select-Object -Last 1
        if($line -notmatch ([regex]::Escape($marker) + ' (\d+) ?(.*)$')){ throw 'could not read locked-node result' }
        $lockedCount = [int]$Matches[1]; $lockedNames = $Matches[2]
        if($lockedCount -ne 0){ throw "tech tree is not complete: $lockedCount locked node(s): $lockedNames" }

        $finalUnlocks = @(Read-Unlocks)
        $missingResources = @($resourceNames | Where-Object { $_ -notin $finalUnlocks })
        if($missingResources.Count -gt 0){ throw ('raw resources not persisted to unlocks.json: ' + ($missingResources -join ', ')) }
        $errors = @((Read-Log) -split "`r?`n" | Where-Object {
            $_ -match '\[E\] \[mp-sectors\] (could not start instance|save failed|could not serialize|failed to load)'
        })
        if($errors.Count -gt 0){ throw ('coordinator logged errors: ' + ($errors[0])) }

        $completed = @($sectors.sectors | Where-Object {
            $storySectors.ContainsKey("$($_.planet)-$($_.id)") -and $_.captured
        }).Count

        # Restart the coordinator on the same campaign: the raw resources, tech tree and story
        # sectors must survive a real reload, not only the current process memory.
        Stop-Coordinator
        $proc = $null
        $out = Join-Path $coordinator 'restart.log'
        $err = Join-Path $coordinator 'restart.err.log'
        $cmd = '/c ""' + $Java + '" -Xmx512m -jar "' + $ServerJar + '" > "' + $out + '" 2> "' + $err + '""'
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = 'cmd.exe'; $psi.Arguments = $cmd; $psi.WorkingDirectory = $coordinator
        $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.CreateNoWindow = $true
        $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi; [void]$proc.Start()

        $restarted = $null
        for($i = 0; $i -lt $TimeoutSeconds; $i++){
            Start-Sleep -Seconds 1
            if($proc.HasExited){ break }
            try{
                $rs = Get-Status
                if($rs.home){ $restarted = $rs; break }
            }catch{
            }
        }
        if($restarted -eq $null){ throw 'coordinator did not restart on the completed campaign' }
        if($restarted.home -ne $homeKey){ throw "home changed after restart: $($restarted.home) != $homeKey" }

        $afterRestart = @(Read-Unlocks)
        $missingResources = @($resourceNames | Where-Object { $_ -notin $afterRestart })
        if($missingResources.Count -gt 0){ throw ('raw resources lost on restart: ' + ($missingResources -join ', ')) }

        $sectorsAfter = Get-Sectors
        $missingAfter = @($sectorsAfter.sectors | Where-Object {
            $key = "$($_.planet)-$($_.id)"
            $storySectors.ContainsKey($key) -and (-not $_.hasBase -or -not $_.captured)
        } | ForEach-Object { "$($_.planet)-$($_.id)" })
        if($missingAfter.Count -gt 0){ throw ('story sectors lost on restart: ' + ($missingAfter -join ', ')) }

        $marker = '@@LOCKED' + [guid]::NewGuid().ToString('N') + '@@'
        Send-Js ('var p = Vars.content.getByName(ContentType.planet, "' + $TargetPlanet + '"); var locked = new StringBuilder(); var count = 0; for(var t = 0; t < TechTree.all.size; t++){ var n = TechTree.all.get(t); if(n.rootNode == p.techTree && !n.content.unlockedHost()){ count++; locked.append(n.content.name).append(","); } } Log.info("' + $marker + ' " + count + " " + locked.toString());')
        [void](Wait-Until { (Read-Log).Contains($marker) } 20 'locked-node check after restart')
        $line = (Read-Log) -split "`r?`n" | Where-Object { $_ -match [regex]::Escape($marker) } | Select-Object -Last 1
        if($line -notmatch ([regex]::Escape($marker) + ' (\d+) ?(.*)$')){ throw 'could not read locked-node result after restart' }
        if([int]$Matches[1] -ne 0){ throw "tech tree lost unlocks on restart: $($Matches[1]) locked node(s): $($Matches[2])" }
        Step "coordinator restart kept all story sectors, resources and tech"

        Write-Host ("PASS [{0}]: {1} story sectors captured, {2} tech nodes unlocked, {3} resources persisted, restart kept everything" -f `
            $TargetPlanet, $completed, $nodeNames.Count, $resourceNames.Count) -ForegroundColor Green
    }catch{
        if(Test-Path $out){
            Write-Host "--- last coordinator log lines ($TargetPlanet) ---" -ForegroundColor DarkGray
            Get-Content $out -Encoding oem -Tail 25 | ForEach-Object { Write-Host $_ }
        }
        throw
    }finally{
        Stop-Coordinator
        Start-Sleep -Milliseconds 500
        Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try{
    if($Planet -in @('all', 'serpulo')){ Invoke-Campaign 'serpulo' $HttpPort $GamePort $InstanceBasePort }
    if($Planet -in @('all', 'erekir')){ Invoke-Campaign 'erekir' ($HttpPort + 1) ($GamePort + 1) ($InstanceBasePort + 10) }
}catch{
    Write-Host "FAIL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
