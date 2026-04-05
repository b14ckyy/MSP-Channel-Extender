-- MSP Channel Extender — EdgeTX Config Tool Script
--
-- One-time Tool Script for configuring the MSP Channel Extender Mix Script.
-- Reads/writes the shared config file that the Mix Script also uses.
--
-- Install: copy to /SCRIPTS/TOOLS/ChExtCfg.lua on SD card

-- ── Config file path (same as mix script) ────────────────────────────────────
local CONFIG_PATH = "/SCRIPTS/TOOLS/chext.cfg"

-- ── Config defaults ──────────────────────────────────────────────────────────
local cfg = {
    enabled       = true,
    start_channel = 9,
    num_channels  = 8,
    resolution    = 2,      -- 0=2bit, 1=4bit, 2=8bit, 3=16bit
    interval      = 100,    -- ms
    transport     = "crsf", -- "crsf" | "sport"
}

-- ── Field descriptors ───────────────────────────────────────────────────────
local resLabels = { "2-bit", "4-bit", "8-bit", "16-bit" }

local fields = {
    { key = "enabled",       label = "Enabled",        kind = "bool" },
    { key = "start_channel", label = "Start Channel",   kind = "int", min = 9, max = 32 },
    { key = "num_channels",  label = "Num Channels",    kind = "int", min = 1, max = 24 },
    { key = "resolution",    label = "Resolution",      kind = "list", opts = { 0, 1, 2, 3 } },
    { key = "interval",      label = "Interval (ms)",   kind = "int", min = 50, max = 500, step = 10 },
    { key = "transport",     label = "Transport",       kind = "list", opts = { "crsf", "sport" } },
}

-- ── UI state ─────────────────────────────────────────────────────────────────
local selected = 1
local editing  = false
local dirty    = false

-- ── Config I/O ──────────────────────────────────────────────────────────────

local function loadConfig()
    local f = io.open(CONFIG_PATH, "r")
    if not f then return end
    local content = io.read(f, 512)
    io.close(f)
    if type(content) ~= "string" or #content == 0 then return end
    local pos = 1
    local clen = #content
    while pos <= clen do
        local nl = string.find(content, "\n", pos, true)
        local line = string.sub(content, pos, nl and (nl - 1) or clen)
        pos = (nl or clen) + 1
        local eq = string.find(line, "=", 1, true)
        if eq and eq > 1 then
            local k = string.sub(line, 1, eq - 1)
            local v = string.sub(line, eq + 1)
            if k == "enabled" then
                cfg.enabled = (v == "true" or v == "1")
            elseif k == "start_channel" or k == "num_channels" or k == "resolution"
                   or k == "interval" then
                cfg[k] = tonumber(v) or cfg[k]
            elseif k == "transport" then
                cfg.transport = v
            end
        end
    end
end

local function saveConfig()
    local ok, err = pcall(function()
        local f = io.open(CONFIG_PATH, "w")
        if not f then return end
        io.write(f, "enabled="       .. tostring(cfg.enabled)       .. "\n")
        io.write(f, "start_channel=" .. tostring(cfg.start_channel) .. "\n")
        io.write(f, "num_channels="  .. tostring(cfg.num_channels)  .. "\n")
        io.write(f, "resolution="    .. tostring(cfg.resolution)    .. "\n")
        io.write(f, "interval="      .. tostring(cfg.interval)      .. "\n")
        io.write(f, "transport="     .. tostring(cfg.transport)     .. "\n")
        io.close(f)
    end)
    dirty = false
end

-- ── Value helpers ────────────────────────────────────────────────────────────

local function valueStr(fd)
    local v = cfg[fd.key]
    if fd.kind == "bool" then return v and "ON" or "OFF" end
    if fd.key == "resolution" then
        return resLabels[v + 1] or "?"
    end
    return tostring(v)
end

local function adjustValue(fd, delta)
    local v = cfg[fd.key]
    if fd.kind == "bool" then
        cfg[fd.key] = not v
    elseif fd.kind == "int" then
        local step = fd.step or 1
        v = v + delta * step
        if v < fd.min then v = fd.min end
        if v > fd.max then v = fd.max end
        cfg[fd.key] = v
        -- Ensure start_channel + num_channels doesn't exceed CH32
        if fd.key == "start_channel" then
            local maxCh = 32 - cfg.start_channel + 1
            if cfg.num_channels > maxCh then cfg.num_channels = maxCh end
        elseif fd.key == "num_channels" then
            local maxCh = 32 - cfg.start_channel + 1
            if cfg.num_channels > maxCh then cfg.num_channels = maxCh end
        end
    elseif fd.kind == "list" then
        local idx = 1
        for i, o in ipairs(fd.opts) do
            if o == v then idx = i; break end
        end
        idx = idx + delta
        if idx < 1 then idx = #fd.opts end
        if idx > #fd.opts then idx = 1 end
        cfg[fd.key] = fd.opts[idx]
    end
    dirty = true
end

-- ── Tool Script interface ───────────────────────────────────────────────────

local function init()
    loadConfig()
end

local function run(event)
    if event == nil then event = 0 end

    -- ── Exit / Enter ────────────────────────────────────────────────────
    if event == EVT_EXIT_BREAK then
        if editing then
            editing = false
        else
            if dirty then saveConfig() end
            return 1
        end
    elseif event == EVT_ENTER_BREAK then
        editing = not editing
    end

    -- ── Rotary / scroll → single delta ──────────────────────────────────
    local delta = 0
    if event == EVT_ROT_RIGHT then
        delta = 1
    elseif event == EVT_ROT_LEFT then
        delta = -1
    end

    if delta ~= 0 then
        if editing then
            adjustValue(fields[selected], delta)
        else
            selected = selected + delta
            if selected < 1 then selected = 1 end
            if selected > #fields then selected = #fields end
        end
    end

    -- ── Draw UI ─────────────────────────────────────────────────────────
    lcd.clear()
    lcd.drawText(1, 0, "MSP Channel Extender", MIDSIZE)

    local y = 20
    local lineH = 22
    local valX = 140
    for i, fd in ipairs(fields) do
        local attr = 0
        if i == selected then
            attr = INVERS
            if editing then attr = attr + BLINK end
        end
        lcd.drawText(4, y, fd.label, 0)
        lcd.drawText(valX, y, valueStr(fd), attr)
        y = y + lineH
    end

    y = y + 4
    if dirty then
        lcd.drawText(4, y, "* Modified - EXIT to save", SMLSIZE)
    else
        lcd.drawText(4, y, "ENTER=edit  Scroll=adjust  EXIT=save+quit", SMLSIZE)
    end

    return 0
end

return { init = init, run = run }
