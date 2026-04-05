-- MSP Channel Extender � Shared application logic
--
-- Platform-agnostic core: config management, channel reading, MSP queue.
-- Platform layers inject their I/O functions via app.setup().

local msp = require("msp")

local app = {}

-- -- Default configuration ----------------------------------------------------
local config = {
    start_channel = 9,    -- first channel (1-based, CH9 minimum)
    end_channel   = 16,   -- last channel (1-based, CH9-CH32)
    resolution    = 2,    -- 0=2bit, 1=4bit, 2=8bit, 3=16bit
    transport = "sport",  -- "crsf" or "sport"
    enabled   = true,
}

-- Expose config for UI
app.config = config

-- -- Platform callbacks (injected via setup) ----------------------------------
local _getChannel = nil   -- function(ch_1based) ? value (1000-2000)
local _clock      = nil   -- function() ? time in seconds
local _initialized = false

-- AUX_RC send counter
local _auxSendCount = 0

-- TX rate tracking
local _rateWindowStart = 0
local _rateWindowCount = 0
local _txRate = 0          -- msgs/sec (updated every second)

-- -- Status (exposed for UI) --------------------------------------------------
app.status = {
    transport_name = "none",
    send_count     = 0,
    aux_send_count = 0,
    last_error     = "",
    running        = false,
    probe_count    = 0,
    queue_len      = 0,
    tx_rate        = 0,
}

-- Debug: last channel values sent (populated on each send)
app.last_channels = {}

-- -- Setup --------------------------------------------------------------------
--- Called once by platform layer after injecting bitops.
--- @param opts table {getChannel, clock, bitops}
function app.setup(opts)
    _getChannel = opts.getChannel
    _clock      = opts.clock

    -- Inject bitwise operations into MSP module
    msp.setup(opts.bitops)
end

--- Initialize transport. Called by platform after setup().
--- @param sendFn  function(payload6) ? bool
--- @param pollFn  function() ? {b1..b6} or nil
--- @param clockFn function() ? seconds
function app.init_transport(sendFn, pollFn, clockFn)
    if sendFn and pollFn then
        msp.init(sendFn, pollFn, clockFn or _clock)
        app.status.running = true
        app.status.last_error = ""
        -- Detect transport name from config
        if config.transport == "crsf" then
            app.status.transport_name = "CRSF"
        else
            app.status.transport_name = "S.Port"
        end
    else
        app.status.transport_name = "none"
        app.status.running = false
        app.status.last_error = "No transport found"
    end
    _initialized = true
    _lastSend = 0
end

-- -- Config helpers -----------------------------------------------------------

function app.set_config(key, value)
    if config[key] ~= nil then
        config[key] = value
    end
end

function app.get_config(key)
    return config[key]
end

--- Load config from a key=value string.
function app.load_config_string(str)
    if not str then return end
    local pos = 1
    local slen = #str
    while pos <= slen do
        local nl = string.find(str, "\n", pos, true)
        local line = string.sub(str, pos, nl and (nl - 1) or slen)
        pos = (nl or slen) + 1
        local eq = string.find(line, "=", 1, true)
        if eq and eq > 1 then
            local k = string.sub(line, 1, eq - 1)
            local v = string.sub(line, eq + 1)
            if k == "start_channel" or k == "end_channel" or k == "resolution" then
                local n = tonumber(v)
                if n then config[k] = n end
            elseif k == "transport" then
                config[k] = v
            elseif k == "enabled" then
                config[k] = (v == "true" or v == "1")
            end
        end
    end
    config.start_channel = math.max(9, math.min(32, config.start_channel))
    config.end_channel   = math.max(config.start_channel, math.min(32, config.end_channel))
    config.resolution    = math.max(0, math.min(3, config.resolution))
end

--- Serialize config to a key=value string.
function app.save_config_string()
    local lines = {}
    lines[#lines + 1] = "start_channel=" .. config.start_channel
    lines[#lines + 1] = "end_channel=" .. config.end_channel
    lines[#lines + 1] = "resolution=" .. config.resolution
    lines[#lines + 1] = "transport=" .. config.transport
    lines[#lines + 1] = "enabled=" .. tostring(config.enabled)
    return table.concat(lines, "\n")
end

-- -- Main update loop ---------------------------------------------------------
--- Call once per wakeup from the platform layer.
--- Reply-driven: keeps exactly 1 AUX_RC message in queue.
--- FC reply triggers next send (via processQueue cooldown).

function app.update()
    if not _initialized then return end
    if not config.enabled then return end
    if not msp.is_available() then return end

    -- Keep queue fed: add next AUX_RC if queue is empty
    if msp.queueLen() == 0 then
        local numCh = config.end_channel - config.start_channel + 1
        local channels = {}
        for i = 1, numCh do
            channels[i] = _getChannel(config.start_channel + i - 1)
        end
        app.last_channels = channels

        local start0 = config.start_channel - 1
        local payload = msp.build_aux_rc_payload(channels, start0, config.resolution)
        msp.add({ command = msp.MSP2_INAV_SET_AUX_RC, payload = payload, flag = 0 })

        _auxSendCount = _auxSendCount + 1
        app.status.aux_send_count = _auxSendCount
        app.status.send_count = app.status.send_count + 1

        -- TX rate: count completed messages per second window
        local now = _clock()
        _rateWindowCount = _rateWindowCount + 1
        if now - _rateWindowStart >= 1.0 then
            _txRate = _rateWindowCount / (now - _rateWindowStart)
            _rateWindowStart = now
            _rateWindowCount = 0
        end
        app.status.tx_rate = _txRate
    end

    -- Process MSP queue (reply-driven: 4 chunks per wakeup, reply = next msg)
    msp.processQueue()
    app.status.queue_len = msp.queueLen()
end

return app
