-- ~/.hammerspoon/init.lua
-- OneDrive → Grey Samsung sync when drive mounts while Thunderbolt dock is connected
-- Amethyst → enable on external monitor, disable on internal-only

local DRIVE_NAME   = "Grey Samsung"
local DRIVE_PATH   = "/Volumes/Grey Samsung"
local ONEDRIVE_DST = "/Volumes/Grey Samsung/OneDrive"
local LOG_PATH      = os.getenv("HOME") .. "/Library/Logs/onedrive-sync.log"
local LAST_SYNC_PATH = os.getenv("HOME") .. "/Library/Logs/onedrive-sync-lastrun.txt"
local RCLONE       = "/opt/homebrew/bin/rclone"  -- adjust if `which rclone` differs
local POWER_CONTROL = "/Users/tmault/dev/power/usb-control.sh"
local POWER_UHUBCTL = "/opt/homebrew/bin/uhubctl"

-- ── helpers ──────────────────────────────────────────────────────────────────

local function log(msg)
    local f = io.open(LOG_PATH, "a")
    if f then
        f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. msg .. "\n")
        f:close()
    end
end

local function notify(title, msg)
    hs.notify.new({ title = title, informativeText = msg }):send()
end

local function isCalDigitConnected()
    local info = hs.execute("system_profiler SPThunderboltDataType 2>/dev/null")
    return info and info:find("CalDigit") ~= nil
end

local function isHomeDeskConnected()
    return isCalDigitConnected() and #hs.screen.allScreens() > 1
end

-- ── once-per-day guard ───────────────────────────────────────────────────────

local function alreadySyncedToday()
    local f = io.open(LAST_SYNC_PATH, "r")
    if not f then return false end
    local saved = f:read("*l")
    f:close()
    return saved == os.date("%Y-%m-%d")
end

local function markSyncedToday()
    local f = io.open(LAST_SYNC_PATH, "w")
    if f then
        f:write(os.date("%Y-%m-%d"))
        f:close()
    end
end

-- ── sync task ────────────────────────────────────────────────────────────────

local syncTask = nil

local function startSync(force)
    if syncTask and syncTask:isRunning() then
        log("Sync already running, skipping.")
        return
    end

    if not force and alreadySyncedToday() then
        log("Already synced today — skipping. (Use ⌥⌘S to force.)")
        notify("OneDrive Sync", "Already synced today — skipping.")
        return
    end

    log("Starting rclone sync → " .. ONEDRIVE_DST)
    notify("OneDrive Sync", "Starting sync to Grey Samsung…")

    syncTask = hs.task.new(RCLONE, function(exitCode, stdout, stderr)
        if exitCode == 0 then
            log("Sync completed successfully.")
            markSyncedToday()
            notify("OneDrive Sync ✓", "Sync to Grey Samsung complete.")
        else
            log("Sync failed (exit " .. exitCode .. "): " .. (stderr or ""))
            notify("OneDrive Sync ✗", "Sync failed — check ~/Library/Logs/onedrive-sync.log")
        end
        syncTask = nil
    end, {
        "copy", "OneDrive:", ONEDRIVE_DST,
        "--use-mmap",
        "--fast-list",
        "--size-only",
        "--transfers", "6",
        "--checkers", "12",
        "--onedrive-chunk-size", "160M",
        "--multi-thread-streams", "4",
        "--multi-thread-cutoff", "250M",
        "--buffer-size", "128M",
        "--log-file", LOG_PATH,
        "--log-level", "INFO",
    })

    syncTask:start()
end

-- ── volume watcher ───────────────────────────────────────────────────────────

local volumeWatcher = hs.fs.volume.new(function(event, info)
    if event ~= hs.fs.volume.didMount then return end

    local path = info["NSDeviceDescriptionKey"] or info["path"] or ""
    -- hs.fs.volume passes the mount path in the table; check both common keys
    local mountPath = info["/"] or info["NSDeviceDescriptionKey"] or ""

    -- The simplest reliable check: does /Volumes/Grey Samsung now exist?
    local attrs = hs.fs.attributes(DRIVE_PATH)
    if not attrs then return end  -- not our drive

    log("Volume mounted — checking for " .. DRIVE_NAME)

    if not isCalDigitConnected() then
        log("Thunderbolt dock not connected — skipping sync.")
        notify("OneDrive Sync", "Grey Samsung connected but dock not detected — skipping.")
        return
    end

    startSync()
end)

-- Mount-triggered backup/sync is disabled. The manual hotkey below still works.
-- volumeWatcher:start()
log("Hammerspoon OneDrive mount watcher disabled.")

-- ── manual trigger (optional) ────────────────────────────────────────────────
-- Press ⌥⌘S to trigger sync manually regardless of how the drive was connected.
hs.hotkey.bind({"alt", "cmd"}, "S", function()
    local attrs = hs.fs.attributes(DRIVE_PATH)
    if not attrs then
        notify("OneDrive Sync", "Grey Samsung not mounted.")
        return
    end
    if not isCalDigitConnected() then
        notify("OneDrive Sync", "Thunderbolt dock not connected.")
        return
    end
    startSync(true)  -- force: bypass once-per-day guard
end)

-- ── Amethyst screen watcher ───────────────────────────────────────────────────
-- Enable Amethyst when an external monitor is connected; quit it on internal only.

local function updateAmethyst()
    local screens = hs.screen.allScreens()
    local externalConnected = #screens > 1

    local amethyst = hs.application.find("Amethyst")

    if externalConnected then
        if not amethyst then
            hs.application.open("Amethyst")
            hs.timer.doAfter(0.8, function()
                notify("Amethyst", "External monitor detected — tiling enabled.")
            end)
        end
    else
        if amethyst then
            amethyst:kill()
            notify("Amethyst", "Single display — tiling disabled.")
        end
    end
end

-- Run once at startup to set the correct initial state
updateAmethyst()

-- Watch for screen layout changes (monitor plugged/unplugged)
local screenWatcher = hs.screen.watcher.new(updateAmethyst)
screenWatcher:start()

-- ── Desk device power-on on home desk appearance ─────────────────────────────
-- When the Mac appears at the home desk, make sure the XLR and StreamDeck are on.

local homeDeskWasConnected = isHomeDeskConnected()
local lastDeskPowerOnAt = 0
local deskPowerTask = nil
local DESK_POWER_ON_COOLDOWN = 120
local DESK_POWER_ALIASES = { "xlr", "streamdeck" }

local function powerCommand(action, alias)
    return string.format(
        "POWER_UHUBCTL=%q %q %q %q",
        POWER_UHUBCTL,
        POWER_CONTROL,
        action,
        alias
    )
end

local function powerOnDeskDevices(reason)
    if deskPowerTask and deskPowerTask:isRunning() then
        log("Desk device power-on already running, skipping.")
        return
    end

    log("Home desk appeared — making sure XLR and StreamDeck are powered on.")

    local index = 1
    local function powerOnNext()
        local alias = DESK_POWER_ALIASES[index]
        if not alias then
            deskPowerTask = nil
            notify("Desk Power", "XLR and StreamDeck are powered on.")
            return
        end

        deskPowerTask = hs.task.new("/bin/zsh", function(exitCode, stdout, stderr)
            if exitCode == 0 then
                log("Power-on succeeded for " .. alias .. " (" .. reason .. ").")
            else
                log("Power-on failed for " .. alias .. " (exit " .. exitCode .. "): " .. (stderr or stdout or ""))
            end
            index = index + 1
            powerOnNext()
        end, { "-lc", powerCommand("on", alias) })

        deskPowerTask:start()
    end

    powerOnNext()
end

local function powerOnDeskDevicesOnAppearance()
    local homeDeskConnected = isHomeDeskConnected()

    if homeDeskConnected and not homeDeskWasConnected then
        local now = os.time()
        if now - lastDeskPowerOnAt >= DESK_POWER_ON_COOLDOWN then
            lastDeskPowerOnAt = now
            powerOnDeskDevices("home desk appeared")
        else
            log("Home desk appeared but power-on cooldown is active, skipping.")
        end
    end

    homeDeskWasConnected = homeDeskConnected
end

local function powerOnDeskDevicesOnScreenChange()
    powerOnDeskDevicesOnAppearance()
    hs.timer.doAfter(3, powerOnDeskDevicesOnAppearance)
end

local deskPowerScreenWatcher = hs.screen.watcher.new(powerOnDeskDevicesOnScreenChange)
deskPowerScreenWatcher:start()

-- ── StreamDeck power-off on monitor disconnect ────────────────────────────────
-- When the external monitor is unplugged but the Mac is still on AC power,
-- run `power streamdeck off` so the StreamDeck powers down with the desk.

local function streamDeckOnMonitorChange()
    local screens = hs.screen.allScreens()
    local externalConnected = #screens > 1

    if not externalConnected and isCalDigitConnected() then
        log("External monitor disconnected, CalDigit dock still connected — powering off StreamDeck.")
        hs.task.new("/bin/zsh", function(exitCode, stdout, stderr)
            if exitCode ~= 0 then
                log("StreamDeck power-off failed (exit " .. exitCode .. "): " .. (stderr or ""))
            end
        end, { "-lc", powerCommand("off", "streamdeck") }):start()
    end
end

local streamDeckScreenWatcher = hs.screen.watcher.new(streamDeckOnMonitorChange)
streamDeckScreenWatcher:start()

-- ── Home desk layout: Things 3 + Calendar on built-in screen ─────────────────
-- Requires CalDigit dock + at least one external monitor (home desk).
-- Places Things 3 on the left half and Calendar on the right half of the
-- built-in laptop screen. Trigger: ⌥⌘H

local function getBuiltinScreen()
    for _, screen in ipairs(hs.screen.allScreens()) do
        local name = screen:name() or ""
        if name:find("Built%-in") or name:find("Color LCD") or name:find("Retina Display") then
            return screen
        end
    end
    return nil
end

-- Move a window to the built-in screen and enter fullscreen.
-- Assumes the window is NOT currently fullscreen (caller handles exit first).
local function goFullscreenOnBuiltin(win, builtinScreen)
    if not win then return end
    win:focus()
    local f = builtinScreen:frame()
    win:setFrame(hs.geometry.rect(f.x + 10, f.y + 10, f.w - 20, f.h - 20), 0)
    hs.timer.doAfter(0.5, function()
        win:setFullScreen(true)
    end)
end

-- Returns the Space index (position) of a window on a given screen, or nil.
local function spaceIndexOnScreen(win, builtinScreen)
    local uuid = builtinScreen:getUUID()
    local allSpaces = hs.spaces.allSpaces()
    local screenSpaces = allSpaces[uuid] or {}
    local winSpaces = hs.spaces.windowSpaces(win) or {}
    for i, sid in ipairs(screenSpaces) do
        for _, wsid in ipairs(winSpaces) do
            if sid == wsid then return i end
        end
    end
    return nil
end

local function layoutHomeDeskApps()
    if not isCalDigitConnected() then
        notify("Home Layout", "CalDigit dock not detected — not at home desk.")
        return
    end
    if #hs.screen.allScreens() < 2 then
        notify("Home Layout", "No external monitor — not at home desk.")
        return
    end

    local builtinScreen = getBuiltinScreen()
    if not builtinScreen then
        notify("Home Layout", "Could not identify built-in screen.")
        return
    end

    -- Open apps if not already running
    local thingsRunning   = hs.application.find("com.culturedcode.ThingsMac") ~= nil
    local obsidianRunning = hs.application.find("md.obsidian") ~= nil
    local calRunning      = hs.application.find("com.apple.iCal") ~= nil
    if not thingsRunning   then hs.application.open("com.culturedcode.ThingsMac") end
    if not obsidianRunning then hs.application.open("md.obsidian") end
    if not calRunning      then hs.application.open("com.apple.iCal") end

    local delay = (not thingsRunning or not obsidianRunning or not calRunning) and 2.0 or 0.2

    hs.timer.doAfter(delay, function()
        local apps = {
            hs.application.find("com.culturedcode.ThingsMac"),
            hs.application.find("md.obsidian"),
            hs.application.find("com.apple.iCal"),
        }
        local wins = {}
        for i, app in ipairs(apps) do wins[i] = app and app:mainWindow() end

        -- Check if all three are already fullscreen on built-in in correct order
        local allOnBuiltin = true
        for _, win in ipairs(wins) do
            if not (win and win:isFullScreen() and win:screen():id() == builtinScreen:id()) then
                allOnBuiltin = false; break
            end
        end
        if allOnBuiltin then
            local ti = spaceIndexOnScreen(wins[1], builtinScreen)
            local oi = spaceIndexOnScreen(wins[2], builtinScreen)
            local ci = spaceIndexOnScreen(wins[3], builtinScreen)
            if ti and oi and ci and ti < oi and oi < ci then
                return  -- Already Things → Obsidian → Calendar, nothing to do
            end
        end

        -- Exit fullscreen on any that are currently fullscreen (anywhere)
        local exitCount = 0
        for _, win in ipairs(wins) do
            if win and win:isFullScreen() then
                win:setFullScreen(false)
                exitCount = exitCount + 1
            end
        end

        -- Wait for all exits to animate, then re-enter in order
        local exitDelay = exitCount > 0 and 1.2 or 0
        hs.timer.doAfter(exitDelay, function()
            local function applyNext(i)
                if i > #wins then return end
                goFullscreenOnBuiltin(wins[i], builtinScreen)
                -- Wait for this fullscreen animation before starting the next
                hs.timer.doAfter(1.0, function() applyNext(i + 1) end)
            end
            applyNext(1)
        end)
    end)
end

hs.hotkey.bind({"alt", "cmd"}, "P", layoutHomeDeskApps)
