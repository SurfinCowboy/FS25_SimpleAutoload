-- Simple Autoload: which trailers qualify (BUILD_PLAN section 3.1), and their loading area (step 3).
--
-- Only the server asks these questions; players' machines are told the answer (SaSpec's network streams).
--
-- The loading area is a box in the trailer's own frame (its root node): x, y, z is the middle of its floor, then its
-- width (across), length (along) and height (how high a load may reach above the floor). It comes from the first of:
--   1. the entry for the trailer's kind in loadAreas.xml (source "drawn", "adjusted" or "ual");
--   2. UAL import: the trailer's entry in UAL's settings file, copied into loadAreas.xml with source "ual" the first
--      time it is used (SaConfig.USE_UAL_IMPORT);
--   3. detection from the trailer's belts and rays at its deck (not written anywhere: it runs again each time);
--   4. nothing: the trailer is "not available (no loading area)".
--
-- From our first version: detectArea (now SaArea.detect), castAtTrailer, ualSettingsFile, loadUalAreas (now
-- SaArea.loadUal), ualConfigMatches (changed, see there), ualAreaFor (changed: no blind fallback). Rewritten for the
-- new loadAreas.xml format: loadAreaAdjust / saveAreaAdjust (now loadEntries / saveEntries). applyAdjust is gone:
-- the file holds the area itself, not offsets from a detected one.

SaArea = SaArea or {}

-- Where an area came from. Numbers, because they travel in the network streams; never renumber.
SaArea.SOURCE_DETECTED = 1
SaArea.SOURCE_UAL = 2
SaArea.SOURCE_DRAWN = 3
SaArea.SOURCE_ADJUSTED = 4
SaArea.SOURCE_NAMES = { [1] = "detected", [2] = "ual", [3] = "drawn", [4] = "adjusted" }
SaArea.SOURCE_BY_NAME = { detected = 1, ual = 2, drawn = 3, adjusted = 4 }

-- What resolveArea answers when the area can only come from detection and the trailer is not in physics yet.
SaArea.PENDING = "pending"

-- ---------------------------------------------------------------------------------------------------------
-- The trailer-kind key (BUILD_PLAN 5.5)
--
-- One key per kind of trailer: its XML file, plus every configuration it was bought with that changes what it is
-- (flatbed or box), but not its paint, wheels or number plate. Two trailers bought the same way share a key, so a
-- setting saved for one applies to both.
--
-- The file is written the way the game sends it over the network ("$moddir$FS25_x/..." for a mod vehicle), so the
-- key has no folder of this PC in it and is the same on every player's machine.

local function keepsConfiguration(name)
    local lower = string.lower(name)
    return string.find(lower, "olor", 1, true) == nil
        and string.sub(lower, 1, 5) ~= "wheel" and string.sub(lower, 1, 3) ~= "rim"
        and string.sub(lower, 1, 7) ~= "license"
end

function SaArea.kindKey(vehicle)
    local parts = { NetworkUtil.convertToNetworkFilename(vehicle.configFileName or "") }
    -- (the game keeps configurations by name in no fixed order, so the names are sorted: the same trailer must give
    -- the same key every time)
    local names = {}
    for name in pairs(vehicle.configurations or {}) do
        if keepsConfiguration(name) then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    for _, name in ipairs(names) do
        parts[#parts + 1] = name .. "=" .. tostring(vehicle.configurations[name])
    end
    return table.concat(parts, "|")
end

-- ---------------------------------------------------------------------------------------------------------
-- Areas as tables

-- A plain copy of an area (only the six numbers and the source), so no one else's table is shared.
function SaArea.copy(area, source)
    return { x = area.x, y = area.y, z = area.z, width = area.width, length = area.length, height = area.height,
        source = source or area.source }
end

-- One area as the log words it.
function SaArea.describe(area)
    if not area then
        return "none"
    end
    return string.format("%.2f x %.2f m, floor at %.2f m, middle x %.2f z %.2f, load height %.2f m (%s)",
        area.width, area.length, area.y, area.x, area.z, area.height,
        SaArea.SOURCE_NAMES[area.source] or tostring(area.source))
end

-- Whether two areas are the same (to the millimetre), so a change is only sent when there is one.
function SaArea.same(a, b)
    if not a or not b then
        return not a and not b
    end
    for _, field in ipairs({ "x", "y", "z", "width", "length", "height" }) do
        if math.abs(a[field] - b[field]) > 0.001 then
            return false
        end
    end
    return a.source == b.source
end

-- Where a level's node goes for things whose base is `base` metres above the floor (SaHold.getLevel): the area's
-- corner at its rear and its -x side (our first version's getLevel), in the trailer's root-node frame. nil when the trailer has no area.
-- Step 4 places the load in the level's frame from this corner.
function SaArea.levelPlace(vehicle, base)
    local spec = SaSpec.get(vehicle)
    local area = spec ~= nil and spec.area or false
    if not area then
        return nil
    end
    return area.x - area.width * 0.5, area.y + (base or 0), area.z - area.length * 0.5
end

-- ---------------------------------------------------------------------------------------------------------
-- loadAreas.xml (BUILD_PLAN 5.5): one entry per trailer kind, the area itself in the trailer's own frame.
--
--   <loadAreas>
--       <area key="..." enabled="true" source="ual" x=".." y=".." z=".." width=".." length=".." height=".."/>
--   </loadAreas>
--
-- An entry may have no numbers (enabled="false" switches a kind off, D4); it is kept as it is when the file is
-- written again. A detected area is never written.

SaArea.entries = SaArea.entries or {}
-- (each run of this file, a saReload too, reads the file again on next use, so hand edits are picked up)
SaArea.entriesLoaded = false

local function loadAreasFilename()
    return SaConfig.SETTINGS_DIR ~= nil and (SaConfig.SETTINGS_DIR .. "loadAreas.xml") or nil
end

local function readNumber(xmlFile, key, name)
    return tonumber(xmlFile:getString(key .. "#" .. name))
end

function SaArea.loadEntries()
    SaArea.entries = {}
    local xmlFile = SaConfig.loadSettings("saLoadAreasXML", "loadAreas.xml")
    if xmlFile == nil then
        return 0
    end
    local count = 0
    for _, key in xmlFile:iterator("loadAreas.area") do
        local kind = xmlFile:getString(key .. "#key")
        if kind ~= nil then
            local entry = { enabled = xmlFile:getString(key .. "#enabled") ~= "false",
                source = xmlFile:getString(key .. "#source"), area = false }
            local area = {}
            local complete = true
            for _, field in ipairs({ "x", "y", "z", "width", "length", "height" }) do
                area[field] = readNumber(xmlFile, key, field)
                complete = complete and area[field] ~= nil
            end
            if complete and area.width >= SaConfig.MIN_AREA_SIZE and area.length >= SaConfig.MIN_AREA_SIZE then
                area.source = SaArea.SOURCE_BY_NAME[entry.source or ""] or SaArea.SOURCE_ADJUSTED
                entry.area = area
            end
            SaArea.entries[kind] = entry
            count = count + 1
        end
    end
    xmlFile:delete()
    return count
end

-- Writes every entry (server only; the caller is the server). Returns true when written.
function SaArea.saveEntries()
    local filename = loadAreasFilename()
    if filename == nil then
        return false
    end
    -- (createFolder makes only the last folder of a path; modSettings itself always exists)
    createFolder(SaConfig.SETTINGS_DIR)
    local xmlFile = XMLFile.create("saLoadAreasXML", filename, "loadAreas")
    if xmlFile == nil then
        SaConfig.log("loadAreas.xml could not be written")
        return false
    end
    local kinds = {}
    for kind in pairs(SaArea.entries) do
        kinds[#kinds + 1] = kind
    end
    table.sort(kinds)
    for index, kind in ipairs(kinds) do
        local entry = SaArea.entries[kind]
        local key = string.format("loadAreas.area(%d)", index - 1)
        xmlFile:setString(key .. "#key", kind)
        xmlFile:setString(key .. "#enabled", entry.enabled and "true" or "false")
        if entry.source ~= nil then
            xmlFile:setString(key .. "#source", entry.source)
        end
        if entry.area then
            for _, field in ipairs({ "x", "y", "z", "width", "length", "height" }) do
                xmlFile:setString(key .. "#" .. field, string.format("%.3f", entry.area[field]))
            end
        end
    end
    xmlFile:save()
    xmlFile:delete()
    return true
end

-- Read the file the first time it is needed (trailers from the savegame can be checked before the map's loadMap).
function SaArea.ensureEntries()
    if not SaArea.entriesLoaded then
        SaArea.entriesLoaded = true
        local count = SaArea.loadEntries()
        SaConfig.log("loadAreas.xml: %d entr%s", count, count == 1 and "y" or "ies")
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- UAL's settings file (modSettings/UniversalAutoload.xml), read as data only (BUILD_PLAN 1). Per vehicle file: one or
-- more configurations (selectedConfigs "ALL", or numbers like "2|1" with useConfigName), each with one or more
-- loadingArea (offset "x y z" = the middle of the area's floor in the trailer's frame, width, length, height).
-- Simple Autoload has one area per trailer, so the largest is taken. (From our first version: ualSettingsFile, loadUalAreas.)

-- (each run of this file, a saReload too, reads UAL's file again on next use)
SaArea.ual = nil

local function ualSettingsFile()
    if SaConfig.SETTINGS_DIR == nil then
        return nil
    end
    local modSettings = string.match(string.gsub(tostring(SaConfig.SETTINGS_DIR), "\\", "/"), "^(.*/)[^/]+/?$")
    return modSettings ~= nil and (modSettings .. "UniversalAutoload.xml") or nil
end

function SaArea.loadUal()
    SaArea.ual = {}
    local filename = ualSettingsFile()
    local xmlFile = filename ~= nil and XMLFile.loadIfExists("saUALAreasXML", filename) or nil
    if xmlFile == nil then
        SaConfig.log("UAL settings: no modSettings/UniversalAutoload.xml")
        return
    end
    local count = 0
    for _, vehicleKey in xmlFile:iterator("universalAutoload.vehicleConfigurations.vehicle") do
        local file = xmlFile:getString(vehicleKey .. "#configFileName")
        if file ~= nil then
            local configs = {}
            for _, configKey in xmlFile:iterator(vehicleKey .. ".configuration") do
                local config = { selected = xmlFile:getString(configKey .. "#selectedConfigs") or "ALL",
                    useName = xmlFile:getString(configKey .. "#useConfigName"), areas = {},
                    -- (the player switched UAL's autoload off for this one: it is not an opt-in, see ualAreaFor)
                    disabled = xmlFile:getString(configKey .. ".options#autoloadDisabled") == "true" }
                for _, areaKey in xmlFile:iterator(configKey .. ".loadingArea") do
                    local offset = xmlFile:getString(areaKey .. "#offset") or "0 0 0"
                    local ox, oy, oz = string.match(offset, "^%s*(%S+)%s+(%S+)%s+(%S+)")
                    local width = tonumber(xmlFile:getString(areaKey .. "#width"))
                    local length = tonumber(xmlFile:getString(areaKey .. "#length"))
                    if width ~= nil and length ~= nil and width >= SaConfig.MIN_AREA_SIZE
                        and length >= SaConfig.MIN_AREA_SIZE then
                        config.areas[#config.areas + 1] = { x = tonumber(ox) or 0, y = tonumber(oy) or 0,
                            z = tonumber(oz) or 0, width = width, length = length,
                            height = tonumber(xmlFile:getString(areaKey .. "#height")) }
                    end
                end
                configs[#configs + 1] = config
            end
            SaArea.ual[string.gsub(file, "\\", "/")] = configs
            count = count + 1
        end
    end
    xmlFile:delete()
    -- (the file's own path is not logged: it has the PC's folders in it)
    SaConfig.log("UAL settings: loading areas for %d vehicle file(s) in modSettings/UniversalAutoload.xml", count)
end

-- The last two parts of a path, for log lines (UAL's file can hold full PC paths).
local function shortFile(file)
    return string.match(tostring(file), "([^/\\]+[/\\][^/\\]+)$") or tostring(file)
end

-- UAL's configurations for this vehicle's file, or nil. Its keys are written "data/vehicles/...", "FS25_x/..." or as
-- a full path; a key fits when the vehicle's file is the key or ends in "/" .. key. When more than one fits, the
-- longest (most exact) wins.
function SaArea.ualConfigsFor(vehicle)
    if SaArea.ual == nil then
        SaArea.loadUal()
    end
    local file = string.gsub(tostring(vehicle.configFileName), "\\", "/")
    local bestKey, bestConfigs = nil, nil
    for key, configs in pairs(SaArea.ual) do
        if (file == key or string.sub(file, -(#key + 1)) == "/" .. key) and (bestKey == nil or #key > #bestKey) then
            bestKey, bestConfigs = key, configs
        end
    end
    return bestConfigs, bestKey
end

-- What UAL's numbers stand for. [read from data, not from UAL's code, 2026-12-07; not proven in game]
--   * useConfigName names the configurations of the LAST numbers ("2|1" with "enterablePassenger": the 1 is the
--     door, 1 day cab, 2 crew cab; the crew cab moves the bed 0.82 m back in the test UAL file).
--   * Any number in front of those is the shop's CONFIGURATION SET: the preset bodies a vehicle's XML lists under
--     <configurationSets> (the CV Series: 1 box, 2 flatbed, 3 tipper). Evidence, from the base-game XMLs of every
--     base vehicle in the test UAL file: the Lizard multi-purpose truck "3" is its "loading wagon" set and UAL marks it
--     a bale trailer; the Brantner DD 24073 and Salek ANS 1900 "1" are their "loading wagon" sets, the only ones with
--     belts; the CV Series' set 1 (box) is 1.98 m wide inside, set 2 (flatbed) 2.34 m, as UAL's areas are. Four of
--     those vehicles have no "design" configuration at all, so our first version's reading ("design") could never fit them.
--     The Riedler timber trailer's "ALL|2" with useConfigName "design" fits too: any set, design 2.
--   * A vehicle whose shop item has no configuration sets: the number is compared with its "design" configuration
--     (our first version's reading, which fitted the containers, the Scania, the drop deck and the Self-built Trailer in
--     the test save; those are mods whose XML was not read, so whether they have sets is not known).
-- Which set a vehicle is: the base game's own answer, ConfigurationUtil.getClosestConfigurationSet (the set with the
-- most configurations equal to the vehicle's; the shop's configure screen uses it the same way). [read 2026-12-07,
-- ConfigurationUtil.lua and ShopConfigScreen.lua in gameSource_2026-12-04]
-- Our first version read "2|1" as enterablePassenger twice, so for the CV Series it never fitted and fell back.

-- The vehicle's configuration set index, or nil (no sets in its shop item, or none close). Second value: whether its
-- shop item has sets at all.
function SaArea.configSetIndex(vehicle)
    local storeItem = g_storeManager:getItemByXMLFilename(vehicle.configFileName)
    local sets = storeItem ~= nil and storeItem.configurationSets or nil
    if sets == nil or #sets == 0 then
        return nil, false
    end
    local set = ConfigurationUtil.getClosestConfigurationSet(vehicle.configurations or {}, sets)
    return set ~= nil and set.index or nil, true
end

-- Whether a UAL configuration entry fits this vehicle. (From our first version: ualConfigMatches, with the reading above.)
function SaArea.ualConfigMatches(vehicle, config)
    if config.selected == "ALL" then
        return true
    end
    local indices = {}
    for index in string.gmatch(config.selected, "[^|]+") do
        indices[#indices + 1] = index
    end
    local named = {}
    for name in string.gmatch(tostring(config.useName or ""), "[^|]+") do
        named[#named + 1] = name
    end
    local configurations = vehicle.configurations or {}
    local setIndex, hasSets = SaArea.configSetIndex(vehicle)
    -- (more names than numbers: the names are taken from the first)
    local leading = math.max(#indices - #named, 0)
    for i, index in ipairs(indices) do
        if index ~= "ALL" then
            local value
            if i <= leading then
                value = hasSets and setIndex or configurations.design
            else
                value = configurations[named[i - leading]]
            end
            if tostring(value) ~= index then
                return false
            end
        end
    end
    return true
end

-- How a UAL configuration entry is named in the log: selectedConfigs, and useConfigName if it has one.
function SaArea.ualConfigName(config)
    local name = string.format("\"%s\"", config.selected)
    if config.useName ~= nil then
        name = string.format("%s (%s)", name, config.useName)
    end
    if config.disabled then
        name = name .. " [UAL autoload off]"
    end
    return name
end

-- The largest area of one UAL configuration entry, as an area of ours, or nil.
function SaArea.ualAreaOf(config)
    local best
    for _, area in ipairs(config.areas) do
        if best == nil or area.width * area.length > best.width * best.length then
            best = area
        end
    end
    if best == nil then
        return nil
    end
    return { x = best.x, y = best.y, z = best.z, width = best.width, length = best.length,
        height = best.height or SaConfig.LOAD_HEIGHT, source = SaArea.SOURCE_UAL }
end

-- The loading area UAL's file has for this trailer: area and how it was chosen, or nil and why not.
-- Changed from our first version: when no entry fits the trailer's configurations, there is no UAL area (our first version took
-- the file's first entry, which gives a body the area of another body, and the import would make that permanent).
-- New: an entry with UAL's autoload switched off (options#autoloadDisabled="true") gives no area either. Since the
-- import lets a trailer in (rule 4b), importing it would turn on what the player turned off; without it the normal
-- rules (belts, bulk) decide.
function SaArea.ualAreaFor(vehicle)
    local configs, key = SaArea.ualConfigsFor(vehicle)
    if configs == nil or #configs == 0 then
        return nil, "no entry for this vehicle file"
    end
    for _, config in ipairs(configs) do
        if SaArea.ualConfigMatches(vehicle, config) and config.disabled then
            return nil, string.format("entry %s of %s has UAL's autoload switched off", SaArea.ualConfigName(config),
                shortFile(key))
        end
        if SaArea.ualConfigMatches(vehicle, config) then
            local area = SaArea.ualAreaOf(config)
            if area == nil then
                return nil, string.format("entry %s of %s has no usable area", SaArea.ualConfigName(config), shortFile(key))
            end
            return area, string.format("entry %s of %s", SaArea.ualConfigName(config), shortFile(key))
        end
    end
    return nil, string.format("%d entr%s for %s, none for this configuration", #configs,
        #configs == 1 and "y" or "ies", shortFile(key))
end

-- First use of a UAL area for a trailer kind: copied into loadAreas.xml with source="ual" (BUILD_PLAN step 3).
-- Returns the new entry.
function SaArea.importUal(vehicle, kind, area, how)
    local entry = { enabled = true, source = "ual", area = SaArea.copy(area, SaArea.SOURCE_UAL) }
    SaArea.entries[kind] = entry
    local saved = SaArea.saveEntries()
    SaConfig.log("%s: loading area taken from UAL's settings (%s) and %s loadAreas.xml with source=\"ual\": %s",
        tostring(vehicle:getName()), how, saved and "saved in" or "NOT saved in", SaArea.describe(entry.area))
    return entry
end

-- ---------------------------------------------------------------------------------------------------------
-- Detection from the trailer's own tension belts and a few rays (base game data and calls only). From our first version:
-- castAtTrailer, detectArea.
--
-- The belts (spec_tensionBelts.sortedBelts, start and end node each) say where a load goes, but only roughly: on
-- the Self-built Trailer they sit 0.38 m above the deck and stop well short of its ends. So the belts give the
-- centre and a first size, and rays at the trailer itself give the real deck height and where its walls are.

-- The object a hit shape belongs to: the game keeps shape -> object in nodeToObject, on the shape or one of its
-- parents (the same walk as VehicleSystem:getVehicleByNodeId). (From our first version: vehicleOfNode.)
function SaArea.objectOfNode(node)
    while node ~= nil and node ~= 0 do
        local object = g_currentMission.nodeToObject[node]
        if object ~= nil then
            return object
        end
        node = getParent(node)
    end
    return nil
end

-- Closest hit on this trailer itself (hits on other vehicles and on loaded pallets are skipped, so they cannot
-- hide the trailer): returns the distance, or nil.
function SaArea.castAtTrailer(trailer, x, y, z, dx, dy, dz, maxDistance)
    local result = { distance = nil }
    result.callback = function(self, hitObjectId, hx, hy, hz, distance)
        if (self.distance == nil or distance < self.distance) and SaArea.objectOfNode(hitObjectId) == trailer then
            self.distance = distance
        end
    end
    raycastAll(x, y, z, dx, dy, dz, maxDistance, "callback", result, CollisionFlag.VEHICLE)
    return result.distance
end

-- The deck height under px, pz (trailer frame), from a ray straight down that starts at startY; nil when the ray
-- hits nothing of the trailer.
function SaArea.deckHeightAt(trailer, px, pz, startY)
    local wx, wy, wz = localToWorld(trailer.rootNode, px, startY, pz)
    local dx, dy, dz = localDirectionToWorld(trailer.rootNode, 0, -1, 0)
    local distance = SaArea.castAtTrailer(trailer, wx, wy, wz, dx, dy, dz, startY + 1)
    return distance ~= nil and (startY - distance) or nil
end

-- Returns the loading area in the trailer's root node space: { x, y, z, width, length, height, source, belts, ... }
-- or nil and the reason. Two steps:
--  1. the belts: where they are tells where the load goes (centre, and how wide and long, at least);
--  2. rays at the trailer itself: straight down from the belts for the real deck, then sideways just above the
--     deck for where its walls and ends are. Where a ray finds nothing, the vehicle's own size is the limit.
-- withProfile (saDetect only): also the deck height along the trailer every 0.5 m.
function SaArea.detect(trailer, withProfile)
    local spec = trailer.spec_tensionBelts
    if spec == nil or not spec.hasTensionBelts then
        return nil, "no tension belts to detect it from"
    end
    local minX, maxX, minZ, maxZ, maxY = math.huge, -math.huge, math.huge, -math.huge, -math.huge
    local count = 0
    for _, belt in ipairs(spec.sortedBelts) do
        if belt.startNode ~= nil and belt.endNode ~= nil and entityExists(belt.startNode) and entityExists(belt.endNode) then
            for _, node in ipairs({ belt.startNode, belt.endNode }) do
                local x, y, z = localToLocal(node, trailer.rootNode, 0, 0, 0)
                minX, maxX = math.min(minX, x), math.max(maxX, x)
                minZ, maxZ = math.min(minZ, z), math.max(maxZ, z)
                maxY = math.max(maxY, y)
            end
            count = count + 1
        end
    end
    if count == 0 then
        return nil, "no usable belts"
    end
    local area = { belts = count, beltX = (minX + maxX) * 0.5, beltZ = (minZ + maxZ) * 0.5, beltWidth = maxX - minX,
        beltLength = maxZ - minZ, beltY = maxY }

    -- the deck: from well above the belts straight down, in the trailer's own space. The first hit on the
    -- trailer from above is the deck wherever nothing taller stands on it.
    local cx, cz = area.beltX, area.beltZ
    local startY = maxY + 1.5
    local deckY = SaArea.deckHeightAt(trailer, cx, cz, startY)
    area.deckFound = deckY ~= nil
    deckY = deckY or maxY

    -- how far the flat deck goes: step outwards along each axis for as long as the ray down still lands at
    -- deck height. A side or end board is higher than the deck and past the edge nothing is hit, so either
    -- one stops the walk (this does not depend on a ray hitting the board's face).
    -- The walk follows the surface: each step may differ from the one before by SMOOTH (a gentle slope or a seam
    -- between deck sections), and the whole walk may drift from the starting deck height by at most DRIFT. A board
    -- or an edge is a jump or a miss and still stops it.
    local step, smooth, drift = 0.05, 0.08, 0.15
    local size = trailer.size or {}
    local function walk(dirX, dirZ, limit)
        local reached, previous = 0, deckY
        for distance = step, limit, step do
            local y = SaArea.deckHeightAt(trailer, cx + dirX * distance, cz + dirZ * distance, startY)
            if y == nil or math.abs(y - previous) > smooth or math.abs(y - deckY) > drift then
                break
            end
            previous = y
            reached = distance
        end
        return reached
    end
    local halfWidth = (size.width or 3) * 0.5 + 0.5
    local halfLength = (size.length or 6) * 0.5 + 0.5
    local left, right = walk(-1, 0, halfWidth), walk(1, 0, halfWidth)
    local rear, front = walk(0, -1, halfLength), walk(0, 1, halfLength)
    -- Along the trailer the belts are evidence too: a load is strapped down where the belts are, so the area runs
    -- at least as far as they do (kept inside the vehicle's own length plus a little). Across the trailer they are
    -- not used: they hang on the rails, which stand outside the deck.
    local beltHalf = math.min(area.beltLength * 0.5, halfLength)
    area.rayRear, area.rayFront = rear, front
    rear, front = math.max(rear, beltHalf), math.max(front, beltHalf)
    area.reach = { left = left, right = right, rear = rear, front = front }
    -- only for saDetect: the deck height along the trailer, every 0.5 m at the belts' middle line (where it
    -- changes is where a walk would have stopped)
    if withProfile then
        local profile = {}
        for distance = -halfLength, halfLength, 0.5 do
            local y = SaArea.deckHeightAt(trailer, cx, cz + distance, startY)
            profile[#profile + 1] = string.format("%+.1f:%s", cz + distance, y ~= nil and string.format("%.2f", y) or "-")
        end
        area.profile = table.concat(profile, " ")
    end

    area.x = cx + (right - left) * 0.5
    area.z = cz + (front - rear) * 0.5
    area.y = deckY
    area.width = left + right
    area.length = rear + front
    -- the load height above the deck (a player sets it per trailer kind at step 9)
    area.height = SaConfig.LOAD_HEIGHT
    area.source = SaArea.SOURCE_DETECTED
    if area.width < SaConfig.MIN_AREA_SIZE or area.length < SaConfig.MIN_AREA_SIZE then
        return nil, string.format("the deck came out %.2f x %.2f m (deck %s)", area.width, area.length,
            area.deckFound and "found" or "NOT found"), area
    end
    return area
end

-- ---------------------------------------------------------------------------------------------------------
-- The rules

-- Rule 2: a trailer that loads by itself the base game's way is left to its own loader (two loaders on one deck
-- would fight over the same bales). Returns what kind of loader it has, or nil. (From our first version.)
function SaArea.ownLoader(vehicle)
    if vehicle.spec_baleLoader ~= nil then
        return "bale loader"
    end
    local auto = vehicle.spec_autoLoader
    if auto ~= nil and auto.areas ~= nil and #auto.areas > 0 then
        return "autoloader"
    end
    local bales = vehicle.spec_autoLoaderBales
    if bales ~= nil and (bales.triggerId ~= nil or (bales.baleTypes ~= nil and #bales.baleTypes > 0)) then
        return "bale autoloader"
    end
    return nil
end

-- Rule 3: a log carrier or a train wagon (SaConfig's two lists). A mod's own types are named "FS25_x.typeName", so
-- only the part after the last dot is compared.
function SaArea.isLogCarrier(vehicle)
    local typeName = tostring(vehicle.typeName or "")
    typeName = string.match(typeName, "([^%.]+)$") or typeName
    if SaConfig.LOG_CARRIER_TYPES[typeName] then
        return true
    end
    local storeItem = g_storeManager:getItemByXMLFilename(vehicle.configFileName)
    if storeItem ~= nil and storeItem.categoryNames ~= nil then
        for _, category in ipairs(storeItem.categoryNames) do
            if SaConfig.LOG_CARRIER_CATEGORIES[string.lower(category)] then
                return true
            end
        end
    end
    return false
end

-- Rule 5: it can carry bulk as bought: it has a place to tip from (a discharge node of the base game's Dischargeable)
-- whose fill unit holds more than 0 litres. [read: Dischargeable:onLoad keeps the nodes in spec.dischargeNodes, each
-- with its fillUnitIndex; FillUnit:getFillUnitCapacity returns nil for a unit that does not exist]
function SaArea.carriesBulk(vehicle)
    local spec = vehicle.spec_dischargeable
    if spec == nil or spec.dischargeNodes == nil or vehicle.getFillUnitCapacity == nil then
        return false
    end
    for _, node in ipairs(spec.dischargeNodes) do
        local capacity = vehicle:getFillUnitCapacity(node.fillUnitIndex)
        if capacity ~= nil and capacity > 0 then
            return true
        end
    end
    return false
end

-- Rules 1 to 6 of section 3.1. Returns: true or false, the reason as the log line words it, the kind key, and the
-- trailer's loadAreas.xml entry (or nil). Rule 7 (a loading area can be worked out) is SaArea.resolveArea, which the
-- caller asks next. (Rule 1, the TensionBelts specialization, is already true: the mod's specialization is only put
-- on vehicle types that have it.)
--
-- UAL import happens here, at the entry check, so a trailer UAL knows is let in by rule 4b on its first check
-- (D3: until step 9 a UAL entry is the only opt-in), even with no belts or with a bulk body in this configuration.
function SaArea.qualifies(vehicle)
    SaArea.ensureEntries()
    local kind = SaArea.kindKey(vehicle)
    local loader = SaArea.ownLoader(vehicle)
    if loader ~= nil then
        return false, "own loader: " .. loader, kind, nil
    end
    if SaArea.isLogCarrier(vehicle) then
        return false, "log carrier", kind, nil
    end
    local entry = SaArea.entries[kind]
    if entry ~= nil and not entry.enabled then
        return false, "switched off", kind, entry
    end
    if entry == nil and SaConfig.USE_UAL_IMPORT then
        local area, how = SaArea.ualAreaFor(vehicle)
        if area ~= nil then
            entry = SaArea.importUal(vehicle, kind, area, how)
        end
    end
    -- rule 4b: an entry in loadAreas.xml lets a trailer in whatever it is (the player chose it)
    if entry ~= nil and entry.enabled then
        return true, "load area entry, " .. tostring(entry.source or "no source"), kind, entry
    end
    local belts = vehicle.spec_tensionBelts
    if belts == nil or belts.hasTensionBelts ~= true then
        return false, "no belts in this configuration", kind, nil
    end
    if SaArea.carriesBulk(vehicle) then
        return false, "carries bulk in this configuration", kind, nil
    end
    return true, "belts", kind, nil
end

-- Rule 7: the trailer's loading area. entry: what qualifies returned. canDetect: the trailer is in physics, so rays
-- can hit it. Returns the area (a new table), or nil and why: SaArea.PENDING when only detection is left and it
-- cannot run yet.
function SaArea.resolveArea(vehicle, entry, canDetect)
    if entry ~= nil and entry.area then
        return SaArea.copy(entry.area)
    end
    if not canDetect then
        return nil, SaArea.PENDING
    end
    local area, why = SaArea.detect(vehicle)
    if area == nil then
        return nil, why
    end
    return SaArea.copy(area, SaArea.SOURCE_DETECTED)
end
