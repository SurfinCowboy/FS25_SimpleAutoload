-- Simple Autoload: answers questions about a thing that can be loaded - a pallet or a bale (BUILD_PLAN 5.7).
--
-- A pallet is a vehicle: its own node is rootNode, its physics parts are in components (a big bag has two: the bag
-- and its lifting loops). A bale is an item, not a vehicle (the base game's Bale.lua): its one node is nodeId, which
-- is also its only physics part. Every other file asks the functions below instead of testing for a pallet or a bale
-- itself, so a third type ("log", step 12) is added here and nowhere else.
--
-- First part (step 2): what holding needs. Second part (step 4, below the first): what loading needs - whether a thing
-- may be loaded, its size the way it lies, what is in it, its kind and shape, how far apart two of it stack, and the
-- two settings files palletShapes.xml and stackSteps.xml.
--
-- Round bales: whether one stands on end or lies on its side is the trailer's choice (SaHold.roundOnEndFor), so every
-- function below that depends on it takes it as an argument, onEnd (nil: SaConfig.ROUND_BALES_ON_END). Our first version
-- kept it in one global field (SA.roundOnEnd), set by whoever loaded last.

SaLoadObject = SaLoadObject or {}

-- The types, as numbers so they can be sent over the network and saved (BUILD_PLAN 5.7 point 3). Never renumber:
-- old savegames and old messages keep their meaning only while the numbers stay.
SaLoadObject.TYPE_PALLET = 1
SaLoadObject.TYPE_BALE = 2
SaLoadObject.TYPE_NAMES = { [1] = "pallet", [2] = "bale" }

-- (From our first version.)
function SaLoadObject.isBale(object)
    return object ~= nil and Bale ~= nil and object.isa ~= nil and object.nodeId ~= nil and object.isRoundbale ~= nil
        and object:isa(Bale)
end

-- The type number of a load object, or nil when it is neither a pallet nor a bale.
function SaLoadObject.typeOf(object)
    if object == nil then
        return nil
    end
    if SaLoadObject.isBale(object) then
        return SaLoadObject.TYPE_BALE
    end
    if object.spec_pallet ~= nil and object.spec_mountable ~= nil and object.rootNode ~= nil then
        return SaLoadObject.TYPE_PALLET
    end
    return nil
end

-- The node of a load object: a pallet's rootNode, a bale's nodeId. (From our first version.)
function SaLoadObject.nodeOf(object)
    return object.rootNode or object.nodeId
end

-- The physics body that is held: a pallet's mountable part (Mountable:onLoad sets componentNode, the first part
-- unless the pallet's XML names a mount trigger), a bale's node. (From our first version.)
function SaLoadObject.bodyOf(object)
    local spec = object.spec_mountable
    if spec ~= nil then
        return spec.componentNode
    end
    return object.nodeId
end

-- The parts whose collision is switched: a pallet's components, a bale's one node, each as { node = ... }.
-- (From our first version.)
function SaLoadObject.componentsOf(object)
    if object.components ~= nil then
        return object.components
    end
    return object.nodeId ~= nil and { { node = object.nodeId } } or {}
end

-- How many physics parts an object has (a big bag: 2; a pallet or a bale: 1). New for D11.
function SaLoadObject.partCount(object)
    if object.components ~= nil then
        return #object.components
    end
    return 1
end

-- A short name for log lines: the file name without its folder (no PC paths in the log, BUILD_PLAN 1).
-- (The old nameOf gave the vehicle's name or "<fill type> round bale"; the log lines here name the file, which is
-- what Surfin compares and what the kind keys use.)
function SaLoadObject.nameOf(object)
    local file = object.configFileName or object.xmlFilename
    return tostring(file):match("([^/\\]+)$") or "?"
end

-- ---------------------------------------------------------------------------------------------------------
-- Step 4: what loading needs (from our first version unless said otherwise)

-- Every vehicle the game has (pallets are vehicles).
function SaLoadObject.allVehicles()
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    return system ~= nil and system.vehicles or {}
end

-- Every vehicle and every item (bales are items, kept in the game's item list, ItemSystem.itemsToSave, whose keys
-- are the items), as one list.
function SaLoadObject.allLoadables()
    local list = {}
    for _, vehicle in pairs(SaLoadObject.allVehicles()) do
        list[#list + 1] = vehicle
    end
    local items = g_currentMission ~= nil and g_currentMission.itemSystem ~= nil and g_currentMission.itemSystem.itemsToSave or nil
    if items ~= nil then
        for item in pairs(items) do
            list[#list + 1] = item
        end
    end
    return list
end

-- A pallet is recognised by what it is (the specializations the game gives one: pallet, mountable, fillUnit, and a
-- size), not by its file name, so base game pallets, big bags and every mod's pallets count. A bale counts when it
-- has a size. (From our first version, without the old "restart first" check for bales.)
function SaLoadObject.isLoadable(object)
    if object == nil then
        return false
    end
    if object.spec_pallet ~= nil and object.spec_mountable ~= nil and object.spec_fillUnit ~= nil
        and object.size ~= nil and object.rootNode ~= nil then
        return true
    end
    return SaLoadObject.isBale(object) and (object.width or 0) > 0
        and ((object.isRoundbale and (object.diameter or 0) > 0) or (not object.isRoundbale and (object.length or 0) > 0))
end

-- The orientation asked for, or the default.
local function onEndOrDefault(onEnd)
    if onEnd == nil then
        return SaConfig.ROUND_BALES_ON_END == true
    end
    return onEnd == true
end

-- Whether a round bale is to stand on end (anything else: false). Bales already held keep how they were put on.
function SaLoadObject.standsOnEnd(object, onEnd)
    if not (SaLoadObject.isBale(object) and object.isRoundbale) then
        return false
    end
    return onEndOrDefault(onEnd)
end

-- A load object's box the way it lies on the trailer: width across, length along, height, and where its box sits from
-- its node (the pallet's size offsets; a bale's node is its middle, so its box bottom is half its height below). For
-- a pallet this is pallet.size itself (StoreItemUtil.getSizeValuesFromXML: width, length, height and the three
-- offsets). [read 2026-12-07, gameSource_2026-12-04]
SaLoadObject.baleSizes = SaLoadObject.baleSizes or setmetatable({}, { __mode = "k" })
function SaLoadObject.sizeOf(object, onEnd)
    if object.size ~= nil then
        return object.size
    end
    local standing = SaLoadObject.standsOnEnd(object, onEnd)
    local size = SaLoadObject.baleSizes[object]
    if size == nil or size.onEnd ~= standing then
        local width, length, height
        if not object.isRoundbale then
            width, length, height = object.width, object.length, object.height
        elseif standing then
            width, length, height = object.diameter, object.diameter, object.width
        else
            -- lying, unturned: its axis (local z) runs along the trailer
            width, length, height = object.diameter, object.width, object.diameter
        end
        size = { width = width, length = length, height = height, widthOffset = 0, lengthOffset = 0,
            heightOffset = -height * 0.5, onEnd = standing }
        SaLoadObject.baleSizes[object] = size
    end
    return size
end

-- A load object's box in its own axes, however it lies: the box's middle from the node, and half its size along the
-- node's x, y and z. (From our first version; used from step 5, the deck search, and step 7, the drop check.)
function SaLoadObject.localBox(object)
    if object.size ~= nil then
        local size = object.size
        return size.widthOffset or 0, (size.heightOffset or 0) + (size.height or 0) * 0.5, size.lengthOffset or 0,
            (size.width or 0) * 0.5, (size.height or 0) * 0.5, (size.length or 0) * 0.5
    end
    if object.isRoundbale then
        -- (its axis is local z)
        return 0, 0, 0, object.diameter * 0.5, object.diameter * 0.5, object.width * 0.5
    end
    return 0, 0, 0, object.width * 0.5, object.height * 0.5, object.length * 0.5
end

-- How much is in it.
function SaLoadObject.fillLevelOf(object)
    if object.getFillUnitFillLevel ~= nil then
        return object:getFillUnitFillLevel(1) or 0
    end
    return object.getFillLevel ~= nil and object:getFillLevel() or 0
end

-- What is in it (the fill type index of a pallet's first fill unit, a bale's fill type), and a name a player can read.
function SaLoadObject.fillTypeOf(object)
    if object.getFillUnitFillType ~= nil then
        return object:getFillUnitFillType(1)
    end
    return object.getFillType ~= nil and object:getFillType() or nil
end

function SaLoadObject.fillTypeTitle(index)
    if index == nil then
        return "any"
    end
    return g_fillTypeManager:getFillTypeTitleByIndex(index) or tostring(index)
end

-- Whether trailer may take this thing now. Returns true, or false and why (for the log).
-- (From our first version: isFreePallet. New, from the base game's AutoLoader:getIsValidAutoLoaderObject [read 2026-12-07]: the
-- farm check, so another farm's pallets and bales are never taken. A big bag hooked on to a vehicle is not free.)
function SaLoadObject.isFreeFor(object, trailer)
    local node = object ~= nil and SaLoadObject.nodeOf(object) or nil
    if object == nil or object.isDeleted or node == nil or not entityExists(node) then
        return false, "gone"
    end
    if not SaLoadObject.isLoadable(object) then
        return false, "not a pallet or a bale"
    end
    if SaLoadObject.fillLevelOf(object) <= 0.5 then
        return false, "empty"
    end
    -- a bale the game does not let be picked up (Bale:getAllowPickup, as the base AutoLoader asks)
    if SaLoadObject.isBale(object) and object.getAllowPickup ~= nil and not object:getAllowPickup() then
        return false, "the game does not allow picking it up"
    end
    local mountType = object.dynamicMountType
    if not (mountType == nil or mountType == MountableObject.MOUNT_TYPE_NONE) then
        return false, string.format("held by something (mount type %s)", tostring(mountType))
    end
    if object.getAttacherVehicle ~= nil and object:getAttacherVehicle() ~= nil then
        return false, "hooked on to a vehicle"
    end
    if trailer ~= nil and trailer.getActiveFarm ~= nil and g_currentMission ~= nil and g_currentMission.accessHandler ~= nil
        and not g_currentMission.accessHandler:canFarmAccess(trailer:getActiveFarm(), object) then
        return false, "belongs to another farm"
    end
    return true
end

-- A bale the mod holds is to be saved by the trailer, not by the game's item list (the base game's AutoLoaderBales
-- does the same, setNeedsSaving). Called from SaHold.hold (only while the savegame paths are registered, so the
-- trailer can write the bale) and SaHold.cleanupSlot (step 6).
function SaLoadObject.setHeldSaving(object, held)
    if SaLoadObject.isBale(object) and object.setNeedsSaving ~= nil and not object.isDeleted then
        object:setNeedsSaving(not held)
    end
end

-- The kind of a thing: its file name; for a bale its file (one per size) and, for a round bale, how it lies. Each
-- size is its own kind, so bales of different sizes load together in rows of their own. The stack step, the shape and
-- the rows all go by this key. (From our first version: stepKey.)
function SaLoadObject.kindOf(object, onEnd)
    if object.configFileName == nil and SaLoadObject.isBale(object) then
        local name = tostring(object.xmlFilename):match("([^/\\]+)$") or "bale"
        if object.isRoundbale then
            name = name .. (SaLoadObject.standsOnEnd(object, onEnd) and " (on end)" or " (on its side)")
        end
        return name
    end
    return tostring(object.configFileName):match("([^/\\]+)$") or "unknown"
end

-- ---------------------------------------------------------------------------------------------------------
-- The two settings files (modSettings\<this mod>\): read the first time they are needed, again after a saReload.

SaLoadObject.shapes = SaLoadObject.shapes or {}
SaLoadObject.stackSteps = SaLoadObject.stackSteps or {}
SaLoadObject.settingsLoaded = false

function SaLoadObject.ensureSettings()
    if not SaLoadObject.settingsLoaded then
        SaLoadObject.settingsLoaded = true
        SaLoadObject.loadShapes()
        SaLoadObject.loadStackSteps()
    end
end

local function settingsFile(name)
    return SaConfig.SETTINGS_DIR ~= nil and (SaConfig.SETTINGS_DIR .. name) or nil
end

-- Writes name -> value pairs as <simpleAutoload><(element) file=".." (attribute)=".."/></simpleAutoload>, sorted by
-- name (our first version's format, so its files can be copied over).
local function writePairs(fileName, xmlName, element, attribute, values, format)
    local filename = settingsFile(fileName)
    if filename == nil then
        return
    end
    createFolder(SaConfig.SETTINGS_DIR)
    local xmlFile = XMLFile.create(xmlName, filename, "simpleAutoload")
    if xmlFile == nil then
        return
    end
    local names = {}
    for name in pairs(values) do
        names[#names + 1] = name
    end
    table.sort(names)
    for index, name in ipairs(names) do
        local key = string.format("simpleAutoload.%s(%d)", element, index - 1)
        xmlFile:setString(key .. "#file", name)
        xmlFile:setString(key .. "#" .. attribute, format ~= nil and string.format(format, values[name]) or values[name])
    end
    xmlFile:save()
    xmlFile:delete()
end

-- palletShapes.xml: <shape file="bathtubPallet.xml" shape="odd"/>
function SaLoadObject.loadShapes()
    SaLoadObject.shapes = {}
    local xmlFile = SaConfig.loadSettings("saPalletShapesXML", "palletShapes.xml")
    if xmlFile == nil then
        SaConfig.log("palletShapes.xml: no saved shapes yet")
        return
    end
    local count = 0
    for _, key in xmlFile:iterator("simpleAutoload.shape") do
        local name, shape = xmlFile:getString(key .. "#file"), xmlFile:getString(key .. "#shape")
        if name ~= nil and (shape == "flat" or shape == "odd") then
            SaLoadObject.shapes[name] = shape
            count = count + 1
        end
    end
    xmlFile:delete()
    SaConfig.log("palletShapes.xml: %d shape(s)", count)
end

function SaLoadObject.saveShapes()
    writePairs("palletShapes.xml", "saPalletShapesXML", "shape", "shape", SaLoadObject.shapes)
end

-- stackSteps.xml: <stackStep file="bucketPallet.xml" step="0.412"/>
function SaLoadObject.loadStackSteps()
    SaLoadObject.stackSteps = {}
    local xmlFile = SaConfig.loadSettings("saStackStepsXML", "stackSteps.xml")
    if xmlFile == nil then
        SaConfig.log("stackSteps.xml: no saved stack steps yet")
        return
    end
    for _, key in xmlFile:iterator("simpleAutoload.stackStep") do
        local name = xmlFile:getString(key .. "#file")
        local step = tonumber(xmlFile:getString(key .. "#step"))
        if name ~= nil and step ~= nil then
            SaLoadObject.stackSteps[name] = step
        end
    end
    xmlFile:delete()
    for name, step in pairs(SaLoadObject.stackSteps) do
        SaConfig.log("stack step %s: %.3f m", name, step)
    end
end

function SaLoadObject.saveStackSteps()
    writePairs("stackSteps.xml", "saStackStepsXML", "stackStep", "step", SaLoadObject.stackSteps, "%.3f")
end

-- The distance from one thing's base to the base of another of its kind resting on it: learned by saCalibrate and
-- kept per kind, else its box height plus 1 cm. Only pallets that sink into each other, like Hand Pick & Prune's
-- buckets, need saCalibrate. (From our first version: stackStepFor.)
function SaLoadObject.stackStepFor(object, onEnd)
    SaLoadObject.ensureSettings()
    local step = SaLoadObject.stackSteps[SaLoadObject.kindOf(object, onEnd)]
    if step ~= nil then
        return step
    end
    local size = SaLoadObject.sizeOf(object, onEnd)
    return (size ~= nil and size.height or 0.8) + 0.01
end

-- Scans one pallet's top: rays straight down onto it on a 5 x 5 grid over its box. A flat top is hit near its highest
-- point almost everywhere; a bathtub only on its rim. Returns "flat" or "odd" and a short text with the numbers, or nil
-- and why when too few rays hit it to tell. (From our first version: SA.scanShape.)
function SaLoadObject.scanShape(object)
    local size, root = object.size, object.rootNode
    if size == nil or root == nil or not entityExists(root) then
        return nil, "no size or node"
    end
    local top = (size.heightOffset or 0) + (size.height or 0)
    local startY = top + 0.5
    local dx, dy, dz = localDirectionToWorld(root, 0, -1, 0)
    local heights, highest = {}, -math.huge
    local steps = 5
    for i = 0, steps - 1 do
        for j = 0, steps - 1 do
            local lx = (size.widthOffset or 0) + ((i + 0.5) / steps - 0.5) * size.width
            local lz = (size.lengthOffset or 0) + ((j + 0.5) / steps - 0.5) * size.length
            local wx, wy, wz = localToWorld(root, lx, startY, lz)
            -- (SaArea.castAtTrailer keeps only hits on the object it is given, here the pallet)
            local distance = SaArea.castAtTrailer(object, wx, wy, wz, dx, dy, dz, (size.height or 1) + 1)
            if distance ~= nil then
                local y = startY - distance
                heights[#heights + 1] = y
                highest = math.max(highest, y)
            end
        end
    end
    if #heights < 8 then
        return nil, string.format("only %d of %d rays hit it", #heights, steps * steps)
    end
    local nearTop = 0
    for _, y in ipairs(heights) do
        if y >= highest - SaConfig.SHAPE_FLAT_BAND then
            nearTop = nearTop + 1
        end
    end
    local share = nearTop / #heights
    local shape = share >= SaConfig.SHAPE_FLAT_SHARE and "flat" or "odd"
    return shape, string.format("%d of %d rays hit it, %d%% of those within %.2f m of its highest point", #heights,
        steps * steps, math.floor(share * 100 + 0.5), SaConfig.SHAPE_FLAT_BAND)
end

-- The shape of a thing's kind, "flat" (things can stand on it) or "odd" (only its own kind on it, and it goes on top):
-- what was saved or set, else the built-in list, else a scan (saved once it works). A kind that cannot be scanned
-- counts as flat. A bale is known without a scan: a square bale and a round bale on end are flat, a round bale on
-- its side is odd. (From our first version: SA.shapeOf.)
-- New: a thing with more than one physics part (a big bag) is "flat" without a scan (its loops would spoil the scan;
-- nothing is stacked on it anyway, see SaConfig.CLOSED_TOP).
function SaLoadObject.shapeOf(object, onEnd)
    if SaLoadObject.isBale(object) then
        return (object.isRoundbale and not SaLoadObject.standsOnEnd(object, onEnd)) and "odd" or "flat"
    end
    if SaLoadObject.partCount(object) > 1 then
        return "flat"
    end
    SaLoadObject.ensureSettings()
    local key = SaLoadObject.kindOf(object, onEnd)
    local shape = SaLoadObject.shapes[key] or SaConfig.DEFAULT_SHAPES[key]
    if shape ~= nil then
        return shape
    end
    local scanned, numbers = SaLoadObject.scanShape(object)
    if scanned ~= nil then
        SaLoadObject.shapes[key] = scanned
        SaLoadObject.saveShapes()
        SaConfig.log("shape of %s: %s (%s) - saShape changes it", key, scanned, numbers)
        return scanned
    end
    return "flat"
end
