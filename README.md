# MSP Channel Extender

A dual-platform Lua application for **FrSky ETHOS** and **EdgeTX** radios that reads RC channel values and continuously sends them to an INAV flight controller via **MSP_SET_RAW_RC** over SmartPort or CRSF MSP passthrough.

Designed for scenarios where more than 8 channels are needed — the script reads a configurable range of channels (default: 9–16) and forwards them using MSPv2 with the NO_REPLY flag to minimize link traffic.

## Features

- **Dual platform**: Runs on both ETHOS (Lua 5.4) and EdgeTX (Lua 5.3)
- **Background operation**: Sends MSP messages continuously without user interaction
- **Configurable transport**: Choose CRSF or SmartPort passthrough in settings
- **Configurable**: Channel range, send interval, transport mode via simple config UI
- **MSPv2 NO_REPLY**: Uses the no-reply flag to avoid unnecessary response traffic
- **Chunked transport**: Handles MSP frame splitting for both S.Port (6-byte) and CRSF (58-byte) chunks

## Project Structure

```
src/
├── main.lua                       -- Shared app logic (config, channel reading, MSP sending)
├── msp.lua                        -- MSP protocol (CRC8, V2 framing, transport abstraction)
├── platform/
│   ├── ethos/
│   │   └── init.lua               -- ETHOS System Tool (background + config UI)
│   └── edgetx/
│       ├── init.lua               -- EdgeTX Mix Script (background sender)
│       └── config.lua             -- EdgeTX Tool Script (config UI)
```

## Installation

### ETHOS

Copy the `src/` folder contents to `/scripts/MSPChExt/` on your SD card:

```
SD:/scripts/MSPChExt/
├── main.lua
├── msp.lua
├── platform/ethos/init.lua
```

The system tool registers itself automatically. Open it from **System → Tools → MSP Channel Extender**.

### EdgeTX

1. **Mix Script** (background sender):
   Copy `src/platform/edgetx/init.lua` to `/SCRIPTS/MIXES/chext.lua` on the SD card.
   Also copy `src/main.lua` and `src/msp.lua` to `/SCRIPTS/MIXES/`.
   Then assign the script in **Model Setup → Custom Scripts**.

2. **Config Tool** (optional config UI):
   Copy `src/platform/edgetx/config.lua` to `/SCRIPTS/TOOLS/ChExtCfg.lua`.
   Run from **Radio → SD Card → TOOLS → ChExtCfg**.

Config file is stored at `/SCRIPTS/TOOLS/chext.cfg`.

## Configuration

| Setting | Default | Range | Description |
|---------|---------|-------|-------------|
| Enabled | ON | ON/OFF | Enable/disable MSP sending |
| First Channel | 9 | 1–24 | First RC channel to read |
| Last Channel | 16 | 1–24 | Last RC channel to read |
| Interval | 50 ms | 10–500 ms | Send rate for MSP_SET_RAW_RC |
| Transport | crsf | crsf/sport | Transport protocol selection |

## Flight Controller Setup

The flight controller must have **USE_RX_MSP** enabled (INAV CLI: `set msp_override_channels = ...`) so that `MSP_SET_RAW_RC` (command 200) is accepted as an RC input source.

## Platform Notes

| | ETHOS | EdgeTX |
|---|---|---|
| Lua | 5.4 | 5.3 |
| Bitwise | native operators (`&`, `\|`, `~`) | `bit32` library |
| Entry point | `system.registerSystemTool()` | Mix Script `init()`/`run()` |
| Config UI | Integrated (paint/event) | Separate Tool Script |
| Transport init | `crsf.getSensor()` / `sport.getSensor()` | `crossfireTelemetryPush` / `sportTelemetryPush` |
| Channel reading | `system.getSource("CH"..n):value()` | `getValue("ch"..n)` |

## License

MIT
