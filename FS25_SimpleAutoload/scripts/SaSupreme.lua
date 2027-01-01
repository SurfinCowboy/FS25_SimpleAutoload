-- Simple Autoload: the connection to the Supreme Autoload mod (BUILD_PLAN step 11a).
--
-- Supreme Autoload lets a player choose land, a kind of bale and a number, and then hands the bales one at a time to
-- the trailer's own loader. It takes "connectors" from other mods: a table of functions it calls at set moments (the
-- list is at the top of its SupremeAutoload.lua, read 2026-12-24, version 1.0.0.0). This file is that table for the
-- trailers this mod works. Supreme chooses the bales; where each one goes is SaHold.loadNext, as with the pickup.
-- None of Supreme's code is copied, and nothing here runs when it is not in the game.
--
-- On the server and on every player's machine: register, isAvailable, supportsVehicle, getNotReadyReasonKey,
-- evaluateBale (Supreme's window asks them). Server only: beginJob, getLoadState, loadBale, getIsIdle, endJob.

SaSupreme = SaSupreme or {}

-- (the same table is kept over saReload: Supreme holds on to it, and gets the new functions that way)
SaSupreme.connector = SaSupreme.connector or {}
local connector = SaSupreme.connector
connector.id = "simpleAutoload"
connector.title = "Simple Autoload"
connector.priority = 40

-- The texts Supreme may show for this mod. Each mod sees only its own texts and the game's, so these are put with the
-- game's, where Supreme finds them under "<this mod's name>.<key>" (I18N setGlobalText).
SaSupreme.TEXTS = { "sa_noticeNotAvailable", "sa_noticeUnloading", "sa_noticeBeltsOn", "sa_supremePickupOn",
    "sa_supremeAdjusting", "sa_supremeFilter", "sa_supremeOtherTrailer", "sa_supremeOnDeck", "sa_supremeNotUpright" }

local function textKey(key)
    return SaConfig.MOD_NAME .. "." .. key
end

-- Supreme's names, or nil when it is not in the game. Each mod's globals are kept in a table under the mod's name.
function SaSupreme.env()
    local env = _G[SaConfig.SUPREME_MOD]
    if type(env) ~= "table" or type(env.SupremeAutoload) ~= "table" or type(env.BabLoadManager) ~= "table" then
        return nil
    end
    return env
end

-- Once per map (SimpleAutoload:loadMap), when every mod's files are loaded. Returns true when Supreme has the connector.
function SaSupreme.register()
    local env = SaSupreme.env()
    if env == nil then
        return false
    end
    local supreme, manager = env.SupremeAutoload, env.BabLoadManager
    for _, name in ipairs({ "STATE_READY", "STATE_WAIT", "STATE_ABORT", "LOAD_DONE", "LOAD_SKIPPED", "LOAD_FULL", "LOAD_ABORT" }) do
        if manager[name] == nil then
            SaConfig.log("Supreme Autoload: not connected, this version of it has no %s", name)
            return false
        end
    end
    if type(supreme.registerConnector) ~= "function" then
        SaConfig.log("Supreme Autoload: not connected, this version of it takes no connectors")
        return false
    end
    SaSupreme.manager = manager
    for _, key in ipairs(SaSupreme.TEXTS) do
        g_i18n:setGlobalText(key, g_i18n:getText(key))
    end
    local known = type(supreme.connectorsById) == "table" and supreme.connectorsById[connector.id] or nil
    if known ~= connector and supreme.registerConnector(connector) ~= true then
        SaConfig.log("Supreme Autoload: not connected, it refused the connector")
        return false
    end
    SaConfig.log("Supreme Autoload: connected")
    return true
end

-- Why this trailer can not be loaded by Supreme now (a text key of this mod), or nil when it can.
function SaSupreme.blockedBy(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not spec.available or not spec.area then
        return "sa_noticeNotAvailable"
    end
    if SaUnload.isShown(vehicle) then
        return "sa_noticeUnloading"
    end
    if SaBelts.anyFastened(vehicle) then
        return "sa_noticeBeltsOn"
    end
    -- (the pickup would take bales the player did not choose)
    if spec.pickup then
        return "sa_supremePickupOn"
    end
    -- (only known on the machine of the player adjusting it, which is the one asking)
    if SaAdjust.isOn(vehicle) then
        return "sa_supremeAdjusting"
    end
    return nil
end

local function passesFilter(vehicle, bale)
    local filter = SaSpec.get(vehicle).filter
    return not filter or SaLoadObject.fillTypeOf(bale) == filter
end

-- Whether Universal Autoload has this bale on another trailer. UAL leaves its load loose, so to the game (and to
-- Supreme, which can not see UAL's list) it is a free bale like any other. Server: UAL keeps the list there.
function SaSupreme.isOnUalTrailer(bale, target)
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, vehicle in pairs(system ~= nil and system.vehicles or {}) do
        local ual = vehicle ~= target and rawget(vehicle, "spec_universalAutoload") or nil
        if type(ual) == "table" and type(ual.loadedObjects) == "table" and ual.loadedObjects[bale] ~= nil then
            return true
        end
    end
    return false
end

-- ---------------------------------------------------------------------------------------------------------
-- What Supreme calls

function connector:isAvailable()
    return true
end

-- (a trailer UAL works at the moment is not ours: the player switches it with Ctrl+U first)
function connector:supportsVehicle(vehicle)
    return SaSpec.isAvailable(vehicle)
end

function connector:getNotReadyReasonKey(vehicle)
    local key = SaSupreme.blockedBy(vehicle)
    return key ~= nil and textKey(key) or nil
end

-- Whether this kind of bale can go on the trailer. How many fit is not known before trying (no capacity given, which
-- Supreme allows: it then loads until the trailer is full).
function connector:evaluateBale(vehicle, bale)
    if SaSpec.get(vehicle) == nil or not SaLoadObject.isLoadable(bale) then
        return { supported = false, reasonKey = "bab_reasonNotSupported" }
    end
    if not passesFilter(vehicle, bale) then
        return { supported = false, reasonKey = textKey("sa_supremeFilter") }
    end
    return { supported = true }
end

function connector:beginJob(job)
    local key = SaSupreme.blockedBy(job.vehicle)
    if key ~= nil then
        SaConfig.log("%s: Supreme Autoload asked for %d bale(s), refused (%s)", tostring(job.vehicle:getName()),
            job.requested or 0, key)
        return false, textKey(key)
    end
    SaConfig.log("%s: Supreme Autoload asked for %d bale(s)", tostring(job.vehicle:getName()), job.requested or 0)
    return true
end

-- Before each bale: stop when something changed on the trailer, and keep the pickup's pace (one every LOAD_INTERVAL).
function connector:getLoadState(job)
    local manager = SaSupreme.manager
    local key = SaSupreme.blockedBy(job.vehicle)
    if key ~= nil then
        return manager.STATE_ABORT, textKey(key)
    end
    -- (a load from the savegame not held again yet: its places are not known)
    local pending = SaSpec.get(job.vehicle).pendingHeld
    if type(pending) == "table" and #pending > 0 then
        return manager.STATE_WAIT
    end
    if job.saNextTime ~= nil and g_time < job.saNextTime then
        return manager.STATE_WAIT
    end
    return manager.STATE_READY
end

-- One bale. "Skipped" is about this bale only (Supreme goes on with the next), "full" and "abort" end the job.
function connector:loadBale(job, bale)
    local manager = SaSupreme.manager
    local vehicle = job.vehicle
    local spec = SaSpec.get(vehicle)
    local name = tostring(vehicle:getName())
    if not SaHold.isUpright(vehicle) then
        return manager.LOAD_ABORT, textKey("sa_supremeNotUpright")
    end
    local free, why = SaLoadObject.isFreeFor(bale, vehicle)
    if not free then
        SaConfig.log("%s: Supreme Autoload: a bale is not free (%s), skipped", name, tostring(why))
        return manager.LOAD_SKIPPED
    end
    if not passesFilter(vehicle, bale) then
        return manager.LOAD_SKIPPED, textKey("sa_supremeFilter")
    end
    if SaSupreme.isOnUalTrailer(bale, vehicle) then
        SaConfig.log("%s: Supreme Autoload: a bale lies on a Universal Autoload trailer, skipped", name)
        return manager.LOAD_SKIPPED, textKey("sa_supremeOtherTrailer")
    end
    -- what lies on the deck without being held is kept clear of, as with the pickup
    SaHold.prune(vehicle)
    local foreign = SaPickup.foreignOnDeck(vehicle)
    for _, item in ipairs(foreign) do
        if item.object == bale then
            return manager.LOAD_SKIPPED, textKey("sa_supremeOnDeck")
        end
    end
    spec.foreign = foreign
    SaHold.stackOf(vehicle):setForeign(foreign)

    job.saNextTime = g_time + SaConfig.LOAD_INTERVAL
    local ok, _, reasons = SaHold.loadNext(vehicle, { bale })
    if ok then
        return manager.LOAD_DONE
    end
    SaConfig.log("%s: Supreme Autoload: not loaded (%s)", name, tostring(reasons))
    if SaHold.findSlot(vehicle, bale, false, nil, SaHold.roundOnEndFor(vehicle)) == nil then
        if SaHold.count(vehicle) == 0 and #foreign == 0 then
            return manager.LOAD_FULL, "bab_reasonTooLarge"
        end
        return manager.LOAD_FULL, "bab_reasonFull"
    end
    -- there is room, but it could not be held
    return manager.LOAD_SKIPPED, "bab_reasonError"
end

-- (a bale is in its place the moment it is loaded: nothing to wait for)
function connector:getIsIdle(job)
    return true
end

function connector:endJob(job)
    local spec = job.vehicle ~= nil and not job.vehicle.isDeleted and SaSpec.get(job.vehicle) or nil
    if spec == nil then
        return
    end
    -- (as when the pickup goes off)
    if not spec.pickup then
        spec.foreign = false
    end
    SaConfig.log("%s: Supreme Autoload done: %d of %d bale(s) loaded, %d skipped (%d on the trailer)%s",
        tostring(job.vehicle:getName()), job.loaded or 0, job.requested or 0, job.skipped or 0,
        SaHold.count(job.vehicle), job.reasonKey ~= nil and " - " .. tostring(job.reasonKey) or "")
end
