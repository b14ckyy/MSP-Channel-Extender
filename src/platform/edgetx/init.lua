-- MSP Channel Extender — EdgeTX Mix Script (background sender)
--
-- Runs continuously in background (~30ms cycle) as a Mix Script.
-- Reads RC channels and sends MSP2_INAV_SET_AUX_RC via S.Port queue.
-- No LCD access — config is managed by the companion Tool Script.
--
-- Install: copy to /SCRIPTS/MIXES/chext.lua on SD card
-- Then assign in model setup ? Custom Scripts

local app = require("main")
local msp = require("msp")

-- -- Config file path ---------------------------------------------------------
local CONFIG_PATH = "/SCRIPTS/TOOLS/chext.cfg"

-- -- Bitwise ops (EdgeTX Lua 5.3 — bit32 library) ----------------------------
local bitops = {
    band   = bit32.band,
    bor    = bit32.bor,
    bxor   = bit32.bxor,
    lshift = bit32.lshift,
    rshift = bit32.rshift,
}

-- -- Channel reading (EdgeTX) -------------------------------------------------

local function getChannel(ch)
    local val = getValue("ch" .. ch)
    if not val then return 1500 end
    return math.floor(val * 512 / 1024 + 1500)
end

-- -- Clock (EdgeTX) ----------------------------------------------------------

local function clock()
    return getTime() / 100
end

-- -- Transport: S.Port send + poll (Rotorflight sp.lua pattern) ---------------
-- Duplicate frame filter state
local _lastSId, _lastFId, _lastDId, _lastVal

local function initSportTransport()
    if type(sportTelemetryPush) ~= "function" then return nil, nil end
    if type(sportTelemetryPop) ~= "function" then return nil, nil end

    -- sendFn: 6-byte payload ? S.Port push
    local function sendFn(payload)
        local dataId = payload[1] + bit32.lshift(payload[2], 8)
        local value  = 0
        for i = 3, #payload do
            value = value + bit32.lshift(payload[i], (i - 3) * 8)
        end
        return sportTelemetryPush(0x0D, 0x30, dataId, value)
    end

    -- pollFn: pop S.Port, filter dupes + MSP replies, return 6-byte table
    local function pollFn()
        while true do
            local sId, fId, dId, val = sportTelemetryPop()
            if not sId then return nil end

            if sId == _lastSId and fId == _lastFId
               and dId == _lastDId and val == _lastVal then
                -- duplicate, skip
            else
                _lastSId = sId
                _lastFId = fId
                _lastDId = dId
                _lastVal = val

                if (sId == 0x1B or sId == 0x00) and fId == 0x32 then
                    local p = {}
                    p[1] = bit32.band(dId, 0xFF)
                    p[2] = bit32.band(bit32.rshift(dId, 8), 0xFF)
                    p[3] = bit32.band(val, 0xFF)
                    p[4] = bit32.band(bit32.rshift(val, 8), 0xFF)
                    p[5] = bit32.band(bit32.rshift(val, 16), 0xFF)
                    p[6] = bit32.band(bit32.rshift(val, 24), 0xFF)
                    return p
                end
            end
        end
    end

    return sendFn, pollFn
end

-- -- Config file I/O ----------------------------------------------------------

local function loadConfig()
    local ok, err = pcall(function()
        local f = io.open(CONFIG_PATH, "r")
        if not f then return end
        local str = io.read(f, 512)
        io.close(f)
        if type(str) == "string" and #str > 0 then
            app.load_config_string(str)
        end
    end)
end

-- -- Mix Script interface -----------------------------------------------------

local function init()
    loadConfig()
    app.setup({
        getChannel = getChannel,
        clock      = clock,
        bitops     = bitops,
    })

    local sendFn, pollFn = initSportTransport()
    app.init_transport(sendFn, pollFn, clock)
end

local function run()
    app.update()
    return 0
end

return { init = init, run = run, output = { "ChExt" } }
