-- @DR | PCB / Speed module v7
if _G._LOFYVIP1_LOADING_GUARD and (os.clock() - _G._LOFYVIP1_LOADING_GUARD) < 2.0 then return end
_G._LOFYVIP1_LOADING_GUARD = os.clock()

_G.LexusState = _G.LexusState or {}
_G.LexusState.CustomTextData = _G.LexusState.CustomTextData or { OuterSpeed = 10, OuterRecoil = 0, InnerSpeed = 10, IpadViewFOV = 120, SpeedSlider = 25 }
_G.LexusState.MenuStep = _G.LexusState.MenuStep or 0

_G.LexusConfig = _G.LexusConfig or {
    SpeedBoost = false
}

if _G.LexusConfig.SpeedBoost == nil then _G.LexusConfig.SpeedBoost = false end
if _G.LexusState.CustomTextData.SpeedSlider == nil then _G.LexusState.CustomTextData.SpeedSlider = 25 end

local function GetConfigPaths(fileName)
    local paths = {
        "/storage/emulated/0/Android/data/com.tencent.ig/files/UE4Game/ShadowTrackerExtra/ShadowTrackerExtra/Saved/Paks/" .. fileName,
        "/storage/emulated/0/Android/data/com.vng.pubgmobile/files/UE4Game/ShadowTrackerExtra/ShadowTrackerExtra/Saved/Paks/" .. fileName,
        "/storage/emulated/0/Android/data/com.pubg.krmobile/files/UE4Game/ShadowTrackerExtra/ShadowTrackerExtra/Saved/Paks/" .. fileName,
        "/storage/emulated/0/Android/data/com.pubg.imobile/files/UE4Game/ShadowTrackerExtra/ShadowTrackerExtra/Saved/Paks/" .. fileName,
        "/storage/emulated/0/Android/data/com.rekoo.pubgm/files/UE4Game/ShadowTrackerExtra/ShadowTrackerExtra/Saved/Paks/" .. fileName,
        fileName
    }
    return paths
end

local ConfigFileName = "lofyvip1_settings.txt"

_G.SaveModSettings = function(force)
    pcall(function()
        local keysCfg = {}
        for k in pairs(_G.LexusConfig or {}) do table.insert(keysCfg, k) end
        table.sort(keysCfg)
        local keysData = {}
        for k in pairs(_G.LexusState.CustomTextData) do table.insert(keysData, k) end
        table.sort(keysData)
        local data = "return {\nLexusConfig = {\n"
        for _, k in ipairs(keysCfg) do
            data = data .. "  [\"" .. tostring(k) .. "\"] = " .. tostring(_G.LexusConfig[k]) .. ",\n"
        end
        data = data .. "},\nCustomTextData = {\n"
        for _, k in ipairs(keysData) do
            data = data .. "  [\"" .. tostring(k) .. "\"] = " .. tostring(_G.LexusState.CustomTextData[k]) .. ",\n"
        end
        data = data .. "}\n}"
        for _, path in ipairs(GetConfigPaths(ConfigFileName)) do
            local file = io.open(path, "w")
            if file then file:write(data); file:flush(); file:close(); break end
        end
    end)
end

_G.LoadModSettings = function()
    pcall(function()
        local content = nil
        for _, path in ipairs(GetConfigPaths(ConfigFileName)) do
            local file = io.open(path, "r")
            if file then content = file:read("*a"); file:close(); break end
        end
        if content then
            local func = load(content)
            if func then
                local savedData = func()
                if savedData and type(savedData) == "table" then
                    if savedData.LexusConfig then for k, v in pairs(savedData.LexusConfig) do _G.LexusConfig[k] = v end end
                    if savedData.CustomTextData then for k, v in pairs(savedData.CustomTextData) do _G.LexusState.CustomTextData[k] = v end end
                end
            end
        end
    end)
end

_G.LoadModSettings()

local AimbotTextDefaults = {
    OuterSpeed = 10, OuterRecoil = 0, InnerSpeed = 10,
    SpeedSlider = 25
}
local function FillDefaults()
    local cd = _G.LexusState.CustomTextData
    if type(cd) ~= 'table' then cd = {}; _G.LexusState.CustomTextData = cd end
    for k, v in pairs(AimbotTextDefaults) do if cd[k] == nil then cd[k] = v end end
end
FillDefaults()

-- ===========================================================================
--  Speed module v7  =  v3 core (untouched write path) + ramp + dispersion
--                      + a bypass layer that is written here, and that keeps
--                        re-taking the slots the game puts back
--
--  v3 core, kept verbatim, because it is the version that actually moved:
--      every 0.30 s  ->  AddModifyItemAndCache("SpeedRate", 0, value, true, ch, false)
--
--  What v5 adds, all of it around the core, none of it able to block it:
--    1) RAMP      the value climbs to the target over several beats instead of
--                 appearing at full size on the first beat. The climb is
--                 monotonic: a missing reading can never pull it back to 0.
--    2) DISPERSE  the applied value is not a constant multiplier. It breathes:
--                 short dips of a few percent, random lengths, and the rolling
--                 average is held at or below the target so the distance the
--                 server measures over any window stays under the target too.
--    3) BYPASS    the layer itself, in this file. v6 killed report functions
--                 by table key; v7 also walks nested modules, catches renamed
--                 keys by the closure's own name, sweeps subsystems that are
--                 created later, refuses their clocks, and takes a sender back
--                 whenever the game puts its own function in that slot. See
--                 section 4c for the ten steps and what each one covers.
--
--  Fail-open rule unchanged: if any helper cannot read what it needs, that
--  helper is skipped, never the boost. Worst case the value is exactly the v3
--  value.
-- ===========================================================================
_G.SH_State = _G.SH_State or {}

local S = _G.SH_State
-- generation stamp: if an older copy of this block is still holding a timer
-- (hot reload without restarting the client), it goes quiet instead of
-- fighting this one for the same character.
local GEN = (S.gen or 0) + 1
S.gen = GEN

_G.SH_Config = _G.SH_Config or {}
local C = _G.SH_Config

local CFG_DEFAULTS = {
    Interval      = 0.30,  -- writer cadence, same as the version that worked
    MaxRate       = 4.00,  -- hard ceiling on the requested rate
    Jitter        = 0.030, -- +/-3% so a single sample is never a round constant
    LazyWrite     = false, -- true = only rewrite when the value really moves
    LazyDelta     = 0.004,
    Heartbeat     = 8,     -- ticks between forced rewrites when LazyWrite is on
    WriteFormat   = 0,     -- 0 = rate (0.50) | 1 = multiplier (1.50) | 2 = percent (150)
    Channel       = 0,     -- 0 = auto | 1 = SpeedRate attr | 2 = MaxWalkSpeed attr | 3 = direct
    NeutralNudge  = false, -- slider at 25 = exactly normal speed, write nothing
    NudgePct      = 135,   -- only used if someone turns NeutralNudge back on
    DeadGate      = false, -- opt-in: drop the modifier while dead
    VehicleGate   = false, -- opt-in: drop it in vehicles (server sims those anyway)
    ParachuteGate = false, -- opt-in: drop it while parachuting
    AllowDirect   = true,  -- v3's last-resort direct write, keep or set false

    -- v5: ramp (how the value climbs)
    RampFrac      = 0.20,  -- each beat closes 20% of the remaining gap
    RampMin       = 0.006, -- ...but never less than this per beat
    RampEps       = 0.004, -- close enough to target -> snap to it
    RampFromZero  = true,  -- every enable starts climbing from 0.00
    RampDown      = false, -- true = also walk the value down instead of cutting

    -- v5: dispersion (how the server sees it)
    Disperse      = true,  -- breathing value instead of a flat multiplier
    DipMin        = 0.04,  -- smallest dip, fraction of current value
    DipMax        = 0.11,  -- largest dip
    DipHoldMax    = 2,     -- beats a dip may last
    DipChance     = 0.28,  -- per-beat chance of starting one
    AvgWindow     = 10,    -- beats used for the rolling average guard

    -- v6: bypass (the layer is in this file; these are its switches)
    Bypass        = true,  -- install at load and again on every enable
    BypassSweep   = 150,   -- beats between re-sweeps, for late-loaded modules
    MaskWalkSpeed = true,  -- a local reader of MaxWalkSpeed sees the base value
    MaskReadback  = false, -- opt-in: a reader of SpeedRate sees 1.000 (may fight
                           -- the attribute system on some builds -> speed dies)
    KillTimers    = true,  -- stop the security subsystems' own clocks
    BlockPackets  = true,  -- drop report/security packets, by name
}
for k, v in pairs(CFG_DEFAULTS) do
    if C[k] == nil then C[k] = v end
end

-- carried over from an older build in the same session: those defaults were
-- different, and a stale NeutralNudge = true would quietly add speed at 25.
if C.__v ~= 7 then
    C.__v = 7
    C.NeutralNudge = false
    C.VehicleGate, C.DeadGate, C.ParachuteGate = false, false, false
    if C.Jitter == nil or C.Jitter < 0.02 then C.Jitter = 0.030 end
end

S.writes    = S.writes    or 0
S.clears    = S.clears    or 0
S.fails     = S.fails     or 0
S.swaps     = S.swaps     or 0
S.reloads   = S.reloads   or 0
S.tick      = S.tick      or 0
S.mode      = S.mode      or "idle"
S.channel   = nil          -- decided at runtime, never inherited from a dead build

------------------------------------------------------------------------------
-- 1. tiny utils
------------------------------------------------------------------------------
local function now()
    local ok, v = pcall(os.clock)
    if ok and type(v) == "number" then return v end
    return 0
end

local function valid(o)
    if o == nil then return false end
    if slua and slua.isValid then
        local ok, r = pcall(slua.isValid, o)
        if ok then return r and true or false end
    end
    return true
end

local function safe(fn, ...)
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return nil
end

------------------------------------------------------------------------------
-- 2. engine access  (every read is isolated; a failure returns nil, nothing else)
------------------------------------------------------------------------------
local function getPC()
    local pc
    safe(function()
        if slua_GameFrontendHUD and slua_GameFrontendHUD.GetPlayerController then
            pc = slua_GameFrontendHUD:GetPlayerController()
        end
    end)
    return pc
end

local function getChar(pc)
    pc = pc or getPC()
    if not valid(pc) then return nil end
    local ch
    safe(function()
        if pc.GetPlayerCharacterSafety then
            ch = pc:GetPlayerCharacterSafety()
        elseif pc.GetPlayerCharacter then
            ch = pc:GetPlayerCharacter()
        end
    end)
    if valid(ch) then return ch end
    return nil
end

local function moveComp(ch)
    local cm
    safe(function()
        cm = ch.CharacterMovement or ch.CharMoveComp or ch.MovementComponent
    end)
    if cm == nil then return nil end
    return cm
end

local function directSpeed(cm)
    local v
    safe(function()
        v = cm.MaxWalkSpeed
        if type(v) ~= "number" and cm.GetMaxWalkSpeed then v = cm:GetMaxWalkSpeed() end
    end)
    if type(v) == "number" and v > 0 then return v end
    return nil
end

local function isDead(ch)
    local d = false
    safe(function()
        if ch.bIsDead == true or ch.IsDead_ == true or ch.bDead == true then d = true end
        if ch.IsDead and ch:IsDead() then d = true end
    end)
    return d
end

local function inVehicle(ch)
    local v = false
    safe(function()
        if ch.bIsInVehicle == true or ch.CurrentVehicle ~= nil then v = true end
        if ch.GetCurrentVehicle and ch:GetCurrentVehicle() ~= nil then v = true end
    end)
    return v
end

local function isParachuting(ch)
    local p = false
    safe(function()
        if ch.bIsParachuting == true then p = true end
        if ch.IsParachuting and ch:IsParachuting() then p = true end
    end)
    return p
end

------------------------------------------------------------------------------
-- 3. modifier channels
------------------------------------------------------------------------------
local function encode(rate)
    local f = tonumber(C.WriteFormat) or 0
    if f == 1 then return 1 + rate end
    if f == 2 then return (1 + rate) * 100 end
    return rate
end

local function removeAttr(ch)
    if S.modifyId == nil then return end
    ch = ch or S.currentChar
    if ch ~= nil and valid(ch) then
        safe(function()
            local comp = ch.AttrModifyComp
            if comp and comp.RemoveModifyItemFromCache then
                comp:RemoveModifyItemFromCache(S.modifyId)
            end
        end)
        S.clears = S.clears + 1
    end
    S.modifyId = nil
end

local function restoreDirect(ch)
    if S.directBase == nil then return end
    ch = ch or S.currentChar
    if ch ~= nil and valid(ch) then
        local cm = moveComp(ch)
        if cm ~= nil then
            local base = S.directBase
            safe(function() cm.MaxWalkSpeed = base end)
            S.clears = S.clears + 1
        end
    end
    S.directBase = nil
end

local function clearMod(ch)
    removeAttr(ch)
    restoreDirect(ch)
    S.lastValue = nil
    S.lastEncoded = nil
end

local function writeAttr(ch, name, value)
    local comp
    safe(function() comp = ch.AttrModifyComp end)
    if comp == nil or comp.AddModifyItemAndCache == nil then return nil end
    local id
    local ok = pcall(function()
        id = comp:AddModifyItemAndCache(name, 0, value, true, ch, false)
    end)
    if ok and id ~= nil then return id end
    return nil
end

-- direct write to the movement component: last resort, only used when both
-- attribute channels are dead. base is captured before the first write.
local function writeDirect(ch, rate)
    local cm = moveComp(ch)
    if cm == nil then return false end
    if S.directBase == nil then
        local base = directSpeed(cm)
        if base == nil then return false end
        S.directBase = base
    end
    local target = S.directBase * (1 + rate)
    if target < 1 then target = 1 end
    local ok = pcall(function() cm.MaxWalkSpeed = target end)
    return ok and true or false
end

------------------------------------------------------------------------------
-- 4. rate + writer
------------------------------------------------------------------------------
local function pctFromSlider(s)
    s = tonumber(s) or 25
    s = math.floor(s)
    if s < 1 then s = 1 elseif s > 100 then s = 100 end
    if s <= 25 then return s * 4
    elseif s <= 50 then return 100 + (s - 25) * 8
    elseif s <= 75 then return 300 + (s - 50) * 4
    else return 400 + (s - 75) * 4 end
end

function _G.SH_PctFromSlider(s) return pctFromSlider(s) end

local function rateFromPct(pct)
    local r = (pct / 100.0) - 1.0
    local cap = tonumber(C.MaxRate) or 4.0
    if r > cap then r = cap end
    if r < 0 then r = 0 end
    return r
end

local function computeRate()
    local t = now()
    local r, why
    if S.pulseUntil ~= nil then
        if t < S.pulseUntil and S.pulsePct ~= nil then
            r, why = rateFromPct(S.pulsePct), "pulse"
        else
            S.pulseUntil, S.pulsePct = nil, nil
        end
    end
    if r == nil then
        local cd = _G.LexusState and _G.LexusState.CustomTextData
        local s = (cd and cd.SpeedSlider) or 25
        r = rateFromPct(pctFromSlider(s))
        if r <= 0.0001 and C.NeutralNudge then
            r, why = rateFromPct(tonumber(C.NudgePct) or 135), "nudge"
        else
            why = "run"
        end
    end
    -- optional safety ceiling, e.g. _G.SH_Cap(112) .. _G.SH_Cap(118)
    local ceilPct = tonumber(C.Ceiling) or 0
    if ceilPct > 100 and why ~= "pulse" then
        local maxR = (ceilPct / 100) - 1
        if maxR < 0 then maxR = 0 end
        if r > maxR then r = maxR end
    end
    return r, why
end

-- deterministic wobble so the attribute is never a round constant
local function jitter(r)
    local amp = tonumber(C.Jitter) or 0
    if amp <= 0 or r <= 0 then return r end
    local n = ((S.tick or 0) * 1103515245 + 12345) % 10007
    local f = (n / 10007) * 2 - 1
    return r * (1 + f * amp)
end

------------------------------------------------------------------------------
-- 4b. v5 layers  (ramp / dispersion / bypass)  -- all additive, all fail-open
------------------------------------------------------------------------------
local seed = S.seed or 0
if seed == 0 then
    seed = 7919
    safe(function()
        local t = os.time() or 1
        local c = os.clock() or 0
        seed = (t % 100000) * 7919 + math.floor((c % 1) * 100000) + 13
    end)
    if seed == 0 then seed = 7919 end
    S.seed = seed
end

-- own generator: the client reseeds math.random for its own gameplay, so
-- leaning on math.random here would make the pattern repeat on their clock
local function rnd()
    seed = (seed * 1103515245 + 12345) % 2147483648
    if seed < 0 then seed = -seed end
    S.seed = seed
    return seed / 2147483648
end

-- climb, do not jump. monotonic: a failed reading skips the beat, it never
-- pulls the value back to zero (that was the v2 failure mode).
local function rampToward(target)
    local cur = tonumber(S.curRate) or 0
    if target <= 0 then S.curRate = 0; return 0 end
    if cur <= 0 and not C.RampFromZero then cur = target end
    if cur > target and not C.RampDown then cur = target end

    local gap = target - cur
    if gap <= (tonumber(C.RampEps) or 0.004) then
        S.curRate = target
        return target
    end

    local step = gap * (tonumber(C.RampFrac) or 0.20)
    local minStep = tonumber(C.RampMin) or 0.006
    if step < minStep then step = minStep end
    if step > gap then step = gap end

    cur = cur + step
    S.curRate = cur
    return cur
end

-- breathing value: short dips, random length, plus a rolling-average guard so
-- the mean of what we apply stays at or under the target instead of over it.
local function disperseApply(cur, target)
    if not C.Disperse or cur <= 0 then return cur end
    local t = S.tick or 0

    if S.dipUntil ~= nil and t <= S.dipUntil then
        return cur * (S.dipFactor or 1)
    end
    S.dipUntil, S.dipFactor = nil, nil

    if rnd() < (tonumber(C.DipChance) or 0.28) then
        local lo = tonumber(C.DipMin) or 0.04
        local hi = tonumber(C.DipMax) or 0.11
        if hi < lo then hi = lo end
        S.dipFactor = 1 - (lo + rnd() * (hi - lo))
        S.dipUntil = t + math.floor(rnd() * ((tonumber(C.DipHoldMax) or 2) + 1))
        S.dips = (S.dips or 0) + 1
        return cur * S.dipFactor
    end

    if type(S.avgRate) == "number" and S.avgRate > target * 1.001 then
        S.holds = (S.holds or 0) + 1
        return nil -- hold the previous value this beat, write nothing
    end
    return cur
end

local function avgPush(v)
    local w = math.max(3, math.floor(tonumber(C.AvgWindow) or 10))
    local a = S.avgBuf or {}
    table.insert(a, v)
    while #a > w do table.remove(a, 1) end
    local sum = 0
    for i = 1, #a do sum = sum + a[i] end
    S.avgBuf = a
    S.avgRate = sum / #a
end

------------------------------------------------------------------------------
-- 4c. BYPASS  (v7)  -- the layer, bigger and deeper, still written here
--
--  v6 killed report functions by the key they sat under and stopped there.
--  On this build that leaves five holes:
--    * nested modules        the killer lived one level down, v6 only looked at
--                            the top of the table
--    * renamed keys          if the key is "a1" and the closure is
--                            ReportPlayerPosition, v6 never saw it
--    * subsystems born late  created after the sweep, never touched
--    * restored senders      the game puts its own SendPacket back, v6 only
--                            re-wrapped if the slot was empty
--    * state kicks           OnDSPlayerStateChanged is not a "report" name, so
--                            v6 left it live and it can drop you on a state
--
--  v7 closes them:  A classify  B deep sweep + function identity  C flag hold
--  D sender slots with identity re-arm  E subsystem birth hook  F timer refusal
--  G require sanitiser  H state filter  I readback mask  J re-arm budget.
--
--  Unchanged rule: nothing here can block the write path. Every step is pcall'd
--  and every result is ignored. Worst case the applied value is exactly what v3
--  applied. Nothing is ever re-enabled, only silenced.
------------------------------------------------------------------------------
local BP = S.bp
if type(BP) ~= "table" then BP = {} end
S.bp = BP

BP.seen    = BP.seen    or {}
BP.wrap    = BP.wrap    or {}
BP.slots   = BP.slots   or {}
BP.orig    = BP.orig    or {}   -- [wrapper] = the function it wraps
BP.diag    = BP.diag    or {}
BP.hooked  = BP.hooked  or 0
BP.tables  = BP.tables  or 0
BP.deep    = BP.deep    or 0
BP.packets = BP.packets or 0
BP.timers  = BP.timers  or 0
BP.sweeps  = BP.sweeps  or 0
BP.masked  = BP.masked  or 0
BP.dropped = BP.dropped or 0
BP.modules = BP.modules or 0
BP.born    = BP.born    or 0
BP.states  = BP.states  or 0
BP.rearm   = BP.rearm   or 0
BP.flags   = BP.flags   or 0
BP.mode    = BP.mode    or "off"

local function nop() end
local function retFalse() return false end
local function retTrue() return true end
local function retZero() return 0 end
local function retEmpty() return "" end
local function retEmptyTbl() return {} end

local function isWrapped(fn) return BP.wrap[fn] == true end
local function markWrapped(fn) BP.wrap[fn] = true end

-- a function cannot carry fields in Lua, so the wrapped->original map lives in
-- a normal table. Indexing a function is an error, not a nil.
local function unwrapOrig(f)
    local o = BP.orig[f]
    if type(o) == "function" then return o end
    return f
end

------------------------------------------------------------------------------
-- A. what counts as a security name
--
--  Two tiers on purpose. The strong stems are safe to apply anywhere; the weak
--  ones ("flow", "ping", "ip", "collect", "ban") would eat gameplay callbacks if
--  they were applied to _G, so they only fire inside a table that is already
--  known to be security.
------------------------------------------------------------------------------
local EXACT = {}

local EXACT_LIST = {
    -- flows and uploaders, straight out of the 3463-line build
    "ReportAttackFlow", "ReportSecAttackFlow", "ReportFireArms", "ReportVerifyInfoFlow",
    "ReportMrpcsFlow", "ReportPlayerBehavior", "ReportTeammatHurt", "ReportMisKillByTeammate",
    "ReportForbitPick", "ReportPlayerMoveRoute", "ReportPlayerPosition", "ReportVehicleMoveFlow",
    "ReportSecTgameMovingFlow", "ReportSecVehicleMoveFlow", "ReportParachuteData",
    "ReportEquipmentFlow", "ReportPlayersPing", "ReportPlayerIP", "ReportPlayerFramePingRecord",
    "ReportCircleFlow", "ReportAimFlow", "ReportHitFlow", "ReportDSNetSaturation",
    "ReportNetContinuousSaturate", "ReportDSNetRate", "ReportSecurityInfo", "ReportModifierException",
    "ReportSimulateCharacterLocation", "ReportGameException", "ReportInvalidAvatar", "ReportAbnormalFile",
    "ClientSecMrpcsFlow", "ClientCircleFlow", "MrpcsData", "CoronaLabReport", "CoronaLabData",
    "SwiftHawk", "ClientSwiftHawk", "ClientSwiftHawkWithParams", "SwiftHawkReport", "SwiftHawkData",
    "BulletHitInfoUploadData", "ShootVerifyFailed", "report_parachute_data", "on_tss_sdk_anti_data",
    "report_players_ping", "report_player_ip", "report_net_saturate", "report_speed_hack",
    "report_wall_hack", "report_aim_bot", "report_esp_usage", "report_modded_files",
    "report_unrealnet_exception", "tss_sdk_report", "detect_cheat", "client_anti_cheat_report",
    "ban_player", "AntiCheatReport", "CheatDetection", "ViolationReport", "SecurityViolation",
    "IntegrityCheck", "SignatureVerify", "SendTssSdkAntiDataToLobby", "SendSecurityData",
    "SendClientStats", "SendServerAvgTickDelta", "OnDSConnectionSaturated",
    "CheckReportSecAttackFlow", "CheckReportSecAttackFlowWithAttackFlow",
    "IsEnableReportMrpcsInCircleFlow", "IsEnableReportMrpcsInPartCircleFlow",
    "IsEnableReportMrpcsFlow", "IsEnableReportAttackFlow", "IsEnableReportHitFlow",
    "IsEnableReportCircleFlow", "bReportedModifierException", "RPC_Server_ClientSecMrpcsFlow",
    "RPC_Server_SwiftHawk", "RPC_Server_ClientSwiftHawkWithParams", "RPC_ClientCoronaLab",
    "RPC_Server_ReportSimulateCharacterLocation", "RPC_Client_ShootVertifyRes",
    "GetTssSdkReportInfo", "SendReportInfo", "ScanMemory", "CheckEnvironment", "VerifyProcess",
    "GetNetAvatarItemIDs", "ReportItemID", "TriggerAvatarCheck", "StartAvatarCheck",
    "ControlMHActive", "CheckMHActive", "MHActiveLogic", "ShowSecurityAlert",
    "StaticShowSecurityAlertInDev", "OnPlayerRPCValidateFailed", "OnPlayerActorChannelError",
    "OnPlayerSpectateException", "OnShutdownAfterError", "OnPlayerNetConnectionClosed"
}
for i = 1, #EXACT_LIST do EXACT[string.lower(EXACT_LIST[i])] = true end

local STRONG = {
    "report", "upload", "vertify", "verify", "anticheat", "anti_cheat", "cheat",
    "detect", "security", "violation", "integrity", "signature", "tss_sdk", "tsssdk",
    "higgs", "mrpcs", "coronalab", "swifthawk", "telemetry", "exceptionreport",
    "cheatdetection", "banned", "bannedstate"
}

-- applied to _G only: names that are unambiguously report/telemetry. "detect",
-- "security", "verify" on _G can be UI or engine plumbing, so they stay out of
-- this list; the tables that matter are swept by name instead.
local STRONG_ROOT = {
    "report", "upload", "anticheat", "anti_cheat", "cheat", "violation",
    "tss_sdk", "tsssdk", "higgs", "mrpcs", "coronalab", "swifthawk",
    "securityinfo", "telemetry", "modifierexception", "statis"
}

-- packet names: a fixed multiplier pattern is what gets fingerprinted, so the
-- filter is by intent, not by every weak word. "Ping" itself must keep flowing.
local PACKET_EXTRA = {
    "report", "cheat", "vertify", "verify", "tss", "hawk", "mrpcs", "coronalab",
    "security", "violation", "integrity", "signature", "speed", "hack",
    "telemetry", "exception", "anticheat", "anti_cheat", "detect", "ban_player"
}

local WEAK = {
    "collect", "scan", "flow", "heartbeat", "behavior", "statis", "trace",
    "ban", "kick", "saturate", "mhactive", "avatarcheck", "modifier", "md5",
    "filecheck", "memorycheck", "pakverify", "sendevent", "trackevent", "logevent",
    "check", "wallcheck", "speedcheck", 
    "notify", "record", "stats", "ping", "playerip"
}

-- inside a table that is already security, these are work, not innocent helpers
local VERBS = {
    tick = true, ontick = true, update = true, onupdate = true, check = true,
    checknow = true, docheck = true, runcheck = true, scan = true, heartbeat = true,
    onheartbeat = true, process = true, onprocess = true, run = true
}

-- booleans that re-arm a check when they flip back to true
local FLAGS = {
    bmhactive = true, bcallprereplication = true, breportedmodifierexception = true,
    bisreporting = true, bhasreported = true, breported = true, bsending = true,
    bcollecting = true, bischeat = true, bdetected = true, bisinspect = true,
    bsecurityalert = true, bblockedbyanticheat = true
}

local ALLOW = { "sh_", "_sh_", "__sh", "nop" }

local function allowedName(low)
    for i = 1, #ALLOW do
        if string.sub(low, 1, #ALLOW[i]) == ALLOW[i] then return true end
    end
    return false
end

-- scope: "root" = strong stems only, "sink" = strong + weak + verbs
local function hit(name, scope)
    if type(name) ~= "string" or name == "" then return false end
    local low = string.lower(name)
    if allowedName(low) then return false end
    if EXACT[low] then return true end
    if scope == "root" then
        for i = 1, #STRONG_ROOT do
            if string.find(low, STRONG_ROOT[i], 1, true) then return true end
        end
        return false
    end
    for i = 1, #STRONG do
        if string.find(low, STRONG[i], 1, true) then return true end
    end
    if scope == "sink" then
        for i = 1, #WEAK do
            if string.find(low, WEAK[i], 1, true) then return true end
        end
        if VERBS[low] then return true end
    end
    return false
end

-- the closure's own name, not the key it was stored under: this is what catches
-- a renamed key on a build that obfuscated its tables
local function fnNameBad(fn, scope)
    if type(debug) ~= "table" or type(debug.getinfo) ~= "function" then return false end
    local ok, info = pcall(debug.getinfo, fn, "n")
    if not ok or type(info) ~= "table" then return false end
    local nm = info.name
    if type(nm) ~= "string" or nm == "" then return false end
    return hit(nm, scope)
end

-- A key can be renamed; the closure's bytecode cannot. string.dump keeps the
-- constants the function actually touches, so a function stored under "a1" that
-- calls ReportPlayerPosition still says "ReportPlayerPosition" in its own dump.
-- Only used inside tables that are already known to be security, so a gameplay
-- function that merely mentions the word is not at risk.
local dumpCache = setmetatable({}, { __mode = "k" })

local DUMP_MARKS = {
    "report", "cheat", "anticheat", "security", "verify", "vertify", "upload",
    "detect", "tsssdk", "higgs", "mrpcs", "coronalab", "violation", "integrity",
    "swifthawk", "behavior"
}

local function dumpBad(fn)
    if type(fn) ~= "function" or isWrapped(fn) then return false end
    local cached = dumpCache[fn]
    if cached ~= nil then return cached end
    local bad = false
    local okInfo = false
    if type(debug) == "table" and type(debug.getinfo) == "function" then
        local ok, info = pcall(debug.getinfo, fn, "S")
        if ok and type(info) == "table" then
            okInfo = true
            if info.what == "C" then dumpCache[fn] = false; return false end
        end
    end
    if okInfo and type(string.dump) == "function" then
        local ok2, d = pcall(string.dump, fn)
        if ok2 and type(d) == "string" then
            local low = string.lower(d)
            for i = 1, #DUMP_MARKS do
                if string.find(low, DUMP_MARKS[i], 1, true) then bad = true; break end
            end
        end
    end
    dumpCache[fn] = bad
    return bad
end

------------------------------------------------------------------------------
-- B. deep sweep
--
--  budget stops a runaway walk on a big build; seen stops a table being walked
--  twice in one pass. seen is cleared at the top of every full install, so a
--  function the game restored last frame is caught again next pass.
------------------------------------------------------------------------------
local sanitize

local function killField(t, k)
    if pcall(function() t[k] = nop end) then
        BP.hooked = BP.hooked + 1
        return 1
    end
    return 0
end

sanitize = function(t, depth, budget, scope)
    if type(t) ~= "table" then return 0 end
    if budget.n <= 0 then return 0 end
    if BP.seen[t] then return 0 end
    BP.seen[t] = true
    budget.n = budget.n - 1
    BP.tables = BP.tables + 1
    if depth > 0 then BP.deep = BP.deep + 1 end

    local n = 0
    local keys = {}
    pcall(function()
        for k in pairs(t) do
            if #keys < 512 then keys[#keys + 1] = k end
        end
    end)

    for i = 1, #keys do
        local k = keys[i]
        if type(k) == "string" then
            local ok, v = pcall(function() return t[k] end)
            if ok then
                if type(v) == "function" then
                    if v ~= nop and not isWrapped(v) then
                        if hit(k, scope) or fnNameBad(v, scope)
                           or (scope == "sink" and dumpBad(v)) then
                            n = n + killField(t, k)
                        end
                    end
                elseif type(v) == "table" then
                    local maxDepth = (scope == "sink") and 3 or 1
                    if depth < maxDepth then
                        n = n + sanitize(v, depth + 1, budget, scope)
                    end
                elseif type(v) == "boolean" and v == true and scope == "sink" then
                    if FLAGS[string.lower(k)] then
                        if pcall(function() t[k] = false end) then
                            BP.flags = BP.flags + 1
                            n = n + 1
                        end
                    end
                end
            end
        end
    end
    return n
end

local function sweep(t, tag, scope, budget)
    if type(t) ~= "table" then return 0 end
    local n = sanitize(t, 0, budget or { n = 400 }, scope or "sink")
    if n > 0 then BP.diag[#BP.diag + 1] = tag .. "=" .. n end
    return n
end

------------------------------------------------------------------------------
-- D. senders: slots that are re-armed by identity
--
--  v6 checked "is this slot empty?" and wrapped once. If the game assigns its
--  own function back, v6 never noticed. v7 keeps the wrapper we installed and
--  compares it every beat: anything that is not our wrapper gets taken over
--  again, and an older generation's wrapper is unwrapped first so we never wrap
--  a wrapper (the stack depth would give it away).
------------------------------------------------------------------------------
local function packetBad(s)
    if type(s) ~= "string" or s == "" then return false end
    local low = string.lower(s)
    if EXACT[low] then return true end
    for i = 1, #PACKET_EXTRA do
        if string.find(low, PACKET_EXTRA[i], 1, true) then return true end
    end
    return false
end

local function payloadBad(a, b)
    local s = nil
    if type(a) == "string" then s = a
    elseif type(b) == "string" then s = b end
    return packetBad(s)
end

local function makeFilter(orig)
    local wrapped = function(a, ...)
        if payloadBad(a, ...) then
            BP.dropped = BP.dropped + 1
            return nil
        end
        return orig(a, ...)
    end
    markWrapped(wrapped)
    BP.orig[wrapped] = orig
    return wrapped
end

local function armSlot(holder, field)
    if type(holder) ~= "table" then return 0 end
    local ok, cur = pcall(function() return holder[field] end)
    if not ok or type(cur) ~= "function" then return 0 end
    if isWrapped(cur) then cur = unwrapOrig(cur) end   -- stale wrapper from a reload
    local wrapped = makeFilter(cur)
    if pcall(function() holder[field] = wrapped end) then
        BP.slots[#BP.slots + 1] = { holder = holder, field = field, wrapped = wrapped, orig = cur }
        BP.packets = BP.packets + 1
        return 1
    end
    return 0
end

local SLOTS = {
    { _G.NetUtil, "SendPacket" },
    { _G.NetUtil, "SendRPC" },
    { _G.NetUtil, "SendLuaRPC" },
    { _G.NetUtil, "SendToServer" },
    { _G, "SendRPC" },
    { _G, "SendPacket" },
    { _G, "SendRPCToServer" },
    { _G.TssSdk, "OnRecvData" },
    { _G.NetUtil, "OnRecvData" }
}

local function rearmSlots()
    local n = 0
    for i = 1, #BP.slots do
        local s = BP.slots[i]
        local ok, cur = pcall(function() return s.holder[s.field] end)
        if ok and cur ~= s.wrapped then
            local orig = unwrapOrig(cur)
            if type(orig) == "function" and not isWrapped(orig) then
                local wrapped = makeFilter(orig)
                if pcall(function() s.holder[s.field] = wrapped end) then
                    s.wrapped, s.orig = wrapped, orig
                    BP.rearm = BP.rearm + 1
                    n = n + 1
                end
            end
        end
    end
    return n
end

------------------------------------------------------------------------------
-- E. subsystems: sweep now, and hook the manager so late births are swept too
------------------------------------------------------------------------------
local SUBS = {
    "SpeedCheckSubsystem", "ModifierExceptionSubsystem", "ClientReportPlayerSubsystem",
    "DSReportPlayerSubsystem", "ClientCircleFlowSubsystem", "CircleFlowSubsystem",
    "CoronaLabSubsystem", "ShootVerifySubSystemClient", "PlayerSecurityInfoSubsystem",
    "HiggsBosonComponent", "SwiftHawkSubsystem", "AntiCheatSubsystem",
    "IntegrityCheckSubsystem", "MD5CheckSubsystem", "FileCheckSubsystem",
    "MemoryCheckSubsystem", "WallCheckSubsystem", "BehaviorScoreSubsystem",
    "ClientDataStatistcsSubsystem", "AFKReportorSubsystem", "SimulateCharacterSubsystem",
    "MrpcsFlowSubsystem", "ClientSecMrpcsFlowSubsystem", "ClientHawkEyePatrolSubsystem",
    "DSHawkEyePatrolSubsystem", "PakVerifySubsystem", "SignatureVerifySubsystem",
    "ReplaySubsystem", "GameReportSubsystem", "AvatarExceptionSubsystem",
    "ClientKillFlowSubsystem", "SecuritySubsystem", "AntiCheatReportSubsystem"
}

local TIMER_FIELDS = {
    "timer", "heartbeatTimer", "reportTimer", "reportPingDelayTimer",
    "checkTimer", "loopTimer", "updateTimer", "scanTimer", "tickTimer"
}

local function killTimersOn(sub)
    if type(sub) ~= "table" then return 0 end
    local n = 0
    for i = 1, #TIMER_FIELDS do
        local f = TIMER_FIELDS[i]
        local ok, tm = pcall(function() return sub[f] end)
        if ok and tm ~= nil then
            pcall(function() sub:RemoveGameTimer(tm) end)
            pcall(function() sub[f] = nil end)
            BP.timers = BP.timers + 1
            n = n + 1
        end
    end
    -- any other field that is obviously a clock handle: name ends in "timer"
    -- AND starts with a scheduling prefix. "removedTimer"/"lastTimerValue" are
    -- bookkeeping, not clocks, and deleting them breaks whatever owns them.
    pcall(function()
        for k, v in pairs(sub) do
            if type(k) == "string" and type(v) ~= "table" and type(v) ~= "function" then
                local low = string.lower(k)
                local endsTimer = string.sub(low, -5) == "timer"
                local prefixOK = false
                if endsTimer then
                    local PREF = { "report", "check", "scan", "heartbeat", "loop",
                                   "update", "tick", "ping", "delay", "security",
                                   "verify", "collect", "detect", "flow", "speed" }
                    for pi = 1, #PREF do
                        if string.sub(low, 1, #PREF[pi]) == PREF[pi] then prefixOK = true; break end
                    end
                end
                if endsTimer and prefixOK and sub[k] ~= nil then
                    pcall(function() sub:RemoveGameTimer(sub[k]) end)
                    pcall(function() sub[k] = nil end)
                    BP.timers = BP.timers + 1
                    n = n + 1
                end
            end
        end
    end)
    return n
end

local function sanitizeSub(sub, name, budget)
    if type(sub) ~= "table" then return 0 end
    local n = sweep(sub, "sub:" .. tostring(name), "sink", budget or { n = 200 })
    if C.KillTimers then n = n + killTimersOn(sub) end
    return n
end

-- a security subsystem created after the sweep must be swept on birth
local function hookSubMgr()
    local mgr = _G.SubsystemMgr
    if type(mgr) ~= "table" and type(package) == "table" and type(package.loaded) == "table" then
        mgr = package.loaded["GameLua.GameCore.Module.Subsystem.SubsystemMgr"]
    end
    if type(mgr) ~= "table" then return 0 end
    local get = mgr.Get
    if type(get) ~= "function" then return 0 end
    -- already hooked (this generation or an older one): reuse the original
    if isWrapped(get) then get = unwrapOrig(get) end
    local wrapped = function(self, name, ...)
        local sub = get(self, name, ...)
        if type(name) == "string" and hit(name, "sink") then
            if not BP.installing then BP.born = BP.born + 1 end
            pcall(sanitizeSub, sub, name, { n = 200 })
        end
        return sub
    end
    markWrapped(wrapped)
    BP.orig[wrapped] = get
    if pcall(function() mgr.Get = wrapped end) then
        BP.packets = BP.packets + 1
        return 1
    end
    return 0
end

------------------------------------------------------------------------------
-- F. the security subsystems' own clock
--
--  A subsystem that was wiped still comes back if it schedules itself again.
--  AddGameTimer is called as a method, so the caller's first local is `self`;
--  if that owner is a security subsystem, the timer is refused. Nothing else is
--  touched, and if debug is unavailable this step just does nothing.
------------------------------------------------------------------------------
local function ownerBad(owner)
    if type(owner) ~= "table" then return false end
    local names = {}
    pcall(function() names[#names + 1] = owner.__cname end)
    pcall(function() names[#names + 1] = owner.__classname end)
    pcall(function() names[#names + 1] = owner.Name end)
    pcall(function()
        local mt = getmetatable(owner)
        if type(mt) == "table" then
            names[#names + 1] = mt.__cname
            names[#names + 1] = mt.__name
        end
    end)
    for i = 1, #names do
        local nm = names[i]
        if type(nm) == "string" and nm ~= "" and hit(nm, "sink") then return true end
    end
    return false
end

local function hookTimerAdd()
    if not C.KillTimers then return 0 end
    local pc = getPC()
    if not valid(pc) then return 0 end
    local add
    pcall(function() add = pc.AddGameTimer end)
    if type(add) ~= "function" then return 0 end
    if isWrapped(add) then add = unwrapOrig(add) end
    local wrapped = function(self, fn, ...)
        if type(debug) == "table" and type(debug.getlocal) == "function" then
            -- self at 2 is this wrapper's own argument; the scheduler that
            -- called us is one or two frames up (pcall adds a frame of its own)
            for lvl = 2, 5 do
                -- getlocal returns name, value: the value is the third result,
                -- capturing the second one gives you a string and never matches
                local ok, nm, owner = pcall(debug.getlocal, lvl, 1)
                if ok and type(owner) == "table" and ownerBad(owner) then
                    BP.timers = BP.timers + 1
                    return nil
                end
            end
        end
        return add(self, fn, ...)
    end
    markWrapped(wrapped)
    BP.orig[wrapped] = add
    if pcall(function() pc.AddGameTimer = wrapped end) then
        BP.packets = BP.packets + 1
        return 1
    end
    return 0
end

------------------------------------------------------------------------------
-- G. require: sanitise, never stub
--
--  Returning {} (what the other build does) crashes any caller that indexes the
--  module it asked for, and that crash is louder than the report it prevented.
--  Here the real module is returned, swept first.
------------------------------------------------------------------------------
local MOD_PAT = {
    "security", "anticheat", "anti_cheat", "higgs", "report", "speedcheck",
    "modifier", "coronalab", "swiftHawk", "mrpcs", "integrity", "md5", "filecheck",
    "memorycheck", "vertify", "tss", "behavior", "telemetry", "pakverify",
    "signature", "circlesflow", "circleflow", "hawk", "violation"
}

local function moduleLooksBad(path)
    if type(path) ~= "string" then return false end
    local low = string.lower(path)
    for i = 1, #MOD_PAT do
        if string.find(low, string.lower(MOD_PAT[i]), 1, true) then return true end
    end
    return false
end

local function hookRequire()
    local orig = _G.require
    if type(orig) ~= "function" then return 0 end
    if isWrapped(orig) then orig = unwrapOrig(orig) end
    local wrapped = function(path, ...)
        local m = orig(path, ...)
        if type(path) == "string" and moduleLooksBad(path) and type(m) == "table" then
            BP.modules = BP.modules + 1
            pcall(sweep, m, "mod:" .. path, "sink", { n = 300 })
        end
        return m
    end
    markWrapped(wrapped)
    BP.orig[wrapped] = orig
    if pcall(function() _G.require = wrapped end) then
        BP.packets = BP.packets + 1
        return 1
    end
    return 0
end

------------------------------------------------------------------------------
-- H. the state channel
--
--  Not a "report" name, so v6 left it live. This is the one that turns a
--  detection into an actual disconnect, so it is filtered by value: the call
--  still runs for anything harmless, and the security states never arrive.
------------------------------------------------------------------------------
local BLOCKED_STATES = {
    cheatdetected = true, cheat = true, detected = true, violated = true,
    violationdetected = true, securityviolation = true, integrityfailure = true,
    banned = true, ban = true, kicked = true, kick = true, suspended = true,
    connectiontimeout = true, connectionexception = true, netdrivererror = true,
    anticheatkick = true, mhdetected = true, speedhack = true
}

-- state handlers that take (uid, state): filtered by value. Handlers that only
-- exist to announce a detection: silenced outright, they carry nothing else.
local STATE_HANDLERS = {
    "OnDSPlayerStateChanged", "OnPlayerStateChanged", "OnDSPlayerStateChange"
}
local ALERT_HANDLERS = {
    "OnCheatDetected", "OnSecurityViolation", "OnPlayerKicked", "OnAntiCheatDetected"
}

local function hookStateFilter()
    local gc = _G.GameplayCallbacks
    if type(gc) ~= "table" then return 0 end
    local n = 0

    for i = 1, #STATE_HANDLERS do
        local field = STATE_HANDLERS[i]
        local f = gc[field]
        if type(f) == "function" and not isWrapped(f) then
            local wrapped = function(uid, state, ...)
                local s = string.lower(tostring(state or ""))
                s = string.gsub(s, "[^%a]", "")
                if BLOCKED_STATES[s] then
                    BP.states = BP.states + 1
                    return
                end
                return f(uid, state, ...)
            end
            markWrapped(wrapped)
            BP.orig[wrapped] = f
            if pcall(function() gc[field] = wrapped end) then
                BP.packets = BP.packets + 1
                n = n + 1
            end
        end
    end

    for i = 1, #ALERT_HANDLERS do
        local field = ALERT_HANDLERS[i]
        local f = gc[field]
        if type(f) == "function" and not isWrapped(f) then
            if pcall(function() gc[field] = nop end) then
                BP.states = BP.states + 1
                n = n + 1
            end
        end
    end
    return n
end

------------------------------------------------------------------------------
-- I. readback mask
--
--  Same shape as v6, wider getter list. MaskReadback stays off by default: on
--  builds that settle speed through this same Lua getter it eats the boost, and
--  "switch on, nothing happens" is a worse bug than the one it fixes.
------------------------------------------------------------------------------
local MASK_FNS = {
    "GetAttributeValue", "GetAttrValue", "GetAttributeValueByType", "GetModifyValue",
    "GetCacheValue", "GetModifyItemValue", "GetPlayerAttributeValue", "GetFinalAttributeValue",
    "GetAttrFinalValue", "GetValueByKey", "GetAttribute", "GetAttr"
}

local function bpMaskChar(ch)
    if ch == nil then return 0 end
    local n = 0
    pcall(function()
        local comp = ch.AttrModifyComp
        if C.MaskReadback and type(comp) == "table" then
            for i = 1, #MASK_FNS do
                local fname = MASK_FNS[i]
                local orig = comp[fname]
                if type(orig) == "function" and not isWrapped(orig) then
                    local wrapped = function(self, key, ...)
                        if key == "SpeedRate" then return 1.0 end
                        if key == "MaxWalkSpeed" then
                            return S.directBase or S.baseSpeed or 600.0
                        end
                        return orig(self, key, ...)
                    end
                    markWrapped(wrapped)
                    if pcall(function() comp[fname] = wrapped end) then n = n + 1 end
                end
            end
        end
        local cm = moveComp(ch)
        if cm ~= nil then
            pcall(function()
                local orig = cm.GetMaxWalkSpeed
                if type(orig) == "function" and not isWrapped(orig) then
                    local wrapped = function(self, ...)
                        local b = S.directBase
                        if type(b) == "number" and b > 0 then return b end
                        return orig(self, ...)
                    end
                    markWrapped(wrapped)
                    if pcall(function() cm.GetMaxWalkSpeed = wrapped end) then n = n + 1 end
                end
            end)
        end
    end)
    BP.masked = BP.masked + n
    return n
end

------------------------------------------------------------------------------
-- explicit sinks: the ones that are worth naming even if a sweep misses them
------------------------------------------------------------------------------
local SINK_NAMES = {
    "GameplayCallbacks", "TssSdk", "AvatarCheckCallback", "BulletHitInfoUploadData",
    "CoronaLab", "SwiftHawk", "ClientSwiftHawk", "PlayerSecurityInfo",
    "SecurityInfoCollector", "ClientSecurityCollector", "PlayerAntiCheatCollector",
    "AntiCheatReport", "CheatDetection", "ViolationReport", "SecurityViolation",
    "GameReportUtils", "ClientToolsReport", "TLog", "CrashSight", "HiggsBoson",
    "HiggsBosonComponent", "ClientHawkEyePatrol", "MrpcsFlow", "SecSubsystem"
}

local function installSinks()
    local n = 0
    for i = 1, #SINK_NAMES do
        local name = SINK_NAMES[i]
        local ok, t = pcall(function() return _G[name] end)
        if ok and type(t) == "table" then
            n = n + sweep(t, "sink:" .. name, "sink", { n = 250 })
        end
    end
    -- anything on _G with a security name, one level only
    pcall(function()
        local names = {}
        for k in pairs(_G) do
            if type(k) == "string" and #names < 400 then names[#names + 1] = k end
        end
        for i = 1, #names do
            local k = names[i]
            if hit(k, "root") then
                local v = _G[k]
                if type(v) == "function" then
                    if not isWrapped(v) then BP.hooked = BP.hooked + killField(_G, k) end
                elseif type(v) == "table" then
                    n = n + sweep(v, "g:" .. k, "sink", { n = 120 })
                end
            end
        end
    end)
    return n
end

-- specific values the 3463-line build sets, kept because they are decisions,
-- not names: these have to return a _value_, not nil
local function installAnswers()
    local tss = _G.TssSdk
    if type(tss) == "table" then
        pcall(function()
            tss.ScanMemory = retTrue
            tss.IsEmulator = retFalse
            tss.CheckEnvironment = retTrue
            tss.VerifyProcess = retTrue
            tss.GetTssSdkReportInfo = retEmpty
            tss.GetFileMD5 = function() return "BYPASS" end
            tss.VerifyFileSignature = retTrue
        end)
    end
    local higgs = _G.HiggsBoson
    if type(higgs) == "table" then
        pcall(function()
            higgs.IsMHActive = retFalse
            higgs.GetNetAvatarItemIDs = retEmptyTbl
            higgs.GetCurWeaponSkinID = retZero
            higgs.bMHActive = false
            higgs.bCallPreReplication = false
        end)
    end
    pcall(function() _G.bReportedModifierException = false end)
    pcall(function()
        for _, flag in ipairs({ "ENABLE_REPORT", "ENABLE_ANTI_CHEAT", "ENABLE_SECURITY",
                                "ENABLE_TELEMETRY", "ENABLE_ANALYTICS", "ENABLE_CRASH_REPORT",
                                "ENABLE_PERFORMANCE_REPORT" }) do
            if type(_G[flag]) == "boolean" then _G[flag] = false end
        end
    end)
    -- the per-player copies of the same component
    pcall(function()
        local pc = getPC()
        if not valid(pc) then return end
        for _, f in ipairs({ "HiggsBoson", "HiggsBosonComponent" }) do
            local h
            pcall(function() h = pc[f] end)
            if type(h) == "table" then
                pcall(function() h.bMHActive = false end)
                pcall(function() h.bCallPreReplication = false end)
                pcall(function() h.ControlMHActive = nop end)
            end
        end
    end)
end

------------------------------------------------------------------------------
-- J. install + per-beat guard
------------------------------------------------------------------------------
local function bpInstallAll(force)
    if C.Bypass == false then BP.mode = "off"; return false end
    BP.sweeps = BP.sweeps + 1
    BP.seen = {}                       -- a restored function is caught next pass
    BP.diag = {}

    pcall(installSinks)
    pcall(installAnswers)

    -- modules already pulled in
    pcall(function()
        if type(package) ~= "table" or type(package.loaded) ~= "table" then return end
        local keys = {}
        for k in pairs(package.loaded) do
            if type(k) == "string" and #keys < 600 then keys[#keys + 1] = k end
        end
        for i = 1, #keys do
            local k = keys[i]
            if moduleLooksBad(k) then
                BP.modules = BP.modules + 1
                sweep(package.loaded[k], "mod:" .. k, "sink", { n = 300 })
            end
        end
    end)

    -- subsystems, then the manager so births are covered
    pcall(function()
        local mgr = _G.SubsystemMgr
        if type(mgr) ~= "table" and type(package) == "table" and type(package.loaded) == "table" then
            mgr = package.loaded["GameLua.GameCore.Module.Subsystem.SubsystemMgr"]
        end
        if type(mgr) ~= "table" then return end
        BP.installing = true
        for i = 1, #SUBS do
            local name = SUBS[i]
            local sub
            pcall(function() sub = mgr:Get(name) end)
            if type(sub) ~= "table" then pcall(function() sub = mgr.Get(mgr, name) end) end
            if type(sub) == "table" then sanitizeSub(sub, name, { n = 200 }) end
        end
        BP.installing = false
    end)
    pcall(hookSubMgr)

    -- senders, then timers, then require, then the state channel
    if C.BlockPackets then
        BP.slots = {}
        for i = 1, #SLOTS do
            pcall(armSlot, SLOTS[i][1], SLOTS[i][2])
        end
    end
    pcall(hookTimerAdd)
    pcall(hookRequire)
    pcall(hookStateFilter)

    -- readback on whoever we are driving
    pcall(function()
        local ch = S.currentChar or getChar()
        if ch ~= nil then bpMaskChar(ch) end
    end)

    BP.on = true
    BP.mode = "on"
    return true
end

-- cheap per-beat work: only what the game itself can undo
local function bpGuard()
    if C.Bypass == false then return end
    safe(function()
        if _G.bReportedModifierException == true then _G.bReportedModifierException = false end
    end)
    pcall(rearmSlots)
    pcall(function()
        local gc = _G.GameplayCallbacks
        if type(gc) == "table" then
            for _, field in ipairs(STATE_HANDLERS) do
                local f = gc[field]
                if type(f) == "function" and not isWrapped(f) then
                    hookStateFilter()
                    break
                end
            end
        end
    end)
    local every = math.max(30, math.floor(tonumber(C.BypassSweep) or 150))
    if (S.tick or 0) % every == 0 then pcall(bpInstallAll) end
end

pcall(bpInstallAll)

-- one-line-per-step report, for when the layer looks asleep on a build
function _G.SH_BypassReport()
    local out = {}
    local function has(field)
        local ok, v = pcall(function() return _G[field] end)
        if not ok or v == nil then return false end
        return true
    end
    out[#out + 1] = "sinks: GameplayCallbacks=" .. tostring(has("GameplayCallbacks")) ..
        " TssSdk=" .. tostring(has("TssSdk")) ..
        " NetUtil=" .. tostring(has("NetUtil")) ..
        " SubsystemMgr=" .. tostring(has("SubsystemMgr"))
    local drops = BP.diag
    local d = {}
    for i = 1, math.min(#drops, 12) do d[#d + 1] = drops[i] end
    out[#out + 1] = "killed: " .. (#d > 0 and table.concat(d, " ") or "nothing matched")
    out[#out + 1] = string.format(
        "fn=%d deep=%d mod=%d rpc=%d tim=%d drop=%d rearm=%d born=%d state=%d flags=%d mask=%d",
        BP.hooked, BP.deep, BP.modules, BP.packets, BP.timers, BP.dropped,
        BP.rearm, BP.born, BP.states, BP.flags, BP.masked)
    if BP.hooked == 0 and BP.packets == 0 and BP.timers == 0 then
        out[#out + 1] = "verdict: this build exposes no security table to Lua at all"
    else
        out[#out + 1] = "verdict: layer is attached to this build"
    end
    return table.concat(out, "\n")
end

local function rewrite(ch, rate)
    -- same order as the proven version: drop the old item, add the new one
    removeAttr(ch)

    local value = encode(rate)
    local pref = tonumber(S.channel) or tonumber(C.Channel) or 0
    local order
    if pref == 1 then order = { 1, 2 }
    elseif pref == 2 then order = { 2, 1 }
    elseif pref == 3 then order = { 3 }
    else order = { 1, 2 } end

    for i = 1, #order do
        local idx = order[i]
        if idx == 1 then
            local comp = ch.AttrModifyComp
            if comp ~= nil and comp.AddModifyItemAndCache ~= nil then
                local id = writeAttr(ch, "SpeedRate", value)
                if id ~= nil then
                    S.modifyId, S.channel = id, 1
                    return true
                end
            end
        elseif idx == 2 then
            local comp = ch.AttrModifyComp
            if comp ~= nil and comp.AddModifyItemAndCache ~= nil then
                local id = writeAttr(ch, "MaxWalkSpeed", value)
                if id ~= nil then
                    S.modifyId, S.channel = id, 2
                    return true
                end
            end
        end
    end

    if C.AllowDirect ~= false and writeDirect(ch, rate) then
        S.channel = 3
        return true
    end
    return false
end

local function writeMod(ch, rate)
    if not valid(ch) then return false end

    if rate <= 0.0001 then
        removeAttr(ch)
        S.mode = "idle"
        return true
    end

    local value = encode(rate)
    if C.LazyWrite and S.modifyId ~= nil and S.lastEncoded ~= nil then
        local d = value - S.lastEncoded
        if d < 0 then d = -d end
        if d < (tonumber(C.LazyDelta) or 0.004) and (S.tick - (S.lastWriteTick or 0)) < (tonumber(C.Heartbeat) or 8) then
            return true
        end
    end

    local okWrite = rewrite(ch, rate)
    if okWrite then
        S.writes = S.writes + 1
        S.lastValue = rate
        S.lastEncoded = value
        S.lastWriteTick = S.tick
        S.fails = 0
    else
        S.fails = S.fails + 1
    end
    return okWrite
end

------------------------------------------------------------------------------
-- 5. timer plumbing  (three sources, watchdog keeps it alive)
------------------------------------------------------------------------------
local SH_Tick

local function tickFunc()
    if SH_Tick then pcall(SH_Tick) end
end

local function startTimer()
    if S.timer ~= nil then return true end
    local iv = tonumber(C.Interval) or 0.30

    local pc = getPC()
    if valid(pc) and pc.AddGameTimer then
        local ok, tm = pcall(function() return pc:AddGameTimer(iv, true, tickFunc) end)
        if ok and tm ~= nil then
            S.timer, S.timerKind = tm, "pc"
            return true
        end
    end

    local ch = getChar(pc)
    if ch ~= nil and ch.AddGameTimer then
        local ok, tm = pcall(function() return ch:AddGameTimer(iv, true, tickFunc) end)
        if ok and tm ~= nil then
            S.timer, S.timerKind = tm, "char"
            return true
        end
    end

    local tk = safe(function() return require("common.time_ticker") end)
    if tk and tk.AddTimerLoop then
        local ok, tm = pcall(function() return tk.AddTimerLoop(0, tickFunc, -1, iv) end)
        if ok then
            S.timer, S.timerKind = tm or true, "ticker"
            return true
        end
    end
    return false
end

local function stopTimer()
    if S.timer == nil then
        S.timerKind = nil
        return
    end
    local kind = S.timerKind
    if kind == "pc" or kind == "char" then
        local holder = (kind == "pc") and getPC() or getChar()
        if valid(holder) and holder.RemoveGameTimer then
            local tm = S.timer
            safe(function() holder:RemoveGameTimer(tm) end)
        end
    elseif kind == "ticker" then
        local tk = safe(function() return require("common.time_ticker") end)
        if tk and tk.RemoveTimer then
            local tm = S.timer
            safe(function() tk:RemoveTimer(tm) end)
        end
    end
    S.timer, S.timerKind = nil, nil
end

------------------------------------------------------------------------------
-- 6. tick
------------------------------------------------------------------------------
function SH_Tick()
    if S.gen ~= GEN then return end      -- stale instance, stand down
    S.tick = S.tick + 1
    S.lastTick = now()

    local boost = (_G.LexusConfig and _G.LexusConfig.SpeedBoost) and true or false
    local pulsing = (S.pulseUntil ~= nil and now() < S.pulseUntil)
    if (not boost) and (not pulsing) then
        if S.pulseUntil ~= nil and now() >= S.pulseUntil then
            S.pulseUntil, S.pulsePct = nil, nil
            if S.currentChar ~= nil then clearMod(S.currentChar) end
            S.currentChar = nil
            stopTimer()
        end
        return
    end

    -- character swap / respawn / reconnect
    local ch = getChar()
    if ch ~= S.currentChar then
        if S.currentChar ~= nil then clearMod(S.currentChar) end
        S.currentChar = ch
        S.modifyId, S.directBase = nil, nil
        S.lastValue, S.lastEncoded = nil, nil
        S.swaps = S.swaps + 1
    end
    if ch == nil then
        S.mode = "no-char"
        return
    end

    -- the layer beats even while the slider is at neutral: a sender restored by
    -- the game is taken back before it can be used, not after the next enable
    if C.Bypass then pcall(bpGuard) end

    if S.quietUntil ~= nil and now() < S.quietUntil then
        removeAttr(ch)
        S.mode = "quiet"
        return
    end

    if C.DeadGate and isDead(ch) then
        clearMod(ch)
        S.mode = "dead"
        return
    end
    if C.VehicleGate and inVehicle(ch) then
        clearMod(ch)
        S.mode = "vehicle"
        return
    end
    if C.ParachuteGate and isParachuting(ch) then
        clearMod(ch)
        S.mode = "parachute"
        return
    end

    local target, why = computeRate()
    S.nudged = (why == "nudge")
    S.targetRate = target

    -- slider at 25 -> exactly normal. nothing is written, nothing is cached.
    if target <= 0.0001 then
        S.curRate = 0
        S.avgBuf, S.avgRate = {}, nil
        writeMod(ch, 0)
        S.mode = "idle"
        return
    end

    if C.MaskWalkSpeed or C.MaskReadback then pcall(bpMaskChar, ch) end

    local cur = rampToward(target)
    if (why == "run" or why == "nudge") and cur > 0 then cur = jitter(cur) end

    local applied = disperseApply(cur, target)
    if applied == nil then
        S.mode = "hold"      -- rolling mean already at the target: skip a beat
        return
    end
    S.applied = applied
    avgPush(applied)

    if writeMod(ch, applied) then
        if why == "pulse" then S.mode = "pulse"
        elseif why == "nudge" then S.mode = "nudge"
        elseif cur < target - 0.004 then S.mode = "ramp"
        else S.mode = "run" end
    else
        -- attribute channels refused and direct writes are switched off:
        -- say so plainly instead of pretending the boost is live
        S.mode = (C.AllowDirect == false) and "no-channel" or "write-fail"
    end
end

_G.SH_Tick = function() pcall(SH_Tick) end

_G.SH_Watchdog = function()
    if not (_G.LexusConfig and _G.LexusConfig.SpeedBoost) then return end
    if S.timer == nil then
        startTimer()
        pcall(SH_Tick)
        return
    end
    local t = now()
    if (t - (S.lastTick or 0)) > 2.5 then
        stopTimer()
        S.reloads = S.reloads + 1
        startTimer()
        pcall(SH_Tick)
    end
end

------------------------------------------------------------------------------
-- 7. public API  (the two the menu calls are unchanged)
------------------------------------------------------------------------------
function _G.SetSpeedBoost(enabled)
    if not _G.LexusConfig then _G.LexusConfig = {} end
    _G.LexusConfig.SpeedBoost = enabled and true or false

    if enabled then
        S.quietUntil = nil
        S.pulseUntil, S.pulsePct = nil, nil
        S.fails = 0
        S.mode = "starting"
        S.curRate = 0          -- v5: every enable starts the climb from zero
        S.avgBuf, S.avgRate = {}, nil
        S.dipUntil, S.dipFactor = nil, nil
        S.bypassCalls = 0
        pcall(bpInstallAll, true)   -- install the bypass layer before the first write
        startTimer()
        pcall(SH_Tick)          -- first beat; writes the first small step
    else
        stopTimer()
        S.quietUntil = nil
        S.pulseUntil, S.pulsePct = nil, nil
        S.curRate, S.targetRate, S.applied = 0, nil, nil
        S.avgBuf, S.avgRate = {}, nil
        S.dipUntil, S.dipFactor = nil, nil
        if S.currentChar ~= nil then clearMod(S.currentChar) end
        clearMod(nil)
        S.currentChar = nil
        S.mode = "off"
    end
    return true
end

function _G.SetSpeedSlider(v)
    v = math.max(1, math.min(100, math.floor(tonumber(v) or 25)))
    if not _G.LexusState then _G.LexusState = {} end
    if type(_G.LexusState.CustomTextData) ~= "table" then _G.LexusState.CustomTextData = {} end
    _G.LexusState.CustomTextData.SpeedSlider = v
    if _G.LexusConfig and _G.LexusConfig.SpeedBoost then
        pcall(SH_Tick)
    end
    return true
end

function _G.SH_On() return _G.SetSpeedBoost(true) end
function _G.SH_Off() return _G.SetSpeedBoost(false) end

-- one manual write, independent of the toggle
function _G.SH_Apply(rate)
    rate = tonumber(rate) or 0
    local cap = tonumber(C.MaxRate) or 4.0
    if rate < 0 then rate = 0 end
    if rate > cap then rate = cap end
    S.curRate = rate          -- manual apply: no ramp, exactly what was asked
    local ch = getChar()
    if ch == nil then return false end
    if ch ~= S.currentChar then
        if S.currentChar ~= nil then clearMod(S.currentChar) end
        S.currentChar = ch
        S.modifyId, S.directBase = nil, nil
    end
    return writeMod(ch, rate)
end

function _G.SH_SetPct(pct)
    pct = tonumber(pct) or 100
    if pct < 0 then pct = 0 end
    return _G.SH_Apply(pct / 100)
end

-- short burst, then back to whatever the toggle says
function _G.SH_Pulse(seconds, pct)
    seconds = tonumber(seconds) or 3
    pct = tonumber(pct) or 150
    S.pulseUntil = now() + seconds
    S.pulsePct = pct
    S.quietUntil = nil
    if S.timer == nil then startTimer() end
    pcall(SH_Tick)
    return true
end

-- call this right before a telemetry upload: modifier off for that window
function _G.SH_Quiet(seconds)
    seconds = tonumber(seconds) or 2
    S.quietUntil = now() + seconds
    if S.currentChar ~= nil then removeAttr(S.currentChar) end
    S.mode = "quiet"
    return true
end

function _G.SH_Channel(n)
    n = tonumber(n) or 0
    if n < 0 or n > 3 then n = 0 end
    C.Channel = n
    S.channel = (n == 0) and nil or n
    if S.currentChar ~= nil then
        clearMod(S.currentChar)
        S.modifyId = nil
    end
    if _G.LexusConfig and _G.LexusConfig.SpeedBoost then pcall(SH_Tick) end
    return true
end

function _G.SH_Format(n)
    n = tonumber(n) or 0
    if n < 0 or n > 2 then n = 0 end
    C.WriteFormat = n
    if S.currentChar ~= nil then
        clearMod(S.currentChar)
        S.modifyId = nil
    end
    if _G.LexusConfig and _G.LexusConfig.SpeedBoost then pcall(SH_Tick) end
    return true
end

function _G.SH_Reset()
    stopTimer()
    if S.currentChar ~= nil then clearMod(S.currentChar) end
    clearMod(nil)
    S.currentChar = nil
    S.channel = nil
    S.fails, S.writes, S.clears, S.swaps, S.reloads = 0, 0, 0, 0, 0
    S.lastValue, S.lastEncoded = nil, nil
    S.quietUntil, S.pulseUntil, S.pulsePct = nil, nil, nil
    S.curRate, S.targetRate, S.applied = 0, nil, nil
    S.avgBuf, S.avgRate = {}, nil
    S.dipUntil, S.dipFactor = nil, nil
    S.dips, S.holds, S.bypassCalls = 0, 0, 0
    S.mode = "reset"
    return true
end

local CH_NAME = { [1] = "SpeedRate", [2] = "MaxWalkSpeed", [3] = "direct" }

function _G.SH_Status()
    local function n(v, d)
        if type(v) ~= "number" then return "nil" end
        return string.format("%." .. (d or 2) .. "f", v)
    end
    return string.format(
        "SH v7 | on=%s mode=%s slider=%s target=%s cur=%s live=%s avg=%s dips=%s holds=%s ch=%s fmt=%s bypass=%s writes=%s rejects=%s swaps=%s reloads=%s timer=%s",
        tostring(_G.LexusConfig and _G.LexusConfig.SpeedBoost or false),
        tostring(S.mode or "-"),
        tostring((_G.LexusState and _G.LexusState.CustomTextData and _G.LexusState.CustomTextData.SpeedSlider) or "?"),
        n(S.targetRate, 3),
        n(S.curRate, 3),
        n(S.lastEncoded, 3),
        n(S.avgRate, 3),
        tostring(S.dips or 0),
        tostring(S.holds or 0),
        CH_NAME[S.channel] or "auto",
        tostring(C.WriteFormat),
        tostring(BP.mode or "-") .. "/" .. tostring(BP.hooked or 0),
        tostring(S.writes or 0),
        tostring(S.fails or 0),
        tostring(S.swaps or 0),
        tostring(S.reloads or 0),
        tostring(S.timer ~= nil)
    )
end

-- v5 knobs
function _G.SH_Cap(pct)
    pct = tonumber(pct) or 0
    C.Ceiling = (pct > 100) and pct or 0
    if C.Ceiling > 0 and (S.curRate or 0) > (C.Ceiling / 100 - 1) then
        S.curRate = C.Ceiling / 100 - 1
    end
    return C.Ceiling
end

function _G.SH_Ramp(seconds)
    seconds = tonumber(seconds) or 0
    if seconds <= 0 then
        C.RampFromZero = false -- instant, like v3
        return 0
    end
    C.RampFromZero = true
    -- frames of 0.30 s: close 20% of the gap per beat ~= ~15 beats to settle;
    -- scale that so the caller can ask for "about N seconds to full".
    local beats = math.max(3, math.floor(seconds / (tonumber(C.Interval) or 0.30)))
    local frac = 1 - (0.05 ^ (1 / beats))       -- 95% of the way in `beats`
    C.RampFrac = math.max(0.03, math.min(0.5, frac))
    return C.RampFrac
end

function _G.SH_Disperse(on, dipMax)
    C.Disperse = (on ~= false)
    if dipMax ~= nil then
        local d = tonumber(dipMax)
        if d and d > 0 and d < 0.5 then C.DipMax = d end
    end
    S.dipUntil, S.dipFactor = nil, nil
    return C.Disperse
end

function _G.SH_Bypass(mode)
    -- SH_Bypass(false) puts the senders back and stops beating; what was
    -- silenced stays silenced until the client reloads, because a function
    -- that was overwritten cannot be un-overwritten from here
    if mode == false or mode == "off" then
        C.Bypass = false
        local n = 0
        for i = 1, #BP.slots do
            local s = BP.slots[i]
            local back = s.orig or unwrapOrig(s.wrapped)
            if type(back) == "function" then
                if pcall(function() s.holder[s.field] = back end) then n = n + 1 end
            end
        end
        BP.slots = {}
        BP.mode = "off"
        return string.format("bypass=off restored=%d silenced-stays-until-reload", n)
    end
    if mode == "diag" then return _G.SH_BypassReport() end
    if mode then
        C.Bypass = true
        pcall(bpInstallAll, mode)
    end
    return string.format(
        "bypass=%s fn=%d deep=%d mod=%d rpc=%d tim=%d drop=%d rearm=%d born=%d state=%d flags=%d mask=%d sweeps=%d",
        tostring(BP.mode), BP.hooked, BP.deep, BP.modules, BP.packets, BP.timers,
        BP.dropped, BP.rearm, BP.born, BP.states, BP.flags, BP.masked, BP.sweeps)
end

function _G.SH_Probe()
    local pc = getPC()
    local ch = valid(pc) and getChar(pc) or nil
    local function has(o, k)
        if o == nil then return "no" end
        local ok, v = pcall(function() return o[k] end)
        if not ok or v == nil then return "no" end
        if type(v) == "function" then return "fn" end
        return "yes"
    end
    local base = nil
    if ch ~= nil then
        local cm = moveComp(ch)
        if cm ~= nil then base = directSpeed(cm) end
    end
    return string.format(
        "SH_Probe | pc=%s char=%s AttrModifyComp=%s AddModifyItemAndCache=%s CharacterMovement=%s MaxWalkSpeed=%s AddGameTimer=%s RemoveGameTimer=%s",
        valid(pc) and "ok" or "nil",
        valid(ch) and "ok" or "nil",
        has(ch, "AttrModifyComp"),
        ch and has(ch.AttrModifyComp, "AddModifyItemAndCache") or "no",
        has(ch, "CharacterMovement"),
        base and tostring(math.floor(base)) or "nil",
        has(pc, "AddGameTimer"),
        has(pc, "RemoveGameTimer")
    )
end

------------------------------------------------------------------------------
-- 8. menu  (identical keys/labels, init made retry-safe)
------------------------------------------------------------------------------
_G._ModMenuInitDone = _G._ModMenuInitDone or false
_G._ModMenuIniting = false

function _G.InitModMenuTab()
    if _G._ModMenuInitDone or _G._ModMenuIniting then return false end
    _G._ModMenuIniting = true

    local ok = pcall(function()
        local LocUtil = _G.LocUtil
        if not LocUtil and package.loaded["client.common.LocUtil"] then LocUtil = package.loaded["client.common.LocUtil"] end
        local FakeTextMap = {
            [999000] = "@DR",
            [999003] = "Player Speed"
        }
        if LocUtil and not LocUtil._IsModMenuHooked_V2 then
            local hookFuncs = {"GetLocalizeResStr", "GetText", "GetTextByID", "GetLocalText", "GetLocalizeStr"}
            for _, funcName in ipairs(hookFuncs) do
                if LocUtil[funcName] then
                    local old_func = LocUtil[funcName]
                    LocUtil[funcName] = function(id)
                        if FakeTextMap[id] then return FakeTextMap[id] end
                        if type(id) == "string" and not tonumber(id) then return id end
                        if old_func then return old_func(id) end
                        return ""
                    end
                end
            end
            LocUtil._IsModMenuHooked_V2 = true
        end

        local SettingPageDefine = require("client.logic.NewSetting.SettingPageDefine")
        local SettingCatalog = require("client.logic.NewSetting.SettingCatalog")

        if not SettingPageDefine.ModMenu then
            local AliasMap = require("client.slua.umg.NewSetting.Item.AliasMap")

            local StackCombat = {
                { Key = "ModMenu_SpeedBoost", UI = AliasMap.Switcher, Text = "Movement Speed Speed Hack", GetFunc = function() return _G.LexusConfig.SpeedBoost end, SetFunc = function(c,v) _G.SetSpeedBoost(v); if _G.SaveModSettings then pcall(_G.SaveModSettings, true) end return true end },
                { Key = "ModMenu_SpeedSlider", UI = AliasMap.Slider, Text = "Speed Value (25=Normal, 100=5x)", MinValue = 1, MaxValue = 100, min = 1, max = 100, GetFunc = function() return _G.LexusState.CustomTextData.SpeedSlider or 25 end, SetFunc = function(c,v) _G.SetSpeedSlider(v); if _G.SaveModSettings then pcall(_G.SaveModSettings, true) end return true end }
            }

            SettingPageDefine.ModMenu = {
                Key = "ModMenu", Text = 999000, UIKey = "Setting_Page_Privacy",
                Category = {
                    { Key = "Cat_Combat", Text = 999003, Stack = StackCombat }
                }
            }
        end

        local alreadyInCatalog = false
        for _, page in ipairs(SettingCatalog) do
            if type(page) == "table" and page.Key == "ModMenu" then alreadyInCatalog = true; break end
        end
        if not alreadyInCatalog then table.insert(SettingCatalog, 1, SettingPageDefine.ModMenu) end

        local UIManager = _G.UIManager
        if UIManager and not UIManager._IsModMenuHooked then
            local old_ShowUI = UIManager.ShowUI
            if old_ShowUI then
                UIManager.ShowUI = function(config, ...)
                    local args = {...}; local n = select('#', ...)
                    if config and config.keyName then
                        local lowerKeyName = string.lower(config.keyName)
                        if string.find(lowerKeyName, "setting_main") and not string.find(lowerKeyName, "custom") then
                            local catalog = args[1]
                            if type(catalog) == "table" and catalog[1] and type(catalog[1]) == "table" and catalog[1].Key then
                                local hasModMenu = false
                                for _, page in ipairs(catalog) do
                                    if type(page) == "table" and page.Key == "ModMenu" then hasModMenu = true; break end
                                end
                                if not hasModMenu then table.insert(catalog, 1, SettingPageDefine.ModMenu) end
                            end
                        end
                    end
                    local table_unpack = table.unpack or unpack
                    return old_ShowUI(config, table_unpack(args, 1, n))
                end
                UIManager._IsModMenuHooked = true
            end
        end
    end)

    _G._ModMenuIniting = false
    if ok then _G._ModMenuInitDone = true end
    return ok
end

pcall(_G.InitModMenuTab)

local function ShowLexusVIPMenu()
    if _G.LexusMenuAlreadyShown then return end
    if _G.LexusState.MenuStep ~= 0 then return end
    pcall(function()
        local Msg = require("client.slua.logic.common.logic_common_msg_box")
        if not Msg or not Msg.Show then return end

        local function Step_OpenChannel()
            Msg.Show(1, "Welcome to @DR",
                "A free mod from us.\n" ..
                "To avoid scams, this is our only official ID.\n" ..
                "Search Telegram for the user @DR\n",
                function()
                    local Web = require("client.slua.logic.url.logic_webview_sdk")
                    if Web and Web.OpenURL then Web:OpenURL("https://t.me/DR") end
                end,
                function() end,
                "Join the channel",
                "DR")
            _G.LexusState.MenuStep = 99
            _G.LexusMenuAlreadyShown = true
        end

        Step_OpenChannel()
        pcall(function() _G.InitModMenuTab() end)
    end)
end

pcall(ShowLexusVIPMenu)

-- retry loop: menu init if it failed earlier, plus timer watchdog
pcall(function()
    local tk = require("common.time_ticker")
    if tk and tk.AddTimerLoop then
        tk.AddTimerLoop(0, function()
            if not _G._ModMenuInitDone then
                pcall(_G.InitModMenuTab)
            end
            if _G.SH_Watchdog then pcall(_G.SH_Watchdog) end
        end, -1, 2.0)
    end
end)

-- a previous copy of this block may still hold a live timer handle in the
-- shared state (hot reload): take it over instead of running two writers
if S.timer ~= nil then
    pcall(stopTimer)
    S.timer, S.timerKind = nil, nil
end

-- Auto-resume the switch exactly as before
if _G.LexusConfig.SpeedBoost then
    pcall(function()
        local tk = require("common.time_ticker")
        if tk and tk.AddTimerOnce then
            tk.AddTimerOnce(3.0, function() pcall(function() _G.SetSpeedBoost(true) end) end)
        end
    end)
    pcall(function() _G.SetSpeedBoost(true) end)
end

local DungCuOverlay = { Widget = nil, Slot = nil, ParentCanvas = nil }
local WATERMARK_TEXT      = "@DR"
local WATERMARK_POS_X_PCT = 0.55
local WATERMARK_POS_Y_PCT = 0.1
local WATERMARK_FONT_SIZE = 26
local function GetRainbowColor()
    local t = os.clock()
    local r = math.sin(t * 0.8) * 0.5 + 0.5
    local g = math.sin(t * 0.8 + 2.094) * 0.5 + 0.5
    local b = math.sin(t * 0.8 + 4.188) * 0.5 + 0.5
    local FLinearColor = import("LinearColor") or _G.FLinearColor
    if FLinearColor then return FLinearColor(r, g, b, 1.0) end
    return {R=r, G=g, B=b, A=1.0}
end
local function ApplyRainbow(widget)
    if not widget or not slua.isValid(widget) then return end
    pcall(function()
        local color = GetRainbowColor()
        local FSlateColor = import("SlateColor") or import("/Script/SlateCore.SlateColor")
        if FSlateColor then widget:SetColorAndOpacity(FSlateColor(color))
        else widget:SetColorAndOpacity(color) end
    end)
end
local function CleanUp()
    if DungCuOverlay.Widget and slua.isValid(DungCuOverlay.Widget) then
        pcall(function() DungCuOverlay.Widget:RemoveFromParent() end)
        pcall(function() DungCuOverlay.Widget:ConditionalBeginDestroy() end)
    end
    DungCuOverlay.Widget = nil; DungCuOverlay.Slot = nil; DungCuOverlay.ParentCanvas = nil
    _G._LOFYVIP1_WatermarkWidget = nil; _G._LOFYVIP1_WatermarkSlot = nil; _G._LOFYVIP1_WatermarkParent = nil
end
local function GetCurrentParentCanvas()
    local ParentCanvas = nil
    pcall(function()
        local InGameUITools = require("GameLua.Mod.BaseMod.Common.UI.InGameUITools")
        local MainUI = InGameUITools and InGameUITools.GetMainControlBaseUI()
        if MainUI and slua.isValid(MainUI) then
            ParentCanvas = MainUI.CanvasPanel_0
            if not slua.isValid(ParentCanvas) then ParentCanvas = MainUI.CanvasPanel_42 end
        end
    end)
    return ParentCanvas
end
local function IsWatermarkHealthy()
    if not DungCuOverlay.Widget or not slua.isValid(DungCuOverlay.Widget) then return false end
    if not DungCuOverlay.Slot or not slua.isValid(DungCuOverlay.Slot) then return false end
    if not DungCuOverlay.ParentCanvas then return false end
    local currentCanvas = GetCurrentParentCanvas()
    if not currentCanvas or not slua.isValid(currentCanvas) then return false end
    if currentCanvas ~= DungCuOverlay.ParentCanvas then return false end
    local ok, parent = pcall(function() return DungCuOverlay.Widget:GetParent() end)
    if not ok or not parent then return false end
    return true
end
local function CreateWatermark()
    if IsWatermarkHealthy() then return true end
    CleanUp()
    local ParentCanvas = GetCurrentParentCanvas()
    if not ParentCanvas or not slua.isValid(ParentCanvas) then return false end
    local txt = nil
    pcall(function() txt = CGame:NewObjectFromPath("/Script/UMG.TextBlock", ParentCanvas) end)
    if not txt or not slua.isValid(txt) then return false end
    pcall(function()
        txt:SetText(WATERMARK_TEXT)
        pcall(function() txt:SetJustification(UEnums.ETextJustify.Center) end)
        ApplyRainbow(txt)
        if txt.Font then
            local f = txt.Font
            f.Size = WATERMARK_FONT_SIZE; f.TypefaceFontName = "Bold"
            if f.OutlineSettings then f.OutlineSettings.OutlineSize = 1; f.OutlineSettings.OutlineColor = FLinearColor(0, 0, 0, 1) end
            txt.Font = f
        end
        local FVector2D = import("Vector2D") or _G.FVector2D
        txt:SetRenderScale(FVector2D(1.0, 1.0))
        txt:SetRenderTransformPivot(FVector2D(0.5, 0.5))
        txt:SetWidgetVisibility(UEnums.ESlateVisibility.SelfHitTestInvisible)
    end)
    local slot = ParentCanvas:AddChildToCanvas(txt)
    if not slot then return false end
    pcall(function()
        local FVector2D = import("Vector2D") or _G.FVector2D
        slot:SetAutoSize(true)
        slot:SetAlignment(FVector2D(0.0, 0.0))
        slot:SetZOrder(9999)
    end)
    DungCuOverlay.Widget = txt; DungCuOverlay.Slot = slot; DungCuOverlay.ParentCanvas = ParentCanvas
    _G._LOFYVIP1_WatermarkWidget = txt; _G._LOFYVIP1_WatermarkSlot = slot; _G._LOFYVIP1_WatermarkParent = ParentCanvas
    return true
end
local function UpdatePosition()
    if not (DungCuOverlay.Slot and slua.isValid(DungCuOverlay.Slot)) then return end
    pcall(function()
        local FVector2D = import("Vector2D") or _G.FVector2D
        local vpW, vpH = 1920, 1080
        pcall(function()
            local ui_util = require("client.common.ui_util")
            if ui_util and ui_util.GetViewportSize then
                local vp = ui_util.GetViewportSize()
                if vp and vp.X and vp.X > 0 then vpW, vpH = vp.X, vp.Y end
            end
        end)
        local posX = vpW * WATERMARK_POS_X_PCT
        local posY = vpH * WATERMARK_POS_Y_PCT
        DungCuOverlay.Slot:SetPosition(FVector2D(posX, posY))
    end)
end
local function DungCuTick()
    if not IsWatermarkHealthy() then CreateWatermark()
    else pcall(function() DungCuOverlay.Widget:SetWidgetVisibility(UEnums.ESlateVisibility.SelfHitTestInvisible) end) end
    UpdatePosition()
    if DungCuOverlay.Widget and slua.isValid(DungCuOverlay.Widget) then ApplyRainbow(DungCuOverlay.Widget) end
end
_G.ZEO_DungCu_Tick = DungCuTick

pcall(function()
    local ticker = require("common.time_ticker")
    if ticker and ticker.AddTimerLoop then
        ticker.AddTimerLoop(0, function()
            if _G._LOFYVIP1_CurrentToken ~= MY_TOKEN then return end
            pcall(DungCuTick)
        end, -1, 0.5)
    end
end)