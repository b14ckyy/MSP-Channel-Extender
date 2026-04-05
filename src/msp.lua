-- MSP Channel Extender � MSP protocol & transport abstraction
--
-- Architecture based on Rotorflight ETHOS (MSP/common.lua + MSP/mspQueue.lua).
-- Key principle: queue-based message management, one chunk per wakeup cycle.
-- Native MSPv2 support for INAV commands.
--
-- Designed for dual-platform use (ETHOS Lua 5.4 + EdgeTX Lua 5.3).
-- Bitwise ops are injected by the platform layer via msp.setup().

local msp = {}

-- -- Bitwise ops (injected by platform) ---------------------------------------
local band, bor, bxor, lshift, rshift

function msp.setup(ops)
    band   = ops.band
    bor    = ops.bor
    bxor   = ops.bxor
    lshift = ops.lshift
    rshift = ops.rshift
end

-- -- Constants ----------------------------------------------------------------

-- MSP commands
msp.MSP2_INAV_SET_AUX_RC          = 0x2230
msp.MSP2_INAV_STATUS              = 0x2000
msp.MSP2_INAV_SET_GEOZONE_VERTEX  = 0x2213

-- Resolution modes (bits 2-0 of definition byte)
msp.RES_2BIT  = 0   -- 3 positions: 1000, 1500, 2000
msp.RES_4BIT  = 1   -- 15 values, ~71us steps
msp.RES_8BIT  = 2   -- 255 values, ~4us steps
msp.RES_16BIT = 3   -- direct PWM value

-- S.Port chunk size (6 usable bytes per frame)
local SPORT_CHUNK = 6

-- MSP-over-transport status byte flags
local ST_START    = 0x10
local ST_VER_V2   = 0x40   -- bits5-6 = 10
local ST_SEQ_MASK = 0x0F

-- -- CRC8 DVB-S2 (MSPv2 checksum) --------------------------------------------

function msp.crc8_dvb_s2(crc, byte)
    crc = bxor(crc, byte)
    for _ = 1, 8 do
        if band(crc, 0x80) ~= 0 then
            crc = bxor(band(lshift(crc, 1), 0xFF), 0xD5)
        else
            crc = band(lshift(crc, 1), 0xFF)
        end
    end
    return crc
end

-- -- MSPv2 body builder -------------------------------------------------------
-- Builds the complete V2 body: flag, cmd_lo, cmd_hi, size_lo, size_hi,
-- [payload...], crc8.  CRC8-DVB-S2 is included � no extra transport CRC.

function msp.build_v2_body(cmd, payload, flag)
    flag    = flag or 0
    payload = payload or {}
    local size = #payload

    local body = {}
    body[1] = flag
    body[2] = band(cmd, 0xFF)
    body[3] = band(rshift(cmd, 8), 0xFF)
    body[4] = band(size, 0xFF)
    body[5] = band(rshift(size, 8), 0xFF)

    for i = 1, size do
        body[5 + i] = payload[i]
    end

    local crc = 0
    for i = 1, #body do
        crc = msp.crc8_dvb_s2(crc, body[i])
    end
    body[#body + 1] = crc

    return body
end

-- -- PWM-to-encoded value conversion ------------------------------------------

function msp.pwm_to_encoded(pwm, resolution)
    if not pwm then return 0 end
    if resolution == 0 then
        if pwm < 1250 then return 1
        elseif pwm < 1750 then return 2
        else return 3 end
    elseif resolution == 1 then
        local val = math.floor((pwm - 1000) / 71 + 0.5) + 1
        if val < 1 then val = 1 end
        if val > 15 then val = 15 end
        return val
    elseif resolution == 2 then
        local val = math.floor((pwm - 1000) * 254 / 1000 + 0.5) + 1
        if val < 1 then val = 1 end
        if val > 255 then val = 255 end
        return val
    else
        if pwm < 1 then pwm = 1 end
        if pwm > 65535 then pwm = 65535 end
        return math.floor(pwm)
    end
end

-- -- Build MSP2_SET_AUX_RC payload --------------------------------------------

function msp.build_aux_rc_payload(channels, start_ch_0based, resolution)
    local defByte = bor(lshift(band(start_ch_0based, 0x1F), 3), band(resolution, 0x07))
    local payload = { defByte }
    local numCh = #channels

    if resolution == 0 then
        for i = 1, numCh, 4 do
            local b = 0
            for j = 0, 3 do
                if (i + j) <= numCh then
                    local val = msp.pwm_to_encoded(channels[i + j], resolution)
                    b = bor(b, lshift(band(val, 0x03), (3 - j) * 2))
                end
            end
            payload[#payload + 1] = b
        end
    elseif resolution == 1 then
        for i = 1, numCh, 2 do
            local hi = msp.pwm_to_encoded(channels[i], resolution)
            local lo = 0
            if (i + 1) <= numCh then
                lo = msp.pwm_to_encoded(channels[i + 1], resolution)
            end
            payload[#payload + 1] = bor(lshift(band(hi, 0x0F), 4), band(lo, 0x0F))
        end
    elseif resolution == 2 then
        for i = 1, numCh do
            payload[#payload + 1] = msp.pwm_to_encoded(channels[i], resolution)
        end
    else
        for i = 1, numCh do
            local val = msp.pwm_to_encoded(channels[i], resolution)
            payload[#payload + 1] = band(val, 0xFF)
            payload[#payload + 1] = band(rshift(val, 8), 0xFF)
        end
    end

    return payload
end

-- -- Geozone vertex probe payload (dummy data for testing) --------------------

function msp.build_geozone_vertex_payload(zoneIdx, vertexIdx, lat1e7, lon1e7)
    zoneIdx   = zoneIdx or 0
    vertexIdx = vertexIdx or 0
    lat1e7    = lat1e7 or 0
    lon1e7    = lon1e7 or 0
    local function i32le(v)
        if v < 0 then v = v + 0x100000000 end
        return band(v, 0xFF),
               band(rshift(v, 8), 0xFF),
               band(rshift(v, 16), 0xFF),
               band(rshift(v, 24), 0xFF)
    end
    local la1, la2, la3, la4 = i32le(lat1e7)
    local lo1, lo2, lo3, lo4 = i32le(lon1e7)
    return { zoneIdx, vertexIdx, la1, la2, la3, la4, lo1, lo2, lo3, lo4 }
end


-- ------------------------------------------------------------------------------
-- TRANSPORT LAYER (Rotorflight: MSP/common.lua + MSP/sp.lua pattern)
-- ------------------------------------------------------------------------------

-- Platform I/O (injected via msp.init)
local _sendFn  = nil   -- function(payload6) ? bool   (push one 6-byte S.Port chunk)
local _pollFn  = nil   -- function() ? {b1..b6} or nil (pop next MSP reply chunk)
local _clockFn = nil   -- function() ? seconds (fractional)

-- TX state (Rotorflight: mspSeq, mspTxBuf, mspTxIdx)
local _txSeq     = 0
local _txBuf     = {}
local _txIdx     = 1
local _txLastCmd = 0

-- RX reassembly state (Rotorflight: mspReceivedReply)
local _rxBuf       = {}
local _rxStarted   = false
local _rxExpect    = 0       -- total body bytes expected
local _rxError     = false
local _rxReq       = 0
local _rxRemoteSeq = 0

-- Debug / diagnostics (exposed for UI)
msp.tx_chunk_log    = {}      -- per-chunk: {hex=, ok=}
msp.tx_body_hex     = ""
msp.last_chunk_count = 0
msp.rx_count        = 0       -- raw MSP reply chunks received
msp.rx_decoded_total = 0      -- complete messages decoded
msp.rx_log          = {}      -- last N decoded responses
msp.rx_log_max      = 8

--- Initialize transport. Called once by platform layer.
--- @param sendFn  function(payload6) ? bool
--- @param pollFn  function() ? {b1..b6} or nil
--- @param clockFn function() ? seconds
function msp.init(sendFn, pollFn, clockFn)
    _sendFn    = sendFn
    _pollFn    = pollFn
    _clockFn   = clockFn
    _txBuf     = {}
    _txIdx     = 1
    _txSeq     = 0
    _rxBuf     = {}
    _rxStarted = false
end

function msp.is_available()
    return _sendFn ~= nil and _pollFn ~= nil
end


-- -- mspProcessTxQ (Rotorflight common.lua pattern) ---------------------------
-- Sends exactly ONE chunk of the current TX buffer.
-- Returns true if more chunks remain, false if done or nothing to send.

local function mspProcessTxQ()
    if #_txBuf == 0 then return false end

    local payload = {}

    -- Status byte: V2 version bits + sequence counter
    payload[1] = bor(band(_txSeq, ST_SEQ_MASK), ST_VER_V2)
    _txSeq = band(_txSeq + 1, 0x0F)

    -- Start flag on first chunk
    if _txIdx == 1 then
        payload[1] = bor(payload[1], ST_START)
    end

    -- Fill body bytes (up to 5 per S.Port chunk)
    local i = 2
    while i <= SPORT_CHUNK and _txIdx <= #_txBuf do
        payload[i] = _txBuf[_txIdx]
        _txIdx = _txIdx + 1
        i = i + 1
    end

    -- Zero-pad last chunk
    local done = (_txIdx > #_txBuf)
    if done then
        while i <= SPORT_CHUNK do
            payload[i] = 0
            i = i + 1
        end
    end

    -- Send
    local ok = _sendFn(payload)

    -- Debug: record chunk hex + push result
    local hexParts = {}
    for ci = 1, #payload do
        hexParts[ci] = string.format("%02X", payload[ci])
    end
    msp.tx_chunk_log[#msp.tx_chunk_log + 1] = {
        hex = table.concat(hexParts, " "),
        ok  = ok,
    }

    if done then
        _txBuf = {}
        _txIdx = 1
        return false
    end

    return true
end


-- -- mspSendRequest (Rotorflight common.lua pattern) --------------------------
-- Builds V2 body and sends the FIRST chunk.
-- Returns nil if TX busy, otherwise result of first mspProcessTxQ call.

local function mspSendRequest(cmd, payload, flag)
    -- Busy: previous message still being chunked
    if #_txBuf ~= 0 then return nil end

    local body = msp.build_v2_body(cmd, payload or {}, flag or 0)
    _txBuf     = body
    _txIdx     = 1
    _txLastCmd = cmd

    -- Debug
    local bh = {}
    for bi = 1, #body do bh[bi] = string.format("%02X", body[bi]) end
    msp.tx_body_hex = string.format("CMD %04X:", cmd) .. table.concat(bh, " ")
    msp.tx_chunk_log = {}
    msp.last_chunk_count = math.ceil(#body / (SPORT_CHUNK - 1))

    -- Send first chunk (Rotorflight: mspSendRequest calls mspProcessTxQ once)
    return mspProcessTxQ()
end


-- -- mspClearTxBuf ------------------------------------------------------------

local function mspClearTxBuf()
    _txBuf = {}
    _txIdx = 1
end


-- -- Response reassembly (Rotorflight common.lua, adapted for V2) -------------
-- payload: 6-byte table from pollFn (already extracted from S.Port frame).
-- Returns true (complete), false (need more), nil (error/skip).

local function mspReceivedReply(payload)
    local status  = payload[1]
    local version = band(rshift(band(status, 0x60), 5), 0x03)
    local start   = band(status, ST_START) ~= 0
    local seq     = band(status, ST_SEQ_MASK)

    if start then
        _rxBuf     = {}
        _rxError   = band(status, 0x80) ~= 0
        _rxStarted = true
        _rxReq     = _txLastCmd

        -- Accumulate body bytes from this chunk (positions 2..6)
        for j = 2, SPORT_CHUNK do
            _rxBuf[#_rxBuf + 1] = payload[j]
        end

        if version == 2 and #_rxBuf >= 5 then
            local payloadSize = _rxBuf[4] + lshift(_rxBuf[5], 8)
            _rxExpect = 5 + payloadSize   -- header(5) + payload (NO CRC8 in S.Port MSP reply)
        else
            -- V1 fallback: size(1) + cmd(1) + payload (no CRC in S.Port transport)
            _rxExpect = 2 + _rxBuf[1]
        end

    elseif not _rxStarted then
        return nil   -- orphan continuation

    elseif band(_rxRemoteSeq + 1, 0x0F) ~= seq then
        -- Sequence mismatch � lost chunk
        _rxStarted = false
        return nil

    else
        -- Continuation chunk
        for j = 2, SPORT_CHUNK do
            _rxBuf[#_rxBuf + 1] = payload[j]
        end
    end

    _rxRemoteSeq = seq

    -- Check completeness
    if #_rxBuf < _rxExpect then
        return false   -- need more chunks
    end

    -- Complete!
    _rxStarted = false

    -- Extract command from V2 header (no CRC8 in S.Port MSP transport replies)
    if version == 2 and #_rxBuf >= 3 then
        _rxReq = _rxBuf[2] + lshift(_rxBuf[3], 8)
    end

    return true
end


-- -- Log a decoded RX response (helper, used by drain and pollReply) ----------

local function logDecodedReply()
    if #_rxBuf < 5 then return end
    local cmd  = _rxBuf[2] + lshift(_rxBuf[3], 8)
    local pSz  = _rxBuf[4] + lshift(_rxBuf[5], 8)
    local dta  = {}
    for i = 1, pSz do
        if _rxBuf[5 + i] then dta[#dta + 1] = _rxBuf[5 + i] end
    end
    local hexParts = {}
    for i = 1, #dta do
        hexParts[#hexParts + 1] = string.format("%02X", dta[i])
    end
    msp.rx_decoded_total = msp.rx_decoded_total + 1
    msp.rx_log[#msp.rx_log + 1] = {
        ver = 2, cmd = cmd, size = pSz,
        flag = _rxBuf[1], error = _rxError,
        data = dta, dataHex = table.concat(hexParts, " "),
    }
    if #msp.rx_log > msp.rx_log_max then
        table.remove(msp.rx_log, 1)
    end
end


-- -- Drain incoming S.Port frames (CRITICAL for multi-chunk transport) --------
-- S.Port is bidirectional: FC sends ack/response bytes that MUST be consumed.
-- Without draining, the push buffer stalls and subsequent chunks never reach
-- the FC.  Rotorflight handles this via mspPollReply's 50ms busy-loop;
-- for fire-and-forget (noReply) we must drain explicitly.

local function mspDrainInput()
    if not _pollFn then return end
    while true do
        local data = _pollFn()
        if not data then return end
        msp.rx_count = msp.rx_count + 1
        local result = mspReceivedReply(data)
        if result == true then
            logDecodedReply()
        end
    end
end


-- -- mspPollReply (Rotorflight common.lua pattern) ----------------------------
-- Polls for a complete MSP response with 50ms timeout (busy-wait).
-- Returns: cmd, buf, err  OR  nil (timeout / no reply).

local function mspPollReply()
    if not _pollFn then return end
    local startTime = _clockFn()

    while (_clockFn() - startTime < 0.05) do
        local data = _pollFn()
        if data then
            msp.rx_count = msp.rx_count + 1
            local result = mspReceivedReply(data)

            if result == true then
                _txLastCmd = 0
                logDecodedReply()
                return _rxReq, _rxBuf, _rxError
            end
        end
    end
end


-- ------------------------------------------------------------------------------
-- QUEUE CONTROLLER (Rotorflight: MSP/mspQueue.lua pattern)
-- ------------------------------------------------------------------------------
--
-- Usage:
--   msp.add({ command = 0x2230, payload = {...} })
--   msp.add({ command = 0x2000, processReply = function(self, buf) ... end })
--
-- Call msp.processQueue() once per wakeup.
-- Messages are sent one at a time: all chunks, then wait for reply,
-- then advance to next message.
--
-- Set noReply=true on a message to skip reply-wait (fire-and-forget).

local _queue        = {}
local _currentMsg   = nil
local _lastTimeSent = nil
local _retryCount   = 0
local _lastMsgDone  = 0     -- timestamp when last message finished sending

local MAX_RETRIES   = 3
local RETRY_DELAY   = 0.5   -- seconds before retrying a timed-out message
local MSG_COOLDOWN  = 0     -- no cooldown, reply-driven flow control

--- Check if queue is empty and no message is being processed.
function msp.isProcessed()
    return not _currentMsg and #_queue == 0
end

--- Number of messages in flight (queue + current).
function msp.queueLen()
    return #_queue + (_currentMsg and 1 or 0)
end

--- Add a message to the end of the queue.
--- message = {
---     command      = number,       -- MSPv2 command code
---     payload      = {bytes},      -- optional, default {}
---     flag         = number,       -- optional, default 0 (no DONT_REPLY)
---     noReply      = bool,         -- optional, skip reply-wait
---     processReply = function(self, buf),  -- optional callback on success
---     errorHandler = function(self),       -- optional callback on failure
--- }
function msp.add(message)
    _queue[#_queue + 1] = message
end

--- Clear the queue and abort current message.
function msp.clear()
    _queue = {}
    _currentMsg = nil
    _lastTimeSent = nil
    _retryCount = 0
    mspClearTxBuf()
end

--- Process queue — call once per wakeup.
--- Reply-driven: sends message, waits for FC reply, then advances.
--- Sends up to 4 chunks per wakeup for throughput.
function msp.processQueue()
    -- ALWAYS drain incoming S.Port frames first.
    -- If we're waiting for a reply, check if drain found it.
    local drainGotReply = false
    if _pollFn then
        while true do
            local data = _pollFn()
            if not data then break end
            msp.rx_count = msp.rx_count + 1
            local result = mspReceivedReply(data)
            if result == true then
                logDecodedReply()
                drainGotReply = true
            end
        end
    end

    if msp.isProcessed() then return end
    if not _sendFn then return end

    -- Pick next message from queue (with 20ms safety cooldown)
    if not _currentMsg then
        local now2 = _clockFn()
        if (now2 - _lastMsgDone) < MSG_COOLDOWN then
            return  -- wait for S.Port to settle between messages
        end
        _currentMsg = table.remove(_queue, 1)
        _retryCount = 0
        _lastTimeSent = nil
    end

    local now = _clockFn()

    -- Send request: first time, or retry after timeout
    if not _lastTimeSent or (_lastTimeSent + RETRY_DELAY < now) then
        if mspSendRequest(_currentMsg.command,
                          _currentMsg.payload or {},
                          _currentMsg.flag or 0) ~= nil then
            _lastTimeSent = now
            _retryCount = _retryCount + 1
        end
    end

    -- Send up to 4 chunks per wakeup
    mspProcessTxQ()
    mspProcessTxQ()
    mspProcessTxQ()
    mspProcessTxQ()

    -- Check if drain already found our reply
    if drainGotReply and _rxReq == _currentMsg.command then
        if _currentMsg.processReply then
            _currentMsg:processReply(_rxBuf)
        end
        _currentMsg = nil
        _lastTimeSent = nil
        _lastMsgDone = _clockFn()
        return
    end

    -- Check if all chunks sent and reply received during this wakeup
    if #_txBuf == 0 and _lastTimeSent then
        -- Try a quick poll (non-blocking, just check what's available now)
        if _pollFn then
            local data = _pollFn()
            if data then
                msp.rx_count = msp.rx_count + 1
                local result = mspReceivedReply(data)
                if result == true then
                    logDecodedReply()
                    if _rxReq == _currentMsg.command then
                        if _currentMsg.processReply then
                            _currentMsg:processReply(_rxBuf)
                        end
                        _currentMsg = nil
                        _lastTimeSent = nil
                        _lastMsgDone = _clockFn()
                        return
                    end
                end
            end
        end
    end

    -- Timeout: retry or abort
    if _lastTimeSent and (MAX_RETRIES >= 0 and _retryCount > MAX_RETRIES) then
        if _currentMsg.errorHandler then
            _currentMsg:errorHandler()
        end
        _currentMsg = nil
        _lastTimeSent = nil
        _lastMsgDone = _clockFn()
    end
end

return msp
