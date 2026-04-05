-- MSP Channel Extender � ETHOS entry point
--
-- Registers:
--   1) A System Tool for the config UI (System > Tools)
--   2) A Background Task for MSP sending (Model > Lua)
--
-- ETHOS Lua 5.4: native bitwise operators.
-- Install: copy folder to /scripts/MSPChExt/ on SD card.

local app = require("main")
local msp = require("msp")

-- -- Config file path ---------------------------------------------------------
local CONFIG_PATH = "/scripts/MSPChExt/config.txt"

-- -- Bitwise ops (Lua 5.4 native) --------------------------------------------
local bitops = {
    band   = function(a, b)   return a & b end,
    bor    = function(a, b)   return a | b end,
    bxor   = function(a, b)   return a ~ b end,
    lshift = function(a, n)   return (a << n) & 0xFFFFFFFF end,
    rshift = function(a, n)   return (a & 0xFFFFFFFF) >> n end,
}

-- -- Channel reading (ETHOS) --------------------------------------------------
local _channelSources = {}

local function initChannelSources()
    _channelSources = {}
    for ch = 1, 32 do
        local src = system.getSource("CH" .. ch)
        _channelSources[ch] = src
    end
end

local function getChannel(ch)
    local src = _channelSources[ch]
    if not src then return 1500 end
    local val = src:value()
    if not val then return 1500 end
    -- ETHOS channel output: -1024..+1024 ? map to 988..2012
    return math.floor(val * 512 / 1024 + 1500)
end

-- -- Clock --------------------------------------------------------------------
local function clock()
    return os.clock()
end

-- -- Transport: S.Port send + poll (Rotorflight sp.lua pattern) ---------------

local _sportSensor = nil

-- Debug counters for pushFrame results
local _pushOk   = 0
local _pushFail  = 0

-- Duplicate frame filter state (Rotorflight: smartPortTelemetryPop)
local _lastSId, _lastFId, _lastDId, _lastVal

local function findRssi()
    if type(system) ~= "table" or not system.getSource then return nil end
    return system.getSource("RSSI")
        or system.getSource("RSSI 2.4G")
        or system.getSource("RSSI 900M")
        or system.getSource("Rx RSSI1")
        or system.getSource("Rx RSSI2")
end

--- Create S.Port sensor and return sendFn, pollFn.
--- Returns nil, nil if sensor creation fails.
local function initSportTransport()
    if type(sport) ~= "table" or type(sport.getSensor) ~= "function" then
        return nil, nil
    end
    local rssi = findRssi()
    if not rssi then return nil, nil end

    local ok, sensor = pcall(sport.getSensor, { primId = 0x32 })
    if not ok or not sensor then return nil, nil end
    pcall(function() sensor:module(rssi:module()) end)

    _sportSensor = sensor

    -- sendFn: takes 6-byte payload table, packs into S.Port pushFrame
    -- (Rotorflight: MSP/sp.lua mspSend)
    local function sendFn(payload)
        local dataId = payload[1] + (payload[2] << 8)
        local value  = 0
        for i = 3, #payload do
            value = value + (payload[i] << ((i - 3) * 8))
        end
        local ret = sensor:pushFrame({
            physId = 0x0D,
            primId = 0x30,
            appId  = dataId,
            value  = value,
        })
        if ret then
            _pushOk = _pushOk + 1
        else
            _pushFail = _pushFail + 1
        end
        return ret
    end

    -- pollFn: pops S.Port frames, filters for MSP replies, returns 6-byte table
    -- (Rotorflight: MSP/sp.lua mspPoll + smartPortTelemetryPop)
    local function pollFn()
        while true do
            local frame = sensor:popFrame()
            if not frame then return nil end

            local sId = frame:physId()
            local fId = frame:primId()
            local dId = frame:appId()
            local val = frame:value()

            -- Duplicate filter (Rotorflight pattern)
            if sId == _lastSId and fId == _lastFId
               and dId == _lastDId and val == _lastVal then
                -- Skip duplicate, keep draining
            else
                _lastSId = sId
                _lastFId = fId
                _lastDId = dId
                _lastVal = val

                -- Filter for MSP reply frames
                if (sId == 0x1B or sId == 0x00) and fId == 0x32 then
                    -- Extract 6 raw chunk bytes
                    local p = {}
                    p[1] = dId & 0xFF
                    p[2] = (dId >> 8) & 0xFF
                    p[3] = val & 0xFF
                    p[4] = (val >> 8) & 0xFF
                    p[5] = (val >> 16) & 0xFF
                    p[6] = (val >> 24) & 0xFF
                    return p
                end
            end
        end
    end

    return sendFn, pollFn
end

-- -- CRSF transport stub ------------------------------------------------------
-- TODO: implement CRSF sendFn/pollFn when needed

local function initCrsfTransport()
    return nil, nil
end

-- -- Config file I/O ----------------------------------------------------------

local function loadConfig()
    local f = io.open(CONFIG_PATH, "r")
    if f then
        local str = f:read(2048)
        f:close()
        app.load_config_string(str)
    end
end

local function saveConfig()
    local f = io.open(CONFIG_PATH, "w")
    if f then
        f:write(app.save_config_string())
        f:close()
    end
end

-- -- Shared init --------------------------------------------------------------
local _appReady = false
local _transportReady = false
local _lastTransportRetry = 0
local TRANSPORT_RETRY_INTERVAL = 3

local function initTransport()
    local mode = app.config.transport
    local sendFn, pollFn

    if mode == "crsf" then
        sendFn, pollFn = initCrsfTransport()
    else
        sendFn, pollFn = initSportTransport()
    end

    app.init_transport(sendFn, pollFn, clock)
    _transportReady = true
end

local function initApp()
    loadConfig()
    if not _appReady then
        initChannelSources()
        app.setup({
            getChannel = getChannel,
            clock      = clock,
            bitops     = bitops,
        })
        _appReady = true
    end
    if not _transportReady then
        initTransport()
    end
end

local function reloadConfigAndTransport()
    loadConfig()
    _transportReady = false
    initTransport()
end

-- ------------------------------------------------------------------------------
-- BACKGROUND TASK � runs per-model when enabled in Model > Lua
-- ------------------------------------------------------------------------------

local function taskInit()
    initApp()
end

local function taskWakeup()
    if not _appReady then return end

    if not _transportReady then
        initTransport()
    end

    if not msp.is_available() then
        local now = os.clock()
        if (now - _lastTransportRetry) >= TRANSPORT_RETRY_INTERVAL then
            _lastTransportRetry = now
            reloadConfigAndTransport()
        end
        return
    end

    app.update()
end

-- ------------------------------------------------------------------------------
-- SYSTEM TOOL � config UI (System > Tools)
-- ------------------------------------------------------------------------------

-- -- UI state -----------------------------------------------------------------
local _uiField = 1
local _uiEditing = false
local _uiPage = 1   -- 1 = config, 2 = channel monitor
local _uiFields = { "enabled", "start_channel", "end_channel", "resolution", "transport" }
local _transportOpts = { "crsf", "sport" }
local _resolutionLabels = { "2-bit", "4-bit", "8-bit", "16-bit" }

local KEY_ENTER       = 97
local KEY_RTN         = 99
local KEY_ROTARY_LEFT = 4099
local KEY_ROTARY_RIGHT = 4100

local CONSUME_KEYS = {
    [97]  = true, [33]  = true, [65]  = true, [129] = true,
    [99]  = true, [35]  = true, [67]  = true, [131] = true,
}

local _longPressHandled = false

local function adjustField(delta)
    local key = _uiFields[_uiField]
    local cfg = app.config
    if key == "enabled" then
        cfg.enabled = not cfg.enabled
    elseif key == "start_channel" then
        cfg.start_channel = math.max(9, math.min(32, cfg.start_channel + delta))
        if cfg.end_channel < cfg.start_channel then
            cfg.end_channel = cfg.start_channel
        end
    elseif key == "end_channel" then
        cfg.end_channel = math.max(cfg.start_channel, math.min(32, cfg.end_channel + delta))
    elseif key == "resolution" then
        cfg.resolution = math.max(0, math.min(3, cfg.resolution + delta))
    elseif key == "transport" then
        local idx = 1
        for i, v in ipairs(_transportOpts) do
            if v == cfg.transport then idx = i; break end
        end
        idx = idx + delta
        if idx < 1 then idx = #_transportOpts end
        if idx > #_transportOpts then idx = 1 end
        cfg.transport = _transportOpts[idx]
    end
end

local function toolCreate()
    loadConfig()
    initApp()
    return {}
end

local function toolWakeup(_widget)
    -- UI only — background task does app.update()
    lcd.invalidate()
end

local function paintConfig(w, h)
    local cfg = app.config
    local st  = app.status

    -- Title
    lcd.font(FONT_STD)
    lcd.color(lcd.RGB(255, 255, 255))
    lcd.drawText(10, 5, "MSP Channel Extender")

    -- Status line
    lcd.font(FONT_XS)
    local statusStr = string.format("Transport: %s  |  AUX TX: %d  Probe: %d  Q: %d  |  %s",
        st.transport_name, st.aux_send_count or 0, st.probe_count or 0,
        st.queue_len or 0,
        st.running and "RUNNING" or st.last_error)
    lcd.color(st.running and lcd.RGB(100, 255, 100) or lcd.RGB(255, 100, 100))
    lcd.drawText(10, 30, statusStr)

    -- Push success/fail line
    local pushStr = string.format("Push OK: %d  Fail: %d  Chunks/msg: %d  RX: %d",
        _pushOk, _pushFail, msp.last_chunk_count or 0, msp.rx_decoded_total or 0)
    lcd.color(lcd.RGB(180, 180, 180))
    lcd.drawText(10, 42, pushStr)

    -- Config fields
    lcd.font(FONT_S)
    local y = 58
    local lineH = 25
    local labels = { "Enabled", "Start CH", "End CH", "Resolution", "Transport" }
    local values = {
        cfg.enabled and "ON" or "OFF",
        tostring(cfg.start_channel),
        tostring(cfg.end_channel),
        _resolutionLabels[cfg.resolution + 1] or "?",
        cfg.transport,
    }

    for i = 1, #labels do
        local selected = (_uiField == i)
        if selected then
            lcd.color(lcd.RGB(40, 40, 80))
            lcd.drawFilledRectangle(5, y - 2, w - 10, lineH)
        end

        lcd.color(lcd.RGB(200, 200, 200))
        lcd.drawText(15, y, labels[i])

        if selected and _uiEditing then
            lcd.color(lcd.RGB(255, 220, 50))
        else
            lcd.color(lcd.RGB(255, 255, 255))
        end
        lcd.drawText(w - 120, y, values[i])

        y = y + lineH
    end

    -- Help text
    lcd.font(FONT_XS)
    lcd.color(lcd.RGB(150, 150, 150))
    lcd.drawText(10, h - 20, "Scroll: navigate  Enter: edit  RTN: back  ENTER long: monitor")
end

local function paintMonitor(w, h)
    local cfg = app.config
    local st  = app.status
    local ch  = app.last_channels

    -- Title
    lcd.font(FONT_STD)
    lcd.color(lcd.RGB(255, 255, 255))
    lcd.drawText(10, 5, "Channel Monitor")

    -- Status
    lcd.font(FONT_XS)
    local chunkInfo = msp.last_chunk_count or 0
    local txRate = st.tx_rate or 0
    local statusStr = string.format("AUX TX:%d  Q:%d  Push OK:%d Fail:%d  %.1f msg/s  %s",
        st.aux_send_count or 0, st.queue_len or 0,
        _pushOk, _pushFail, txRate,
        st.running and "RUN" or "STOP")
    lcd.color(st.running and lcd.RGB(100, 255, 100) or lcd.RGB(255, 100, 100))
    lcd.drawText(10, 30, statusStr)

    -- RX counters (critical for debugging reply path)
    local rxRaw = msp.rx_count or 0
    local rxDecoded = msp.rx_decoded_total or 0
    local rxStr = string.format("RX raw:%d  decoded:%d  log:%d", rxRaw, rxDecoded, #(msp.rx_log or {}))
    lcd.color(rxDecoded > 0 and lcd.RGB(100, 255, 100) or lcd.RGB(255, 180, 50))
    lcd.drawText(10, 42, rxStr)

    -- TX Debug: last body hex + per-chunk push results
    lcd.font(FONT_XS)
    local y = 54
    local lineH = 13

    -- Body hex (truncated)
    local bodyHex = msp.tx_body_hex or ""
    if #bodyHex > 60 then bodyHex = string.sub(bodyHex, 1, 60) .. ".." end
    lcd.color(lcd.RGB(180, 180, 255))
    lcd.drawText(10, y, bodyHex)
    y = y + lineH

    -- Per-chunk hex + push result
    local chunkLog = msp.tx_chunk_log or {}
    for ci = 1, math.min(#chunkLog, 6) do
        local entry = chunkLog[ci]
        local okStr = entry.ok and "OK" or "FAIL"
        local line = string.format("C%d[%s] %s", ci, okStr, entry.hex)
        lcd.color(entry.ok and lcd.RGB(100, 255, 100) or lcd.RGB(255, 80, 80))
        lcd.drawText(10, y, line)
        y = y + lineH
    end
    y = y + 2

    -- Channel values in two columns
    lcd.font(FONT_S)
    local colW = (w - 20) / 2
    local col = 0

    for i = 1, #ch do
        local chNum = cfg.start_channel + i - 1
        local val = ch[i]
        local x = 10 + col * colW

        lcd.color(lcd.RGB(100, 255, 100))
        lcd.drawText(x, y, string.format("CH%02d: %d", chNum, val))

        col = col + 1
        if col >= 2 then
            col = 0
            y = y + lineH + 4
        end
    end

    -- Decoded MSP response log
    lcd.font(FONT_XS)
    local rxLog = msp.rx_log
    local logLineH = 14
    local maxLogLines = math.min(#rxLog, 4)
    local logY = h - 15 - (maxLogLines * logLineH) - 16
    lcd.color(lcd.RGB(200, 200, 100))
    lcd.drawText(10, logY, string.format("Probe RX (total: %d):", msp.rx_decoded_total or 0))
    logY = logY + 14
    local startIdx = #rxLog - maxLogLines + 1
    if startIdx < 1 then startIdx = 1 end
    for i = startIdx, #rxLog do
        local m = rxLog[i]
        local cmdStr = string.format("V%d CMD=0x%04X sz=%d", m.ver, m.cmd, m.size)
        local dataStr = m.dataHex or ""
        if #dataStr > 30 then
            dataStr = string.sub(dataStr, 1, 30) .. "..."
        end
        local line = cmdStr
        if m.error then line = line .. " ERR" end
        if #dataStr > 0 then line = line .. " [" .. dataStr .. "]" end
        local row = i - startIdx
        lcd.color(m.error and lcd.RGB(255, 80, 80) or lcd.RGB(180, 220, 100))
        lcd.drawText(10, logY + row * logLineH, line)
    end

    -- Help
    lcd.font(FONT_XS)
    lcd.color(lcd.RGB(150, 150, 150))
    lcd.drawText(10, h - 15, "RTN or ENTER long: back to config")
end

local function toolPaint(_widget)
    local w, h = lcd.getWindowSize()

    if _uiPage == 1 then
        paintConfig(w, h)
    else
        paintMonitor(w, h)
    end
end

local function toolEvent(_widget, category, value, _x, _y)
    if category == EVT_KEY then
        -- ENTER long: toggle page (with repeat guard)
        if value == 65 then
            if not _longPressHandled then
                _longPressHandled = true
                if _uiPage == 1 then
                    _uiPage = 2
                else
                    _uiPage = 1
                end
            end
            return true
        end
        if value == 33 then
            _longPressHandled = false
            return true
        end

        if _uiPage == 1 then
            if value == KEY_ENTER then
                _uiEditing = not _uiEditing
                return true
            elseif value == KEY_RTN then
                if _uiEditing then
                    _uiEditing = false
                    saveConfig()
                else
                    system.exit()
                end
                return true
            elseif value == KEY_ROTARY_RIGHT then
                if _uiEditing then
                    adjustField(1)
                else
                    _uiField = math.min(#_uiFields, _uiField + 1)
                end
                return true
            elseif value == KEY_ROTARY_LEFT then
                if _uiEditing then
                    adjustField(-1)
                else
                    _uiField = math.max(1, _uiField - 1)
                end
                return true
            end
        else
            if value == KEY_RTN or value == 35 then
                _uiPage = 1
                return true
            end
        end

        if CONSUME_KEYS[value] then return true end
    end
    return false
end

local function toolClose(_widget)
    saveConfig()
    -- Transport stays alive — background task keeps running
end

-- -- Registration -------------------------------------------------------------

local function init()
    local ok, icon = pcall(lcd.loadMask, "icon.png")
    if not ok then icon = nil end

    system.registerSystemTool({
        key     = "MSPChExt",
        name    = function() return "MSP Channel Extender" end,
        icon    = icon,
        create  = toolCreate,
        wakeup  = toolWakeup,
        paint   = toolPaint,
        event   = toolEvent,
        close   = toolClose,
    })

    system.registerTask({
        key    = "MSPChBg",
        name   = "MSP Channel Extender [Background]",
        init   = taskInit,
        wakeup = taskWakeup,
    })
end

return { init = init }
