-- Simple Autoload (rebuild). The one file modDesc.xml names: it loads the others, registers the specialization and
-- the events once, and adds the specialization to every vehicle type that has tension belts.
--
-- Files, in the order they are loaded:
--   scripts\SaConfig.lua                 settings and the log function
--   scripts\SaLoadObject.lua             questions about a pallet or a bale
--   scripts\SaArea.lua                   which trailers qualify
--   scripts\SaStack.lua                  where the next thing goes on the deck (plain Lua, step 4)
--   scripts\SaHold.lua                   holding, letting go, and loading
--   scripts\SaBelts.lua                  tension belts and the fill bar (step 8)
--   scripts\SaSave.lua                   saving the held load with the savegame (step 6)
--   scripts\SaRing.lua                   the loading boxes round a trailer (step 5)
--   scripts\SaPickup.lua                 drive-by pickup, the filter and the round bale keys (step 5)
--   scripts\SaOwner.lua                  one mod per trailer when Universal Autoload is in the game too
--   scripts\SaAdjust.lua                 adjusting the loading area from the cab (step 9)
--   scripts\SaUnload.lua                 unloading to a place beside the trailer (step 7)
--   scripts\SaSupreme.lua                the connection to the Supreme Autoload mod (step 11a)
--   scripts\events\SaActionEvent.lua     a player's key press, to the server
--   scripts\events\SaNoticeEvent.lua     a refusal, to the player who pressed
--   scripts\events\SaHoldEvent.lua       held / let go, from the server to every player
--   scripts\SaSpec.lua                   the specialization (loaded by the game's specialization manager)
--   dev\SaDev.lua                        saReload; left out of the release zip

SimpleAutoload = SimpleAutoload or {}

-- (saReload runs this file again in a running game. What may only happen once - loading the files from the mod
-- folder, the specialization, the mod listener, the type hook - is skipped then; SaDev reloads the files itself.)
local firstLoad = not SimpleAutoload.installed
SimpleAutoload.installed = true

if firstLoad then
    local dir = g_currentModDirectory
    source(Utils.getFilename("scripts/SaConfig.lua", dir))
    source(Utils.getFilename("scripts/SaLoadObject.lua", dir))
    source(Utils.getFilename("scripts/SaArea.lua", dir))
    source(Utils.getFilename("scripts/SaStack.lua", dir))
    source(Utils.getFilename("scripts/SaHold.lua", dir))
    source(Utils.getFilename("scripts/SaBelts.lua", dir))
    source(Utils.getFilename("scripts/SaSave.lua", dir))
    source(Utils.getFilename("scripts/SaRing.lua", dir))
    source(Utils.getFilename("scripts/SaPickup.lua", dir))
    source(Utils.getFilename("scripts/SaOwner.lua", dir))
    source(Utils.getFilename("scripts/SaAdjust.lua", dir))
    source(Utils.getFilename("scripts/SaUnload.lua", dir))
    source(Utils.getFilename("scripts/SaSupreme.lua", dir))
    source(Utils.getFilename("scripts/events/SaActionEvent.lua", dir))
    source(Utils.getFilename("scripts/events/SaNoticeEvent.lua", dir))
    source(Utils.getFilename("scripts/events/SaHoldEvent.lua", dir))
    local devFile = Utils.getFilename("dev/SaDev.lua", dir)
    if fileExists(devFile) then
        source(devFile)
    end
    -- (the game's specialization manager loads SaSpec.lua itself)
    g_specializationManager:addSpecialization("simpleAutoload", "SaSpec",
        Utils.getFilename("scripts/SaSpec.lua", dir), "")
    addModEventListener(SimpleAutoload)
end

-- Once every vehicle type is known: the specialization goes on each type that has the base game's TensionBelts
-- (BUILD_PLAN 3.1 rule 1). Which trailers of those types really get autoload is SaArea.qualifies, per vehicle.
-- (Carried over from the old mod's SA.injectSpecialization.)
function SimpleAutoload.injectSpecialization()
    local specName = SaConfig.MOD_NAME .. ".simpleAutoload"
    local added = 0
    for typeName, vehicleType in pairs(g_vehicleTypeManager.types) do
        if SpecializationUtil.hasSpecialization(TensionBelts, vehicleType.specializations)
            and vehicleType.specializationsByName[specName] == nil then
            g_vehicleTypeManager:addSpecialization(typeName, specName)
            added = added + 1
        end
    end
    SaConfig.log("specialization added to %d vehicle type(s)", added)
end

if firstLoad then
    TypeManager.validateTypes = Utils.appendedFunction(TypeManager.validateTypes, function(typeManager)
        if typeManager.typeName == "vehicle" then
            SimpleAutoload.injectSpecialization()
        end
    end)
end

-- The map is loaded (mod listener).
function SimpleAutoload:loadMap()
    local mod = g_modManager:getModByName(SaConfig.MOD_NAME)
    SaConfig.log("%s loaded", mod ~= nil and tostring(mod.version) or "?")
    -- (step 6: normally done by SaSpec.initSpecialization; this catches a start where the game did not call it)
    if not SaSave.pathsRegistered() and not SaSave.registerPaths() then
        SaConfig.log("savegame paths NOT registered: held loads are not saved this session")
    end
    SaArea.ensureEntries()
    -- (step 7: the fold key cancels an unload only with these on)
    SaConfig.log("fold key wraps (X cancels an unload on a trailer that folds with X) %s",
        SaUnload.wrapsInstalled and "installed" or "NOT installed")
    SimpleAutoload.checkBeltOverrides()
    -- (step 11a: every mod's files are loaded by now, whatever the order)
    SaSupreme.register()
    if SaDev ~= nil then
        SaDev.registerCommands()
    end
end

-- (step 8) The game's registerOverwrittenFunction does nothing, silently, for a name the vehicle type does not have.
-- One line: on how many of this mod's types each of the three belt functions exists (so the overwrite took).
function SimpleAutoload.checkBeltOverrides()
    local specName = SaConfig.MOD_NAME .. ".simpleAutoload"
    local types, counts = 0, { lockTensionBeltObject = 0, setTensionBeltsActive = 0, getFillLevelInformation = 0 }
    for _, vehicleType in pairs(g_vehicleTypeManager ~= nil and g_vehicleTypeManager.types or {}) do
        if vehicleType.specializationsByName ~= nil and vehicleType.specializationsByName[specName] ~= nil then
            types = types + 1
            for name in pairs(counts) do
                if vehicleType.functions ~= nil and vehicleType.functions[name] ~= nil then
                    counts[name] = counts[name] + 1
                end
            end
        end
    end
    local function word(name)
        return types > 0 and counts[name] == types and "yes" or string.format("NO (%d of %d)", counts[name], types)
    end
    SaConfig.log("belt overrides: lock %s, fasten %s, fill bar %s (%d vehicle type(s))", word("lockTensionBeltObject"),
        word("setTensionBeltsActive"), word("getFillLevelInformation"), types)
end

function SimpleAutoload:deleteMap()
    if SaDev ~= nil then
        SaDev.removeCommands()
    end
    SaArea.entriesLoaded = false
    SaArea.ual = nil
end

-- Every frame (mod listener; the game looks draw up on this table each frame, BaseMission:draw). The unload outlines
-- (step 7: from here, not the trailer's onDraw, which the game raises only for the selected and the front vehicle),
-- and in the dev build the loading area box (saDrawArea).
function SimpleAutoload:draw()
    if SaUnload ~= nil and next(SaUnload.shown) ~= nil then
        SaUnload.drawAll()
    end
    if SaAdjust ~= nil and SaAdjust.current ~= nil then
        SaAdjust.run("drawing the loading area editor", SaAdjust.draw)
    end
    if SaDev ~= nil and SaDev.draw ~= nil then
        SaDev.draw()
    end
end

-- Every frame (mod listener, looked up on this table like draw): the loading area editor while it is open (step 9), and
-- in the dev build saCalibrate, which waits here for the dropped pallet to settle (step 4).
function SimpleAutoload:update(dt)
    if SaAdjust ~= nil and SaAdjust.current ~= nil then
        SaAdjust.run("the loading area editor", SaAdjust.update, dt)
    end
    if SaDev ~= nil and SaDev.update ~= nil then
        SaDev.update(dt)
    end
end
