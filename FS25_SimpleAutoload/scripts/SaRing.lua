-- Simple Autoload: the loading boxes round a trailer (BUILD_PLAN step 5). Server only.
--
-- While pickup is on, four invisible trigger boxes hang on the trailer: one along each side of the loading area, one
-- behind it, and one in front reaching past the nose of the train (the tractor's path). The physics engine tells us
-- whenever a pallet or bale comes into a box or leaves it (onTrigger), so the pickup looks only at what is listed
-- here, never through every vehicle in the game. The boxes are the four cubes in Surfin's saTriggers.i3d (kinematic,
-- trigger, collision group 0x20000000, mask 0x50000 = vehicles (pallets, bit 16) and loose objects (bales, bit 18)),
-- sized and placed for each trailer.
--
-- Carried over from the old mod (after_bales, 2026-11-12): findChild, trainFront, ringLayout (layout), ringSignature
-- (signature), createRing (create), SA.removeRing (remove), SA.onRingTrigger (onTrigger), SA.seedRing (seed),
-- SA.ensureRing (ensure), SA.ringSource (source). Seen working in the old mod's step 0 round: C1 to C5 and B7.
-- Changed: the ring lives in the trailer's state (spec.ring) and is only made on the server; the trailer's held list
-- is spec.held.

SaRing = SaRing or {}

SaRing.FILE = "saTriggers.i3d"
SaRing.BOXES = { "leftLoadingTrigger", "rightLoadingTrigger", "frontLoadingTrigger", "rearLoadingTrigger" }

-- The first node of that name anywhere under parent.
local function findChild(parent, name)
    for i = 0, getNumOfChildren(parent) - 1 do
        local child = getChildAt(parent, i)
        if getName(child) == name then
            return child
        end
        local found = findChild(child, name)
        if found ~= nil then
            return found
        end
    end
    return nil
end

-- How far ahead the nose of the whole train is (along the trailer, from its origin) and how wide its widest vehicle
-- is, from each vehicle's size in its XML. Measured once per train (kept while the same vehicles are hitched): the
-- tractor swings out as it steers, and a front box that followed it would be made again every frame.
function SaRing.trainFront(vehicle)
    local root = vehicle.getRootVehicle ~= nil and vehicle:getRootVehicle() or vehicle
    local vehicles = root.getChildVehicles ~= nil and root:getChildVehicles() or { root }
    local ids = {}
    for _, other in pairs(vehicles) do
        ids[#ids + 1] = tostring(other.rootNode)
    end
    table.sort(ids)
    local key = table.concat(ids, ",")
    local spec = SaSpec.get(vehicle)
    local cached = spec.trainFront
    if cached and cached.key == key then
        return cached.front, cached.width
    end
    local front, width = -math.huge, 0
    for _, other in pairs(vehicles) do
        local size = other.size
        if other.rootNode ~= nil and entityExists(other.rootNode) and size ~= nil and size.length ~= nil then
            local x, _, z = localToLocal(other.rootNode, vehicle.rootNode, size.widthOffset or 0, 0,
                (size.lengthOffset or 0) + size.length * 0.5)
            -- (a vehicle ahead is measured by its straight distance, so a tractor turned a little still comes out
            -- about its real length)
            if z > 0 then
                z = math.sqrt(x * x + z * z)
            end
            front = math.max(front, z)
            width = math.max(width, size.width or 0)
        end
    end
    spec.trainFront = { key = key, front = front, width = width }
    return front, width
end

-- Where each box goes and how big it is, flat, in the trailer's frame: x across (+ is the trailer's left), z along
-- (+ is forward). Returns box name -> { x, z, width, length }. Every box starts RING_GAP out from the loading area, so
-- none covers the deck and a thing held at the edge of the deck does not touch one; each reaches margin out from there.
-- Surfin's layout: the side boxes run the length of the loading area (no corners), a rear box, and a front box from just
-- in front of the area to margin past the nose of the train, as wide as the trailer or the widest vehicle.
function SaRing.layout(area, margin, nose, trainWidth)
    local gap = SaConfig.RING_GAP
    local halfWidth, halfLength = area.width * 0.5, area.length * 0.5
    local boxes = {
        leftLoadingTrigger = { x = area.x + halfWidth + gap + margin * 0.5, z = area.z, width = margin, length = area.length },
        rightLoadingTrigger = { x = area.x - halfWidth - gap - margin * 0.5, z = area.z, width = margin, length = area.length },
        rearLoadingTrigger = { x = area.x, z = area.z - halfLength - gap - margin * 0.5, width = area.width, length = margin },
    }
    local start = area.z + halfLength + gap
    local length = math.max(nose or start, start) + margin - start
    boxes.frontLoadingTrigger = { x = area.x, z = start + length * 0.5, width = math.max(area.width, trainWidth or 0),
        length = length }
    return boxes
end

-- The boxes a trailer has now, or would have with pickup on (saDrawArea).
function SaRing.layoutFor(vehicle, area)
    return SaRing.layout(area, SaConfig.PICKUP_MARGIN, SaRing.trainFront(vehicle))
end

-- Everything that decides where the boxes go, as one string: the ring is made again when it changes (the area
-- changed, the train changed, or a change to layout picked up by saReload).
function SaRing.signature(area, layout)
    local parts = { string.format("%.3f %.3f %.3f", area.y, SaConfig.PICKUP_MARGIN, SaConfig.PICKUP_ABOVE) }
    for _, boxName in ipairs(SaRing.BOXES) do
        local spot = layout[boxName]
        parts[#parts + 1] = spot == nil and "-" or string.format("%.3f %.3f %.3f %.3f", spot.x, spot.z, spot.width, spot.length)
    end
    return table.concat(parts, "|")
end

-- Take a trailer's ring off: each box switched off first (removeTrigger), then deleted, then the game may forget the
-- file. When pickup goes off, before the ring is made again, and when the trailer is deleted.
function SaRing.remove(vehicle)
    local spec = SaSpec.get(vehicle)
    local ring = spec ~= nil and spec.ring or nil
    if not ring then
        return
    end
    spec.ring = false
    for node in pairs(ring.boxes or {}) do
        if entityExists(node) then
            removeTrigger(node)
            delete(node)
        end
    end
    if ring.sharedId ~= nil then
        g_i3DManager:releaseSharedI3DFile(ring.sharedId)
    end
    if not ring.failed then
        SaConfig.log("%s: pickup ring off (%d box report(s) in all)", tostring(vehicle:getName()), ring.events)
    end
end

-- Put the ring on a trailer. Returns the ring; ring.failed is set (and the reason logged once) when it could not be
-- made, and the pickup then searches near the trailer instead (SaPickup.candidates) until the layout changes.
function SaRing.create(vehicle, area, layout, signature)
    local name = tostring(vehicle:getName())
    local ring = { vehicle = vehicle, signature = signature, boxes = {}, objects = {}, events = 0, wake = false }
    local file = Utils.getFilename(SaRing.FILE, SaConfig.MOD_DIR)
    local root, sharedId = g_i3DManager:loadSharedI3DFile(file, false, false)
    if root == nil or root == 0 then
        ring.failed = true
        SaConfig.log("%s: pickup ring not made, could not load %s - searching near the trailer instead", name, SaRing.FILE)
        return ring
    end
    ring.sharedId = sharedId
    -- (the engine calls ring:onTrigger(...); it looks SaRing up each time, so saReload picks up changes)
    function ring:onTrigger(triggerId, otherActorId, onEnter, onLeave, onStay, otherShapeId)
        if SaRing.onTrigger ~= nil then
            SaRing.onTrigger(self, triggerId, otherActorId, onEnter, onLeave, onStay, otherShapeId)
        end
    end
    -- how high every box is: from 3 m under the deck (the ground beside a high deck) to 1 m above the highest point
    -- the pickup takes a thing from (PICKUP_ABOVE over the deck), so the boxes see a little more than the pickup takes
    local bottom, top = area.y - 3, area.y + SaConfig.PICKUP_ABOVE + 1
    local cy, height = (bottom + top) * 0.5, top - bottom
    local made = {}
    for _, boxName in ipairs(SaRing.BOXES) do
        local spot = layout[boxName]
        local node = findChild(root, boxName)
        if node == nil then
            SaConfig.log("%s: pickup ring: no %s in %s", name, boxName, SaRing.FILE)
        elseif spot ~= nil then
            -- hung on the trailer (which takes it out of the loaded file), sized and placed, then put into physics. The
            -- cube is 1 m each way and centred on its node, so its scale is its size in metres.
            link(vehicle.rootNode, node)
            setScale(node, spot.width, height, spot.length)
            setTranslation(node, spot.x, cy, spot.z)
            setRotation(node, 0, 0, 0)
            addToPhysics(node)
            addTrigger(node, "onTrigger", ring)
            local side = (boxName:gsub("LoadingTrigger", ""))
            ring.boxes[node] = { side = side, x = spot.x, z = spot.z, width = spot.width, length = spot.length }
            -- the outer bounds of all the boxes, flat, in the trailer's frame (SaPickup.candidates trusts the list
            -- only within them)
            local b = ring.bounds or { minX = math.huge, maxX = -math.huge, minZ = math.huge, maxZ = -math.huge }
            b.minX, b.maxX = math.min(b.minX, spot.x - spot.width * 0.5), math.max(b.maxX, spot.x + spot.width * 0.5)
            b.minZ, b.maxZ = math.min(b.minZ, spot.z - spot.length * 0.5), math.max(b.maxZ, spot.z + spot.length * 0.5)
            ring.bounds = b
            made[#made + 1] = string.format("%s %.1f x %.1f m%s", side, spot.width, spot.length,
                getHasTrigger(node) and "" or " (NOT a trigger)")
        end
    end
    -- everything not hung on the trailer (the group node) must never reach the scene
    delete(root)
    if next(ring.boxes) == nil then
        g_i3DManager:releaseSharedI3DFile(sharedId)
        ring.sharedId, ring.failed = nil, true
        SaConfig.log("%s: pickup ring not made, no boxes found in %s - searching near the trailer instead", name, SaRing.FILE)
        return ring
    end
    SaConfig.log("%s: pickup ring on (%s, %.1f m high)", name, table.concat(made, ", "), height)
    return ring
end

-- Called by the engine when something enters or leaves one of the ring's boxes. Pallets and bales go on the list;
-- each keeps the set of (box, collision shape) pairs it touches, since the engine reports per shape (three for a
-- banana box pallet) and one at a corner can be in two boxes. Out of every box, it comes off the list. Every report
-- is counted, the trailer's own parts and the tractor too: that number shows whether the boxes work at all.
function SaRing.onTrigger(ring, triggerId, otherActorId, onEnter, onLeave, onStay, otherShapeId)
    if not onEnter and not onLeave then
        return
    end
    local vehicle = ring.vehicle
    local spec = vehicle ~= nil and not vehicle.isDeleted and SaSpec.get(vehicle) or nil
    if spec == nil or spec.ring ~= ring then
        return
    end
    ring.events = ring.events + 1
    local object = g_currentMission:getNodeObject(otherActorId)
    if object == nil or not SaLoadObject.isLoadable(object) then
        return
    end
    local entry = ring.objects[object]
    local key = tostring(triggerId) .. ":" .. tostring(otherShapeId)
    if onEnter then
        -- a thing this trailer holds (one at the edge of the deck) is not listed: it is not to be picked up again
        if entry == nil and spec.held[object] ~= nil then
            return
        end
        if entry == nil then
            entry = { touching = {} }
            ring.objects[object] = entry
        end
        entry.touching[key] = true
        -- something loadable has come near: wake the trailer, so a parked one with pickup on loads it too (the base
        -- game's AutoLoader calls raiseActive the same way). SaPickup.update keeps it awake while it has work.
        if spec.pickup and SaLoadObject.isFreeFor(object, vehicle) then
            ring.wake = true
            vehicle:raiseActive()
        end
    elseif entry ~= nil then
        entry.touching[key] = nil
        if next(entry.touching) == nil then
            ring.objects[object] = nil
        end
    end
    if SaConfig.RING_LOG then
        local box = ring.boxes[triggerId]
        local listed, touching = 0, 0
        for _ in pairs(ring.objects) do
            listed = listed + 1
        end
        for _ in pairs(entry ~= nil and entry.touching or {}) do
            touching = touching + 1
        end
        SaConfig.log("%s: ring %s %s: %s (%d shape(s) touching now, %d item(s) listed)", tostring(vehicle:getName()),
            onEnter and "ENTER" or "LEAVE", box ~= nil and box.side or "?", SaLoadObject.nameOf(object), touching, listed)
    end
end

-- The one-time look into the boxes when the ring is made (Surfin, 2026-11-12: with the trailer standing still, pickup only
-- began once the trailer was moved). The engine reports what comes into a trigger box, but a thing already lying
-- still inside a box that has just been made is not reported until something moves. So each box is asked once what
-- it overlaps (overlapBox, the same mask as the box), and every loadable thing found is listed the way the box would
-- have listed it.
function SaRing.seed(vehicle, ring)
    local spec = SaSpec.get(vehicle)
    local found, free = 0, false
    for node in pairs(ring.boxes or {}) do
        if entityExists(node) then
            local x, y, z = getWorldTranslation(node)
            local rx, ry, rz = getWorldRotation(node)
            local sx, sy, sz = getScale(node)
            local probe = {}
            probe.callback = function(_, hitShapeId)
                if hitShapeId ~= 0 then
                    local object = SaArea.objectOfNode(hitShapeId)
                    if object ~= nil and SaLoadObject.isLoadable(object) and not object.isDeleted
                        and spec.held[object] == nil then
                        local entry = ring.objects[object]
                        if entry == nil then
                            entry = { touching = {} }
                            ring.objects[object] = entry
                            found = found + 1
                        end
                        entry.touching[tostring(node) .. ":" .. tostring(hitShapeId)] = true
                        if SaLoadObject.isFreeFor(object, vehicle) then
                            free = true
                        end
                    end
                end
                return true
            end
            -- (the box is a 1 m cube scaled to its size, so its half sizes are half its scale)
            overlapBox(x, y, z, rx, ry, rz, sx * 0.5, sy * 0.5, sz * 0.5, "callback", probe,
                CollisionFlag.VEHICLE + CollisionFlag.DYNAMIC_OBJECT, true, true, false, true)
        end
    end
    if found > 0 then
        SaConfig.log("%s: pickup ring: %d item(s) already lying in the boxes", tostring(vehicle:getName()), found)
    end
    if free and spec.pickup then
        ring.wake = true
        vehicle:raiseActive()
    end
end

-- The ring a trailer should have now: made when there is none, made again when its layout changed. Returns nil when
-- the trailer has no loading area or the ring could not be made.
function SaRing.ensure(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not spec.area or not vehicle.isServer then
        return nil
    end
    local layout = SaRing.layoutFor(vehicle, spec.area)
    local signature = SaRing.signature(spec.area, layout)
    local ring = spec.ring
    if ring and ring.signature ~= signature then
        SaRing.remove(vehicle)
        ring = false
    end
    if not ring then
        ring = SaRing.create(vehicle, spec.area, layout, signature)
        spec.ring = ring
        if not ring.failed then
            SaRing.seed(vehicle, ring)
        end
    end
    if ring.failed then
        return nil
    end
    return ring
end

-- What the pickup looks through: the things the boxes report as touching them, less any that have been deleted.
-- Returns the list (nil when the trailer has no working ring).
function SaRing.source(vehicle)
    local ring = SaRing.ensure(vehicle)
    if ring == nil then
        return nil
    end
    local list = {}
    for object, entry in pairs(ring.objects) do
        local node = not object.isDeleted and SaLoadObject.nodeOf(object) or nil
        if node == nil or not entityExists(node) then
            if SaConfig.RING_LOG then
                SaConfig.log("%s: ring: %s taken off the list (%s)", tostring(vehicle:getName()), SaLoadObject.nameOf(object),
                    object.isDeleted and "deleted" or "its node is gone")
            end
            ring.objects[object] = nil
        elseif next(entry.touching) ~= nil then
            list[#list + 1] = object
        end
    end
    return list
end
