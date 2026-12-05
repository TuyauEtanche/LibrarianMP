-- LibrarianMP: The updater prompt and restart (the download itself is in the bridge DLL, bridge/update.go).
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ updater
-- At start the DLL looks for a newer GitHub release (bridge/update.go) and writes its progress to
-- update/state.json. In a level the player is asked: Ctrl+F11 installs it (the files the release
-- replaces go to backup-<version>/; config.json is kept), then Ctrl+F11 again restarts the game
-- through Steam. Not restarting is fine: the next start uses the new version.
UPD = { state = nil, version = nil, shown = nil, shown_n = 0, shown_t = -1e9, read_t = -1e9, check_t = 0 }
UPDATE_TEST = cfg.auto_update == "test" -- testing: install and restart by itself
UPDATE_EVERY = 90 -- seconds between checks in test mode (GitHub allows 60 anonymous calls an hour)
-- Normal players follow full releases; test mode also takes the pre-releases of the test branch.
UPDATE_URL = cfg.update_url
    or (UPDATE_TEST and "https://api.github.com/repos/TuyauEtanche/LibrarianMP/releases?per_page=10" or "")

function update_start()
    if cfg.auto_update == false then return end
    local lmp, err = net_lib()
    if not lmp then
        if fb_usable() then
            UPD.fallback = true
            log("bridge DLL " .. tostring(err) .. ": checking for updates with the fallback updater (PowerShell)")
            fb_check()
        else
            log("update check skipped: bridge DLL " .. tostring(err))
        end
        return
    end
    local ok, r = pcall(lmp, "update_check", ROOT, VERSION, UPDATE_URL)
    if ok and r == 0 then UPD.state = "checking" else log("update check did not start: " .. tostring(r)) end
end

update_key = nil -- Ctrl+F11 (below); test mode presses it itself

UPDATE_TEXT = {
    available = "version %s is available: press Ctrl+F11 to install it",
    downloading = "downloading version %s...",
    ready = "version %s is installed: press Ctrl+F11 to restart the game now (or it is used next time)",
}

-- Called from the tick: follows the updater and shows its prompts (a few times, a minute apart).
-- In test mode it checks again every UPDATE_EVERY seconds and goes through both steps itself.
function update_poll(now, pawn)
    if UPDATE_TEST and (UPD.state == "none" or UPD.state == "error") and now - UPD.check_t >= UPDATE_EVERY then
        UPD.check_t = now
        local lmp = net_lib()
        if UPD.fallback then fb_check()
        elseif lmp and pcall(lmp, "update_check", ROOT, VERSION, UPDATE_URL) then UPD.state = "checking" end
    end
    if not UPD.state or now - UPD.read_t < 1 then return end
    UPD.read_t = now
    local f = io.open(ROOT .. "/update/state.json", "r")
    local st = f and json.decode(f:read("a") or "") or nil
    if f then f:close() end
    if UPD.fallback then st = fb_poll(st, pawn) end
    if type(st) ~= "table" or type(st.state) ~= "string" then return end
    if st.state ~= UPD.state then
        local was = UPD.state
        UPD.state, UPD.version = st.state, st.version
        log(("update: %s %s %s"):format(st.state, tostring(st.version or ""), tostring(st.msg or "")))
        if st.state == "error" and was == "downloading" then notify_net("the update failed: " .. tostring(st.msg)) end
        if UPDATE_TEST and (st.state == "available" or st.state == "ready") then
            notify_net(("test mode: %s version %s"):format(st.state == "ready" and "restarting with" or "installing", tostring(st.version)))
            update_key(pawn)
            return
        end
    end
    local text = UPDATE_TEXT[UPD.state]
    if not text then return end
    if UPD.shown ~= UPD.state then UPD.shown, UPD.shown_n, UPD.shown_t = UPD.state, 0, -1e9 end
    if UPD.state ~= "downloading" and UPD.shown_n < 3 and now - UPD.shown_t >= 60 then
        UPD.shown_n, UPD.shown_t = UPD.shown_n + 1, now
        notify_net(text:format(tostring(UPD.version)))
    elseif UPD.state == "downloading" and UPD.shown_n == 0 then
        UPD.shown_n = 1
        notify_net(text:format(tostring(UPD.version)))
    end
end

-- Ctrl+F11, on the game thread.
function update_key(pawn)
    local lmp = net_lib()
    if not lmp then
        if UPD.fallback and UPD.state == "available" then fb_install()
        elseif UPD.fallback and UPD.state == "ready" then fb_restart() end
        return
    end
    if UPD.state == "available" then
        local ok, r = pcall(lmp, "update_apply")
        if ok and r == 0 then UPD.state, UPD.shown = "downloading", nil; UPD.read_t = -1e9 end
    elseif UPD.state == "ready" then
        local ok, r = pcall(lmp, "relaunch")
        log("update: restarting the game (relaunch " .. tostring(r) .. ")")
        if ok and r == 0 then
            pcall(function()
                local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
                local pc = pawn.Controller
                if valid(ksl) then ksl:QuitGame(pawn, valid(pc) and pc or nil, 0, false) end
            end)
        else
            notify_net("restart the game yourself to use version " .. tostring(UPD.version))
        end
    end
end

-- ------------------------------------------------------------------ fallback updater
-- When Windows refuses the bridge DLL (Smart App Control, an antivirus), the DLL's updater can't
-- run either, and the game would stay on that version for good: every later version's DLL is new
-- to Windows too. Then PowerShell (part of Windows) does the same job: the same checks, the same
-- state.json, the same install rules as bridge/update.go (checked against SHA256SUMS.txt, replaced
-- files backed up to backup-<version>/, config.json, enabled.txt, ipc/ and existing bridge files
-- left alone) and the same restart (a helper created through WMI, outside the game's processes).
--
-- The game is never made to wait: the mod writes the script and a job file into update/, starts
-- PowerShell without waiting for it, and reads update/state.json from the tick as usual. The
-- script is written by the game (no "downloaded from the internet" mark) and uses only plain
-- cmdlets, so it also runs where Windows limits unsigned scripts (Constrained Language Mode).
-- The choice of release, its version and its download URLs are made here, in Lua.
FB_LATEST = "https://api.github.com/repos/TuyauEtanche/LibrarianMP/releases/latest"
FB_DOWNLOADS = "https://github.com/TuyauEtanche/LibrarianMP/releases/download/"
FB_WINDOWS = package.config:sub(1, 1) == "\\"
FB_TIMEOUT = 300 -- seconds without an answer from PowerShell before giving up on a step
FB_LAUNCH = nil  -- tests replace how the script is started (fn(job)); nil: PowerShell, not waited for

function fb_usable() return FB_WINDOWS and cfg.fallback_update ~= false end

--- "0.3.50" style versions only: they end up in file names.
function fb_version_ok(v) return type(v) == "string" and v:match("^%d+%.%d+%.%d+$") ~= nil end

function fb_newer(a, b)
    local pa, pb = {}, {}
    for x in a:gmatch("%d+") do pa[#pa + 1] = tonumber(x) end
    for x in b:gmatch("%d+") do pb[#pb + 1] = tonumber(x) end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x > y end
    end
    return false
end

function fb_write(name, text)
    local path = ROOT .. "/update/" .. name
    local f = io.open(path, "wb")
    if not f then
        os.execute('mkdir "' .. native(ROOT .. "/update") .. '"')
        f = io.open(path, "wb")
    end
    if not f then return false end
    f:write(text); f:close()
    return true
end

function fb_state(state, version, msg)
    UPD.fb_state, UPD.fb_since = state, os.time()
    fb_write("state.json", json.encode({ state = state, current = VERSION, version = version or "", msg = msg or "", fallback = true }))
end

--- Start a step (job.phase: check, install, restart) in PowerShell, without waiting for it.
function fb_launch(job)
    job.current = VERSION
    if not (fb_write("fallback-job.json", json.encode(job)) and fb_write("fallback-update.ps1", FB_SCRIPT)
            and fb_write("fallback-restart.ps1", FB_RESTART)) then
        fb_state("error", job.version, "could not write the fallback updater into " .. ROOT .. "/update")
        return false
    end
    if FB_LAUNCH then return FB_LAUNCH(job) end
    -- start: cmd returns at once and PowerShell carries on by itself, hidden.
    os.execute(('start "" /min powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "%s"')
        :format(native(ROOT .. "/update/fallback-update.ps1")))
    return true
end

function fb_check()
    UPD.state = "checking"
    fb_state("checking")
    os.remove(ROOT .. "/update/releases.json")
    fb_launch({ phase = "check", url = cfg.update_url or (UPDATE_TEST and UPDATE_URL ~= "" and UPDATE_URL) or FB_LATEST })
end

--- The newest release in GitHub's answer (one release, or a list with the test pre-releases), and
--- its download URLs; nil, why if there is nothing to install.
function fb_pick(list)
    if type(list) ~= "table" then return nil, "unreadable release list" end
    if list.tag_name then list = { list } end
    local best, bv
    for _, r in ipairs(list) do
        local v = type(r) == "table" and not r.draft and type(r.tag_name) == "string"
            and r.tag_name:gsub("^v", ""):gsub("%-.*$", "")
        if fb_version_ok(v) and (not bv or fb_newer(v, bv)) then best, bv = r, v end
    end
    if not best then return nil, "no release" end
    local rel = { version = bv, zip = "LibrarianMP-" .. bv .. "-Mod.zip" }
    for _, a in ipairs(type(best.assets) == "table" and best.assets or {}) do
        local u = type(a) == "table" and a.browser_download_url
        -- Only the project's own release files (a test setup may point update_url elsewhere).
        if type(u) == "string" and (cfg.update_url or u:sub(1, #FB_DOWNLOADS) == FB_DOWNLOADS) then
            if a.name == rel.zip then rel.zip_url = u elseif a.name == "SHA256SUMS.txt" then rel.sums_url = u end
        end
    end
    return rel
end

--- Follows PowerShell's steps (called from update_poll with what state.json says). Returns the
--- state for update_poll to act on, as the DLL's would be.
function fb_poll(st, pawn)
    local state = type(st) == "table" and st.state
    if state == "checked" then
        local f = io.open(ROOT .. "/update/releases.json", "r")
        local list = f and json.decode(f:read("a") or "") or nil
        if f then f:close() end
        local rel, why = fb_pick(list)
        if not rel then fb_state("error", "", why)
        elseif not fb_newer(rel.version, VERSION) then fb_state("none", rel.version)
        else
            UPD.fb_rel = rel
            fb_state("available", rel.version)
        end
        return { state = UPD.fb_state, version = rel and rel.version or "", msg = why }
    elseif state == "restarting" and UPD.state ~= "restarting" then
        UPD.state = "restarting"
        log("update: restarting the game (fallback updater)")
        pcall(function()
            local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
            local pc = pawn.Controller
            if valid(ksl) then ksl:QuitGame(pawn, valid(pc) and pc or nil, 0, false) end
        end)
        return nil
    end
    -- PowerShell missing or stuck (Wine/Proton has none): give up on this step, say so once.
    local busy = state == "checking" or state == "downloading" or state == "restart"
    if busy and os.time() - (UPD.fb_since or os.time()) > FB_TIMEOUT then
        fb_state("error", st.version, "PowerShell did not finish the " .. (state == "restart" and "restart" or "update"))
        return { state = "error", version = st.version, msg = "PowerShell did not answer" }
    end
    if state == "error" and UPD.state == "restart" then
        notify_net("restart the game yourself to use version " .. tostring(UPD.version))
    end
    return st
end

function fb_install()
    local rel = UPD.fb_rel
    if not (rel and rel.zip_url and rel.sums_url) then
        fb_state("error", rel and rel.version, "the release has no " .. (rel and rel.zip or "mod zip") .. " or SHA256SUMS.txt")
        UPD.read_t = -1e9
        return
    end
    UPD.state, UPD.shown, UPD.read_t = "downloading", nil, -1e9
    fb_state("downloading", rel.version)
    fb_launch({ phase = "install", version = rel.version, zip = rel.zip, zip_url = rel.zip_url, sums_url = rel.sums_url })
end

function fb_restart()
    UPD.state = "restart"
    fb_state("restart", UPD.version)
    fb_launch({ phase = "restart", version = UPD.version })
end

FB_SCRIPT = [==[
# LibrarianMP fallback updater. Written by the mod (Scripts/updater.lua) when Windows refused its
# network DLL; the mod reads update/state.json as it does for the DLL's updater. Steps (from
# fallback-job.json): check (save GitHub's release list), install (download, check against
# SHA256SUMS.txt, back up, replace), restart (start the game again once it has closed).
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$dir = $PSScriptRoot
$root = Split-Path -Parent $dir
$job = Get-Content -Raw -LiteralPath (Join-Path $dir 'fallback-job.json') | ConvertFrom-Json
$files = @()

function Set-State($state, $msg) {
    $o = @{ state = $state; current = "$($job.current)"; version = "$($job.version)"; msg = "$msg"; fallback = $true }
    $tmp = Join-Path $dir 'state.json.tmp'
    ConvertTo-Json $o -Compress | Set-Content -LiteralPath $tmp -Encoding ASCII
    Move-Item -LiteralPath $tmp -Destination (Join-Path $dir 'state.json') -Force
}

# curl.exe comes with Windows 10 (1803) and 11; Invoke-WebRequest when it is missing.
function Get-Url($url, $out, $api) {
    if ($env:SystemRoot) {
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (Test-Path -LiteralPath $curl) {
            if ($api) { & $curl -fsSL --max-time 120 -A 'LibrarianMP-updater' -H 'Accept: application/vnd.github+json' -o $out $url }
            else { & $curl -fsSL --max-time 300 -A 'LibrarianMP-updater' -o $out $url }
            if ($LASTEXITCODE -eq 0) { return }
        }
    }
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $out -UserAgent 'LibrarianMP-updater' -TimeoutSec 300
}

function New-Dir($path) {
    if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Path $path -Force | Out-Null }
}

try {
    if ($job.phase -eq 'check') {
        Get-Url $job.url (Join-Path $dir 'releases.json') $true
        Set-State 'checked' ''
    }
    elseif ($job.phase -eq 'install') {
        $tmp = Join-Path $dir ('download-' + $job.version)
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        New-Dir $tmp
        $sums = Join-Path $tmp 'SHA256SUMS.txt'
        $zip = Join-Path $tmp $job.zip
        Get-Url $job.sums_url $sums $false
        Get-Url $job.zip_url $zip $false
        $want = ''
        foreach ($line in Get-Content -LiteralPath $sums) {
            $f = -split $line
            if ($f.Count -eq 2 -and $f[1].TrimStart('*') -eq $job.zip) { $want = $f[0].ToLower() }
        }
        if (-not $want) { throw ('SHA256SUMS.txt does not list ' + $job.zip) }
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower() -ne $want) { throw 'the download does not match its checksum' }
        $x = Join-Path $tmp 'x'
        Expand-Archive -LiteralPath $zip -DestinationPath $x -Force
        $src = Join-Path (Join-Path $x 'Mods') 'LibrarianMP'
        if (-not (Test-Path -LiteralPath $src)) { throw 'the zip has no mod files' }
        $srcFull = (Get-Item -LiteralPath $src).FullName
        $xFull = (Get-Item -LiteralPath $x).FullName
        foreach ($item in Get-ChildItem -LiteralPath $srcFull -Recurse -File) {
            if (-not $item.FullName.StartsWith($xFull)) { throw ('bad path in the zip: ' + $item.FullName) }
            $rel = $item.FullName.Substring($srcFull.Length).TrimStart('\', '/') -replace '\\', '/'
            # The player's settings and runtime files stay as they are.
            if ($rel -eq 'config.json' -or $rel -eq 'enabled.txt' -or $rel.StartsWith('ipc/') -or $rel.StartsWith('update/')) { continue }
            $dst = Join-Path $root $rel
            # Bridge files carry their version in their name: one already there is the same.
            if ($rel.StartsWith('bridge/') -and (Test-Path -LiteralPath $dst)) { continue }
            $files += , @($item.FullName, $dst, $rel)
        }
        if ($files.Count -eq 0) { throw 'the zip has no mod files' }
        # Everything is written next to its target first, so a failure leaves the old install whole.
        foreach ($e in $files) {
            New-Dir (Split-Path -Parent $e[1])
            Copy-Item -LiteralPath $e[0] -Destination ($e[1] + '.new') -Force
        }
        $backup = Join-Path $root ('backup-' + $job.current)
        foreach ($e in $files) {
            if (Test-Path -LiteralPath $e[1]) {
                $bk = Join-Path $backup $e[2]
                if (-not (Test-Path -LiteralPath $bk)) { New-Dir (Split-Path -Parent $bk); Copy-Item -LiteralPath $e[1] -Destination $bk }
            }
        }
        foreach ($e in $files) { Move-Item -LiteralPath ($e[1] + '.new') -Destination $e[1] -Force }
        $files = @()
        Remove-Item -LiteralPath $tmp -Recurse -Force
        Set-State 'ready' ''
    }
    elseif ($job.phase -eq 'restart') {
        # As bridge/relaunch_ps.go: Steam ignores a start asked for by the game's own processes, so
        # WMI creates the helper, outside them. A game Steam started goes through Steam; one started
        # from its exe (Steam sets neither variable then), or a test copy (steam_appid.txt), from its exe.
        $exe = Join-Path (Get-Location).Path 'Librarian-Win64-Shipping.exe'
        $target = 'steam://rungameid/4197610'
        $bySteam = [bool]$env:SteamGameId -or ($env:SteamClientLaunch -eq '1')
        $appIdFile = Test-Path -LiteralPath (Join-Path (Get-Location).Path 'steam_appid.txt')
        if ((Test-Path -LiteralPath $exe) -and ($appIdFile -or -not $bySteam)) { $target = $exe }
        $helper = Join-Path $dir 'fallback-restart.ps1'
        $cmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $helper + '" -Target "' + $target + '"'
        $si = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
        $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; ProcessStartupInformation = $si }
        if ($r.ReturnValue -ne 0) { throw ('Windows could not start the restart helper (' + $r.ReturnValue + ')') }
        Set-State 'restarting' ''
    }
}
catch {
    foreach ($e in $files) { Remove-Item -LiteralPath ($e[1] + '.new') -Force -ErrorAction SilentlyContinue }
    Set-State 'error' $_.Exception.Message
}
]==]

FB_RESTART = [==[
# LibrarianMP restart helper (fallback updater): waits for the game to close, then starts it again.
param([string]$Target)
Start-Sleep -Seconds 1
Wait-Process -Name 'Librarian-Win64-Shipping' -Timeout 60 -ErrorAction SilentlyContinue
if (Get-Process -Name 'Librarian-Win64-Shipping' -ErrorAction SilentlyContinue) { exit 1 }
# The UI pak (Mods/LibrarianMP/ui) replaces the one in Content/Paks/LogicMods now that the game is
# closed: the game keeps a mounted pak locked (as bridge/relaunch_ps.go does).
$ui = Join-Path (Split-Path -Parent $PSScriptRoot) 'ui'
$win64 = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$dst = Join-Path (Split-Path -Parent (Split-Path -Parent $win64)) 'Content\Paks\LogicMods'
if (Test-Path -LiteralPath (Join-Path $ui 'LibrarianMP.pak')) {
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    foreach ($n in @('LibrarianMP.pak', 'LibrarianMP.utoc', 'LibrarianMP.ucas')) {
        Copy-Item -LiteralPath (Join-Path $ui $n) -Destination (Join-Path $dst $n) -Force -ErrorAction SilentlyContinue
    }
}
Start-Sleep -Seconds 4
if ($Target -like 'steam://*') { Start-Process $Target }
else { Start-Process -FilePath $Target -WorkingDirectory (Split-Path -Parent $Target) }
]==]
