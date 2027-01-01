-- Simple Autoload: saving a trailer's held load with the savegame, and holding it again after loading (BUILD_PLAN
-- step 6).
--
-- Why the trailer saves its own load [read 2026-12-12, gameSource]:
--   A pallet is a vehicle. The game saves it at its world place (Vehicle:saveToXMLFile) and it keeps its unique id,
--   so the trailer only saves the id and where on the load it was held; after loading it finds the pallet again by
--   that id (vehicleSystem:getVehicleByUniqueId), as the base game's AutoLoader does.
--   A bale is an item. The game saves it at its place relative to what it hangs on (Bale:saveToXMLFile uses
--   getTranslation), and a held bale hangs on our level node, so the game's own save would put it in the wrong place.
--   So, as the base AutoLoader and our first version do, a held bale is out of the game's item list
--   (SaLoadObject.setHeldSaving, called by SaHold.hold and SaHold.cleanupSlot) and the trailer saves it whole.
--
-- The rule that keeps a bale from being lost or doubled: a bale is out of the game's item list only while the
-- savegame paths below are registered (so the trailer can write it), and the trailer writes every bale it holds and
-- every entry still waiting from the last load.
--
-- Loading goes in two parts:
--   onPostLoad (SaSave.read): only reads; the entries wait in spec.pendingHeld, the saved area goes into spec.area.
--   onLoadEnd (SaSave.makeEarly, 0.9.0.1): the bales are made again, loose, so a contract finds the ones it owns.
--   the trailer's updates (SaSave.restore): once it is placed and its area is known, each pallet is found and held at
--   its saved place, each bale is held there (made again first if makeEarly did not; or, if a bale with its id already exists, that
--   one is used). What cannot be held within RESTORE_WAIT_MS comes back loose, never lost. Then the pickup goes back on.
--
-- Step 8: the strapped load (what the mod let go to the belts) is saved under .strapped(?): the same fields, the
-- thing's unique id (a pallet's or a bale's: the game saves the thing itself, a bale back in its own item list) and
-- the place it was held at (placeX/Y/Z). Read into spec.pendingStrapped; SaBelts.restoreStrapped remembers it again.

SaSave = SaSave or {}

-- The schema the paths were registered in. The game makes Vehicle.xmlSchemaSavegame new at each game start
-- (Vehicle.init, MPLoadingScreen), so "registered" means registered in the schema there is now.
SaSave.registeredSchema = SaSave.registeredSchema or false
SaSave.loggedSaveKey = SaSave.loggedSaveKey or false

-- What each held entry carries, with its XML type: the type and the way it is held, the level's place on the trailer,
-- the held part's place on the level (what SaHold.hold takes), and its place in the stack (what SaHold.setSlotFacts
-- puts on a slot). The type is saved by name (BUILD_PLAN 5.7 point 3).
SaSave.ENTRY_FIELDS = {
    { "type", "STRING" }, { "how", "INT" }, { "uniqueId", "STRING" },
    { "levelX", "FLOAT" }, { "levelY", "FLOAT" }, { "levelZ", "FLOAT" },
    { "x", "FLOAT" }, { "y", "FLOAT" }, { "z", "FLOAT" }, { "rx", "FLOAT" }, { "ry", "FLOAT" }, { "rz", "FLOAT" },
    { "posX", "FLOAT" }, { "posZ", "FLOAT" }, { "width", "FLOAT" }, { "length", "FLOAT" },
    { "base", "FLOAT" }, { "top", "FLOAT" }, { "solidTop", "FLOAT" }, { "height", "FLOAT" },
    { "kind", "STRING" }, { "rough", "BOOL" }, { "stackLayer", "INT" },
    -- (registered now so a later step needs no restart for it: an entry that is to come back loose where it stood,
    -- e.g. a thing on the unload area at step 7. Nothing writes it yet; read, it means "do not hold again".)
    { "loose", "BOOL" },
    -- (step 8, strapped entries: where the thing was held, in the trailer's frame - the place it is taken back to)
    { "placeX", "FLOAT" }, { "placeY", "FLOAT" }, { "placeZ", "FLOAT" },
}
SaSave.AREA_FIELDS = { "x", "y", "z", "width", "length", "height" }

-- The trailer's own savegame entry, below "vehicles.vehicle(?)" (the game writes each specialization under its name,
-- Vehicle:saveToXMLFile: key .. "." .. specializationName).
function SaSave.specName()
    return tostring(SaConfig.MOD_NAME) .. ".simpleAutoload"
end

function SaSave.keyBase()
    return "vehicles.vehicle(?)." .. SaSave.specName()
end

function SaSave.pathsRegistered()
    return SaSave.registeredSchema ~= false and Vehicle ~= nil and SaSave.registeredSchema == Vehicle.xmlSchemaSavegame
end

-- The paths of one trailer entry, under the given name.
local function registerBase(schema, base)
    schema:register(XMLValueType.BOOL, base .. "#pickup", "Simple Autoload: pickup on")
    schema:register(XMLValueType.STRING, base .. "#filter", "Simple Autoload: pickup filter (fill type name)")
    schema:register(XMLValueType.BOOL, base .. "#roundOnEnd", "Simple Autoload: round bales on end")
    schema:register(XMLValueType.STRING, base .. "#unloadPlace", "Simple Autoload: unload place last used (left, right, rear, deck)")
    schema:register(XMLValueType.BOOL, base .. "#simple", "Simple Autoload: chosen for this trailer over Universal Autoload")
    for _, field in ipairs(SaSave.AREA_FIELDS) do
        schema:register(XMLValueType.FLOAT, base .. ".area#" .. field, "Simple Autoload: loading area the load stands on")
    end
    schema:register(XMLValueType.INT, base .. ".area#source", "Simple Autoload: where the loading area came from")
    local held = base .. ".held(?)"
    for _, field in ipairs(SaSave.ENTRY_FIELDS) do
        schema:register(XMLValueType[field[2]], held .. "#" .. field[1], "Simple Autoload: held pallet or bale")
    end
    Bale.registerSavegameXMLPaths(schema, held .. ".bale")
    -- (step 8: the strapped load)
    local strapped = base .. ".strapped(?)"
    for _, field in ipairs(SaSave.ENTRY_FIELDS) do
        schema:register(XMLValueType[field[2]], strapped .. "#" .. field[1], "Simple Autoload: pallet or bale given to the belts")
    end
end

-- Register the savegame paths in the game's vehicle savegame schema. Called from SaSpec.initSpecialization (the game
-- calls it once per game start, after Vehicle.init made the schema) and, as a fallback, from loadMap. Returns true
-- when the paths are there.
function SaSave.registerPaths()
    if SaSave.pathsRegistered() then
        return true
    end
    if Vehicle == nil or Vehicle.xmlSchemaSavegame == nil or Bale == nil or Bale.registerSavegameXMLPaths == nil
        or XMLValueType == nil then
        return false
    end
    local schema = Vehicle.xmlSchemaSavegame
    local base = SaSave.keyBase()
    registerBase(schema, base)
    -- (the zip's old name: what it saved is read once, never written)
    local oldName = SaConfig.oldName()
    if oldName ~= nil then
        registerBase(schema, "vehicles.vehicle(?)." .. oldName .. ".simpleAutoload")
    end
    SaSave.registeredSchema = schema
    SaConfig.log("savegame paths registered (%s)", base)
    return true
end

-- ---------------------------------------------------------------------------------------------------------
-- Saving

-- A held thing as an entry (the fields of ENTRY_FIELDS), from its slot.
function SaSave.entryOfSlot(object, slot)
    local entry = {
        type = SaLoadObject.TYPE_NAMES[slot.type] or "?",
        how = slot.how,
        levelX = slot.level.x, levelY = slot.level.y, levelZ = slot.level.z,
        x = slot.x, y = slot.y, z = slot.z, rx = slot.rx, ry = slot.ry, rz = slot.rz,
        posX = slot.posX, posZ = slot.posZ, width = slot.width, length = slot.length,
        base = slot.base, top = slot.top, solidTop = slot.solidTop, height = slot.height,
        kind = slot.kind, rough = slot.rough, stackLayer = slot.stackLayer,
    }
    if slot.type ~= SaLoadObject.TYPE_BALE and object.getUniqueId ~= nil then
        entry.uniqueId = object:getUniqueId()
    end
    return entry
end

local function writeFields(xmlFile, key, entry)
    for _, field in ipairs(SaSave.ENTRY_FIELDS) do
        local value = entry[field[1]]
        if value ~= nil then
            xmlFile:setValue(key .. "#" .. field[1], value)
        end
    end
end

-- A held bale: the game's own bale entry, but with its world place (Bale:saveToXMLFile writes its place relative to
-- the level it hangs on), so a bale that must come back loose comes back where it stood.
local function writeHeldBale(xmlFile, key, bale)
    bale:saveToXMLFile(xmlFile, key)
    local x, y, z = getWorldTranslation(bale.nodeId)
    local rx, ry, rz = getWorldRotation(bale.nodeId)
    xmlFile:setValue(key .. "#position", x, y, z)
    xmlFile:setValue(key .. "#rotation", rx, ry, rz)
end

-- A bale entry read from the savegame and not made yet, written back as it was read.
local function writePendingBale(xmlFile, key, entry)
    local attributes = entry.attributes
    Bale.saveBaleAttributesToXMLFile(attributes, xmlFile, key)
    if attributes.uniqueId ~= nil then
        xmlFile:setValue(key .. "#uniqueId", attributes.uniqueId)
    end
    local p, r = entry.position, entry.rotation
    xmlFile:setValue(key .. "#position", p[1], p[2], p[3])
    xmlFile:setValue(key .. "#rotation", r[1], r[2], r[3])
end

-- The game saves the trailer (SaSpec.saveToXMLFile; also when it is reset or changed in the workshop): the choices,
-- every held thing, and every entry still waiting from the last load. Server only.
function SaSave.save(vehicle, xmlFile, key)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or not SaSave.pathsRegistered() then
        return
    end
    if not SaSave.loggedSaveKey then
        SaSave.loggedSaveKey = true
        SaConfig.log("saving held loads under %s", tostring(key))
    end
    -- (anything taken off since the last look - a loader grabbed it - is let go first, so only what is really held is
    -- saved as held)
    SaHold.prune(vehicle)
    local pickup = spec.pickup == true or spec.savedPickup == true
    xmlFile:setValue(key .. "#pickup", pickup)
    if spec.filter then
        local name = g_fillTypeManager:getFillTypeNameByIndex(spec.filter)
        if name ~= nil then
            xmlFile:setValue(key .. "#filter", name)
        end
    end
    xmlFile:setValue(key .. "#roundOnEnd", spec.roundOnEnd == true)
    xmlFile:setValue(key .. "#simple", spec.simpleChosen == true)
    if spec.unloadPlace and SaUnload.PLACE_NAMES[spec.unloadPlace] ~= nil then
        xmlFile:setValue(key .. "#unloadPlace", SaUnload.PLACE_NAMES[spec.unloadPlace])
    end
    local index, pallets, bales, waiting = 0, 0, 0, 0
    for object, slot in pairs(spec.held) do
        if not object.isDeleted and slot.level ~= nil then
            local entry = SaSave.entryOfSlot(object, slot)
            local entryKey = string.format("%s.held(%d)", key, index)
            if slot.type == SaLoadObject.TYPE_BALE then
                writeFields(xmlFile, entryKey, entry)
                writeHeldBale(xmlFile, entryKey .. ".bale", object)
                bales = bales + 1
                if object.getNeedsSaving ~= nil and object:getNeedsSaving() then
                    SaConfig.log("%s: held bale %s is also in the game's own saving - it may load twice",
                        tostring(vehicle:getName()), SaLoadObject.nameOf(object))
                end
                index = index + 1
            elseif entry.uniqueId ~= nil then
                writeFields(xmlFile, entryKey, entry)
                pallets = pallets + 1
                index = index + 1
            else
                SaConfig.log("%s: held %s has no unique id: not saved (it stays where it stands after loading)",
                    tostring(vehicle:getName()), SaLoadObject.nameOf(object))
            end
        end
    end
    for _, entry in ipairs(spec.pendingHeld or {}) do
        local entryKey = string.format("%s.held(%d)", key, index)
        writeFields(xmlFile, entryKey, entry)
        if entry.attributes ~= nil then
            writePendingBale(xmlFile, entryKey .. ".bale", entry)
        end
        waiting = waiting + 1
        index = index + 1
    end
    -- (step 8: what was given to the belts, and entries still waiting from the last load)
    local strappedCount = 0
    for object, place in pairs(type(spec.strapped) == "table" and spec.strapped or {}) do
        local uniqueId = not object.isDeleted and object.getUniqueId ~= nil and object:getUniqueId() or nil
        if uniqueId ~= nil and place.slot ~= nil and place.slot.level ~= nil then
            local entry = SaSave.entryOfSlot(object, place.slot)
            entry.uniqueId = uniqueId
            entry.placeX, entry.placeY, entry.placeZ = place.lx, place.ly, place.lz
            writeFields(xmlFile, string.format("%s.strapped(%d)", key, strappedCount), entry)
            strappedCount = strappedCount + 1
        end
    end
    for _, entry in ipairs(type(spec.pendingStrapped) == "table" and spec.pendingStrapped or {}) do
        writeFields(xmlFile, string.format("%s.strapped(%d)", key, strappedCount), entry)
        strappedCount = strappedCount + 1
    end
    -- (the area the load stands on, so a trailer whose deck is measured gets the same area back, never measured under
    -- its load)
    if (index > 0 or strappedCount > 0) and spec.area then
        for _, field in ipairs(SaSave.AREA_FIELDS) do
            xmlFile:setValue(key .. ".area#" .. field, spec.area[field])
        end
        xmlFile:setValue(key .. ".area#source", spec.area.source or SaArea.SOURCE_DETECTED)
    end
    if index > 0 or pickup or strappedCount > 0 then
        SaConfig.log("%s: saved with the game: %d held (%d pallet(s), %d bale(s)), %d waiting from the last load, %d given to the belts; %s",
            tostring(vehicle:getName()), pallets + bales, pallets, bales, waiting, strappedCount,
            SaSave.describeChoices(spec, pickup))
    end
end

function SaSave.describeChoices(spec, pickup)
    return string.format("pickup %s, filter %s, round bales on %s", pickup and "on" or "off",
        SaLoadObject.fillTypeTitle(spec.filter or nil), spec.roundOnEnd and "end" or "their side")
end

-- ---------------------------------------------------------------------------------------------------------
-- Loading, part 1: read (onPostLoad, server)

local TYPE_BY_NAME = { pallet = 1, bale = 2 }

-- Reads the trailer's entry: the choices at once, the held entries into spec.pendingHeld (nothing is made or held
-- yet), the saved area into spec.area. A trailer loaded with "reset" (Reset vehicle: the old trailer still exists and
-- lets its load go where it stands) holds nothing again: its entries are kept only so a bale nobody has is made
-- loose rather than lost.
function SaSave.read(vehicle, savegame)
    local spec = SaSpec.get(vehicle)
    if spec == nil or savegame == nil or savegame.xmlFile == nil or not vehicle.isServer then
        return
    end
    if not SaSave.pathsRegistered() then
        return
    end
    local xmlFile = savegame.xmlFile
    local key = savegame.key .. "." .. SaSave.specName()
    local name = tostring(vehicle:getName())
    if not xmlFile:hasProperty(key) then
        -- (saved before the zip was renamed)
        local oldName = SaConfig.oldName()
        key = oldName ~= nil and (savegame.key .. "." .. oldName .. ".simpleAutoload") or nil
        if key == nil or not xmlFile:hasProperty(key) then
            return
        end
        SaConfig.log("%s: load and choices read from the old mod name (%s)", name, oldName)
    end
    spec.roundOnEnd = xmlFile:getValue(key .. "#roundOnEnd", spec.roundOnEnd == true)
    spec.simpleChosen = xmlFile:getValue(key .. "#simple", false) == true
    local placeName = xmlFile:getValue(key .. "#unloadPlace")
    for index, known in ipairs(SaUnload.PLACE_NAMES) do
        if known == placeName then
            spec.unloadPlace = index
        end
    end
    local filterName = xmlFile:getValue(key .. "#filter")
    if filterName ~= nil then
        local index = g_fillTypeManager:getFillTypeIndexByName(filterName)
        spec.filter = index or false
        if index == nil then
            SaConfig.log("%s: the saved pickup filter %s is not a fill type in this game: filter is any", name, filterName)
        end
    end
    spec.savedPickup = xmlFile:getValue(key .. "#pickup", false) == true
    local reset = savegame.resetVehicles == true
    local list = {}
    xmlFile:iterate(key .. ".held", function(_, entryKey)
        local entry = {}
        for _, field in ipairs(SaSave.ENTRY_FIELDS) do
            entry[field[1]] = xmlFile:getValue(entryKey .. "#" .. field[1])
        end
        entry.typeNumber = TYPE_BY_NAME[tostring(entry.type)]
        entry.loose = reset or entry.loose == true
        if entry.typeNumber == SaLoadObject.TYPE_BALE and xmlFile:hasProperty(entryKey .. ".bale") then
            local attributes = {}
            Bale.loadBaleAttributesFromXMLFile(attributes, xmlFile, entryKey .. ".bale", false)
            entry.attributes = attributes
            entry.uniqueId = attributes.uniqueId
            entry.position = { xmlFile:getValue(entryKey .. ".bale#position") }
            entry.rotation = { xmlFile:getValue(entryKey .. ".bale#rotation") }
        end
        local complete = entry.typeNumber ~= nil and entry.levelX ~= nil and entry.x ~= nil
        if entry.typeNumber == SaLoadObject.TYPE_BALE then
            complete = complete and entry.attributes ~= nil and entry.attributes.xmlFilename ~= nil
                and entry.position[3] ~= nil and entry.rotation[3] ~= nil
        else
            complete = complete and entry.uniqueId ~= nil
        end
        if complete then
            list[#list + 1] = entry
        else
            SaConfig.log("%s: a saved held entry (%s) is incomplete: skipped", name, entryKey)
        end
    end)
    -- (step 8: the strapped load; reset: the belts let it go where it stands, nothing to remember)
    local strapped = {}
    xmlFile:iterate(key .. ".strapped", function(_, entryKey)
        local entry = {}
        for _, field in ipairs(SaSave.ENTRY_FIELDS) do
            entry[field[1]] = xmlFile:getValue(entryKey .. "#" .. field[1])
        end
        entry.typeNumber = TYPE_BY_NAME[tostring(entry.type)]
        if entry.typeNumber ~= nil and entry.uniqueId ~= nil and entry.levelX ~= nil and entry.x ~= nil
            and entry.placeX ~= nil then
            local slot = { type = entry.typeNumber, how = entry.how or SaHold.HOW_KINEMATIC,
                level = { x = entry.levelX, y = entry.levelY, z = entry.levelZ },
                x = entry.x, y = entry.y, z = entry.z, rx = entry.rx or 0, ry = entry.ry or 0, rz = entry.rz or 0 }
            for _, field in ipairs(SaHold.SLOT_FACTS) do
                slot[field] = entry[field]
            end
            entry.slot = slot
            strapped[#strapped + 1] = entry
        else
            SaConfig.log("%s: a saved strapped entry (%s) is incomplete: skipped", name, entryKey)
        end
    end)
    if #strapped > 0 and not reset then
        spec.pendingStrapped = strapped
        spec.strappedSaved = #strapped
        SaConfig.log("%s: from the savegame: %d item(s) given to the belts, to be found again", name, #strapped)
    end
    if #list > 0 or (#strapped > 0 and not reset) then
        local area = { source = xmlFile:getValue(key .. ".area#source") }
        for _, field in ipairs(SaSave.AREA_FIELDS) do
            area[field] = xmlFile:getValue(key .. ".area#" .. field)
        end
        if area.x ~= nil and area.width ~= nil and area.height ~= nil and not reset then
            area.source = area.source or SaArea.SOURCE_DETECTED
            spec.savedArea = area
            spec.area = area
        end
        if #list > 0 then
            spec.pendingHeld = list
            spec.restoreReset = reset
        end
    end
    if #list > 0 or spec.savedPickup then
        local pallets, bales = 0, 0
        for _, entry in ipairs(list) do
            if entry.typeNumber == SaLoadObject.TYPE_BALE then
                bales = bales + 1
            else
                pallets = pallets + 1
            end
        end
        SaConfig.log("%s: from the savegame: %d pallet(s) and %d bale(s) to hold again%s; %s", name, pallets, bales,
            reset and " (RESET: the load is left loose where it was)" or "", SaSave.describeChoices(spec, spec.savedPickup))
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Loading, part 2: hold again (the trailer's updates, server)

-- The bale of an entry: one that already exists with its unique id (the workshop: the old trailer still has it), or
-- nil. A bale is only ever made again when none exists (ItemSystem:addItem refuses a second item with the same id).
local function existingBale(entry)
    local items = g_currentMission ~= nil and g_currentMission.itemSystem or nil
    if entry.uniqueId == nil or items == nil or items.getItemByUniqueId == nil then
        return nil
    end
    local object = items:getItemByUniqueId(entry.uniqueId)
    if object ~= nil and not object.isDeleted then
        return object
    end
    return nil
end

-- Make a bale of an entry again, loose, at the world place it was saved at (Bale.new, loadFromConfigXML with the saved
-- unique id, applyBaleAttributes, register: the steps of Bale:loadFromXMLFile and of our first version's loadHeldBales).
-- It is in the game's own saving until SaHold.hold takes it out. Returns the bale or nil.
function SaSave.makeBale(vehicle, entry)
    local attributes = entry.attributes
    local p, r = entry.position, entry.rotation
    local bale = Bale.new(vehicle.isServer, vehicle.isClient)
    if not bale:loadFromConfigXML(attributes.xmlFilename, p[1], p[2], p[3], r[1], r[2], r[3], attributes.uniqueId) then
        bale:delete()
        return nil
    end
    bale:applyBaleAttributes(attributes)
    if not bale.isRegistered then
        bale:register()
    end
    entry.made = true
    return bale
end

-- The object of an entry, if there is one now: a pallet by its unique id, a bale that already exists, or a bale made
-- again for it. Returns the object and "found" or "made again", or nil.
function SaSave.objectOf(vehicle, entry)
    if entry.object ~= nil and not entry.object.isDeleted then
        return entry.object, entry.made and "made again" or "found"
    end
    if entry.typeNumber == SaLoadObject.TYPE_BALE then
        local bale = existingBale(entry)
        if bale ~= nil then
            entry.object = bale
            return bale, "found"
        end
        bale = SaSave.makeBale(vehicle, entry)
        if bale == nil then
            return nil
        end
        entry.object = bale
        return bale, "made again"
    end
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    local pallet = system ~= nil and system:getVehicleByUniqueId(entry.uniqueId) or nil
    if pallet ~= nil and not pallet.isDeleted then
        entry.object = pallet
        return pallet, "found"
    end
    return nil
end

-- The bales of the waiting entries, made again as soon as the trailer has loaded (SaSpec:onLoadEnd, server), before the
-- game's first update. A contract (BaleWrapMission, BaleMission) keeps a list of its bales' ids and looks each one up
-- once, in that first update, which runs before the vehicles' updates; a bale it does not find is out of the contract
-- for good. (Found on the server 2026-12-24: 252 bales became 187, the 65 held ones were made too late. The base
-- game's AutoLoader and AutoLoaderBales make theirs while the trailer loads too.) They lie loose where they were saved
-- until SaSave.restore holds them, usually an update or two later. The trailer goes on saving them (they are waiting
-- entries), so a bale made here is kept out of the game's own saving from the start.
function SaSave.makeEarly(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.pendingHeld) ~= "table" then
        return
    end
    local made = 0
    for _, entry in ipairs(spec.pendingHeld) do
        if entry.typeNumber == SaLoadObject.TYPE_BALE and entry.object == nil then
            local bale, how = SaSave.objectOf(vehicle, entry)
            if bale ~= nil and how == "made again" then
                SaLoadObject.setHeldSaving(bale, true)
                made = made + 1
            end
        end
    end
    if made > 0 then
        SaConfig.log("%s: %d held bale(s) made again while loading, so contracts find theirs", tostring(vehicle:getName()),
            made)
    end
end

-- The trailer is deleted while bales made by makeEarly still wait to be held: they stay in the world, so the game
-- saves them again.
function SaSave.onTrailerDelete(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer or type(spec.pendingHeld) ~= "table" then
        return
    end
    for _, entry in ipairs(spec.pendingHeld) do
        if entry.made and entry.object ~= nil and not entry.object.isDeleted then
            SaLoadObject.setHeldSaving(entry.object, false)
        end
    end
end

-- Hold an entry's object at its saved place and put its stacking facts back. Returns true, or false and why.
function SaSave.holdEntry(vehicle, object, entry, how)
    local ok, why = SaHold.hold(vehicle, object, entry.levelX, entry.levelY, entry.levelZ, entry.x, entry.y, entry.z,
        entry.rx or 0, entry.ry or 0, entry.rz or 0)
    if not ok then
        return false, why
    end
    local spec = SaSpec.get(vehicle)
    local slot = spec.held[object]
    SaHold.setSlotFacts(slot, entry)
    spec.stack = false
    if SaConfig.LOAD_LOG then
        if slot.posX ~= nil then
            SaConfig.log("%s: held again %s: layer %d, %.2f m above the floor, x %.2f z %.2f (%.2f x %.2f m), how %s (%s)",
                tostring(vehicle:getName()), tostring(slot.kind), slot.stackLayer or 0, slot.base or 0, slot.posX,
                slot.posZ, slot.width or 0, slot.length or 0, SaHold.HOW_NAMES[slot.how] or "?", how)
        else
            SaConfig.log("%s: held again %s with no place in the stack (from saHoldTest) (%s)",
                tostring(vehicle:getName()), SaLoadObject.nameOf(object), how)
        end
    end
    if SaDev ~= nil and SaDev.watch ~= nil then
        SaDev.watch(vehicle, object)
    end
    return true
end

-- An entry that will not be held again comes back loose, never lost: a pallet stays where the game put it; a bale
-- nobody has is made at its saved world place, in the game's own saving. One log line.
function SaSave.leaveLoose(vehicle, entry, why)
    local name = tostring(vehicle:getName())
    local what = tostring(entry.kind or entry.type)
    if entry.typeNumber == SaLoadObject.TYPE_BALE then
        local bale = entry.object
        if bale == nil or bale.isDeleted then
            bale = existingBale(entry)
        end
        if bale == nil then
            bale = SaSave.makeBale(vehicle, entry)
            if bale == nil then
                SaConfig.log("%s: %s could NOT be made again (%s): its file %s did not load", name, what, why,
                    tostring(entry.attributes.xmlFilename))
                return
            end
            SaConfig.log("%s: %s made again loose where it was saved (%s)", name, what, why)
            return
        end
        SaLoadObject.setHeldSaving(bale, false)
        SaConfig.log("%s: %s left loose where it is (%s)", name, what, why)
        return
    end
    SaConfig.log("%s: %s left where it stands (%s)", name, what, why)
end

-- Every update of a trailer with things waiting (SaSpec:onUpdate, server, before refresh and the pickup): hold what
-- can be held; keep the rest waiting up to RESTORE_WAIT_MS; then let it come back loose. When nothing waits any more,
-- the pickup goes back on if it was. Keeps the trailer awake while anything waits.
function SaSave.restore(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return
    end
    local list = spec.pendingHeld
    if not list then
        SaSave.restorePickup(vehicle)
        return
    end
    if spec.areaPending or not SaSpec.canDetect(vehicle) then
        -- (the trailer is not placed and in physics yet - savegame vehicles all go into physics together when the
        -- last one has loaded - or its area is still being measured: wait, and the 10 s only count from then)
        vehicle:raiseActive()
        return
    end
    local reset = spec.restoreReset == true
    local name = tostring(vehicle:getName())
    spec.timers.restore = (spec.timers.restore or 0) + (dt or 0)
    local giveUp = spec.timers.restore >= SaConfig.RESTORE_WAIT_MS
    local why
    if not spec.available or not spec.area then
        why = string.format("the trailer has no loading area now: %s", tostring(spec.reason))
    elseif spec.savedArea and not SaArea.same(spec.area, spec.savedArea) then
        why = string.format("its loading area changed since the save (was %s)", SaArea.describe(spec.savedArea))
    end
    if not spec.restoreSorted then
        -- (lowest first, so a thing is held after what it stands on)
        table.sort(list, function(a, b)
            return (a.base or 0) < (b.base or 0)
        end)
        spec.restoreSorted = true
        spec.restoreCounts = { held = 0, made = 0, found = 0, loose = 0 }
    end
    local counts = spec.restoreCounts
    local left = {}
    for _, entry in ipairs(list) do
        local done = false
        if why ~= nil or entry.loose then
            SaSave.leaveLoose(vehicle, entry, why or (reset and "the trailer was reset" or "saved as loose"))
            counts.loose = counts.loose + 1
            done = true
        else
            local object, how = SaSave.objectOf(vehicle, entry)
            if object ~= nil then
                local ok, holdWhy = SaSave.holdEntry(vehicle, object, entry, how)
                if ok then
                    counts.held = counts.held + 1
                    if how == "made again" then
                        counts.made = counts.made + 1
                    else
                        counts.found = counts.found + 1
                    end
                    done = true
                elseif entry.made or giveUp then
                    -- (a bale just made that cannot be held is not kept waiting: it lies loose already)
                    SaSave.leaveLoose(vehicle, entry, "could not be held: " .. tostring(holdWhy))
                    counts.loose = counts.loose + 1
                    done = true
                else
                    entry.lastWhy = holdWhy
                end
            elseif giveUp then
                SaSave.leaveLoose(vehicle, entry, string.format("not found after %d s", SaConfig.RESTORE_WAIT_MS / 1000))
                counts.loose = counts.loose + 1
                done = true
            else
                entry.lastWhy = "not found yet"
            end
        end
        if not done then
            left[#left + 1] = entry
        end
    end
    if #left > 0 then
        spec.pendingHeld = left
        vehicle:raiseActive()
        return
    end
    spec.pendingHeld = false
    spec.savedArea = false
    spec.restoreSorted = false
    spec.timers.restore = 0
    SaConfig.log("%s: from the savegame: %d of %d held again (%d bale(s) made again, %d found), %d left loose",
        name, counts.held, counts.held + counts.loose, counts.made, counts.found, counts.loose)
    spec.restoreCounts = false
    spec.restoreReset = false
    if SaBelts ~= nil then
        SaBelts.queueRedraw(vehicle)
    end
    SaSave.restorePickup(vehicle)
end

-- The pickup back on if it was on when saved, once the load is held again and the trailer's area is known.
function SaSave.restorePickup(vehicle)
    local spec = SaSpec.get(vehicle)
    if not spec.savedPickup or spec.areaPending or not SaSpec.canDetect(vehicle) then
        if spec.savedPickup then
            vehicle:raiseActive()
        end
        return
    end
    spec.savedPickup = false
    if SaBelts ~= nil and SaBelts.anyFastened(vehicle) then
        SaConfig.log("%s: pickup was on when saved, but the belts are fastened: left off", tostring(vehicle:getName()))
    elseif spec.available then
        SaSpec.setPickup(vehicle, true, "from the savegame")
    else
        SaConfig.log("%s: pickup was on when saved, but autoload is not available now (%s): left off",
            tostring(vehicle:getName()), tostring(spec.reason))
    end
end

-- How many entries still wait (saStatus).
function SaSave.waitingCount(vehicle)
    local spec = SaSpec.get(vehicle)
    return spec ~= nil and type(spec.pendingHeld) == "table" and #spec.pendingHeld or 0
end
