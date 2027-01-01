-- Simple Autoload: where the next thing goes on the deck (BUILD_PLAN step 4; our first version's RectStack).
--
-- This file calls no game function, so plain Lua can run it outside the game (the offline tests do). Drawing the
-- stack needs the game and is in dev\SaDev.lua.
--
-- The deck is a flat rectangle, width across (x) and length along (z), 0, 0 at its rear corner on the -x side (the
-- corner SaArea.levelPlace gives). Each thing held is a rectangle on it: where it stands (x, z), its size, the height
-- of its base above the deck, the height of the surface a thing above it rests on (its top: base plus its stack step),
-- its kind, and its layer (1 when it stands on the deck, 2 when it rests on a layer 1 thing, and so on).
--
-- The rules a new thing follows, the way a person would stack a trailer neatly:
--  * a row holds one kind, all turned the same way, side by side across the deck; a different kind starts a new row
--    after the last one, so the rows line up and every row is as deep as its things;
--  * a layer is filled before the next one is started (the lowest layer that has a place wins), and inside a layer
--    the rows run from the start of the deck, right side first;
--  * a place that is left in a row of the same kind is filled before a new row is started;
--  * a thing rests on the highest surface under it and is only put where its corners and middle are all on a
--    surface within a few centimetres of that (nothing hangs over a gap);
--  * an odd-shaped pallet (a bathtub, see SaLoadObject.shapeOf) has no flat top: only a pallet of its own kind is
--    put on it (bathtubs on bathtubs), and while flat pallets are about it is only put on top of something, never on
--    the deck.
--  * round bales lying on their side go in the groove between two below them (findGroovePosition).
--
-- From our first version, unchanged (only RectStack became SaStack): new, reset, setForeign, add, findGroovePosition,
-- surfaceAt, rowAllows, findRowPosition, and the helpers topFor, slotGroove, slotSolidTop, sortedUnique.

SaStack = SaStack or {}
SaStack.__index = SaStack

SaStack.GAP = 0.01 -- space left between two things
local STACK_GAP = SaStack.GAP
local STACK_EPS = 0.002
-- (step 7: the unload's settleGroup uses the same numbers)
SaStack.EPS = STACK_EPS

-- The extra space between round bales lying on their side (SaConfig.BALE_GAP). Read each time, not kept in a local
-- like STACK_GAP, so the test switch saBaleGap works while the game runs; 0 when SaConfig is not loaded.
local function baleGap()
    return (SaConfig ~= nil and SaConfig.BALE_GAP) or 0
end

function SaStack.new(width, length)
    return setmetatable({ width = width, length = length, rects = {}, failed = {} }, SaStack)
end

-- Forgets the things the mod holds; the ones it does not hold (see setForeign) stay.
function SaStack:reset()
    local kept = {}
    for _, rect in ipairs(self.rects) do
        if rect.foreign then
            kept[#kept + 1] = rect
        end
    end
    self.rects = kept
    self.failed = {}
end

-- Things that stand on the deck but are not held by the mod (strapped with the belts, put there by hand, loaded by
-- something else): they take up room like any other. list holds { x, z, width, length, base, top, kind, rough },
-- with x, z the corner of a box around the thing in the loading area's coordinates. Replaces the earlier list.
-- (Used from step 5, which finds them.)
function SaStack:setForeign(list)
    local own = {}
    for _, rect in ipairs(self.rects) do
        if not rect.foreign then
            own[#own + 1] = rect
        end
    end
    self.rects = own
    table.sort(list, function(a, b)
        return a.base < b.base
    end)
    for _, item in ipairs(list) do
        -- its layer: one above the highest layer of what it stands on
        local layer = 1
        for _, rect in ipairs(self.rects) do
            if item.x < rect.x1 and item.x + item.width > rect.x0 and item.z < rect.z1 and item.z + item.length > rect.z0
                and rect.top <= item.base + 0.1 and rect.layer + 1 > layer then
                layer = rect.layer + 1
            end
        end
        self:add(item.x, item.z, item.width, item.length, item.base, item.top, item.kind, item.rough, layer, item.solidTop)
        self.rects[#self.rects].foreign = true
    end
    self.failed = {}
end

-- top: the surface a thing of the same kind rests on (base plus the stack step; pallets that nest, like Hand Pick &
-- Prune's buckets, sink into each other). solidTop: the surface any other kind rests on (base plus the box height
-- from the XML, plus the gap); nil means the same as top. kind: what the row it stands in is made of. rough: the
-- thing is odd-shaped and only things of its own kind may rest on it. layer: 1 on the deck, 2 on a layer 1 thing and
-- so on.
-- groove: for a round bale lying on its side, { dir = "x" or "z", d = its diameter }: dir is the way its neighbours
-- sit (across its axis), so the groove between it and the next one runs along its axis (see findGroovePosition).
function SaStack:add(x, z, width, length, base, top, kind, rough, layer, solidTop, groove)
    self.rects[#self.rects + 1] = { x0 = x, x1 = x + width, z0 = z, z1 = z + length, base = base,
        top = top, solidTop = math.max(solidTop or top, top), kind = kind, rough = rough or false,
        layer = layer or 1, groove = groove }
    self.failed = {}
end

-- Round bales lying on their side are stacked the way they are on a real trailer: each one in the groove between two
-- below it, so the load becomes a pyramid. The two below are the same size as each other (same kind); the one on top
-- may be any size (a smaller bale made before the baler was changed goes in a groove of bigger ones). With the two
-- below of diameter dl and middles c apart, a bale of diameter d touching both has its middle
-- sqrt(((dl + d) / 2)^2 - (c / 2)^2) above theirs, half way between them (0.87 d higher when all are the same size and
-- touch). Returns x, z, base and layer of the lowest free groove (then nearest the start of the deck, then the right
-- side), or nil. dir and d as in SaStack:add; kind is unused (any lying round bale may go in a groove).
-- (2026-12-16: the bale on top is kept BALE_GAP clear of each one below, as circles: its middle is (dl + d) / 2 +
-- BALE_GAP from theirs. Two below may be up to GROOVE_GAP + BALE_GAP apart, as the rows on the deck now are.)
local GROOVE_GAP = 0.06
function SaStack:findGroovePosition(width, length, height, maxHeight, kind, dir, d)
    local rects = self.rects
    local gap = baleGap()
    local best
    for i = 1, #rects do
        local a = rects[i]
        if a.groove ~= nil and a.groove.dir == dir then
            for j = 1, #rects do
                local b = rects[j]
                if j ~= i and b.kind == a.kind and b.groove ~= nil and b.groove.dir == dir and b.layer == a.layer
                    and math.abs(b.base - a.base) < 0.02 then
                    -- b right next to a (after it) along dir, both covering the same span along the axis
                    local x, z, c
                    -- (along the axis the bale on top is centred on the two below)
                    if dir == "x" then
                        if math.abs(b.z0 - a.z0) < 0.02 and math.abs(b.z1 - a.z1) < 0.02 and b.x0 >= a.x1 - 0.02
                            and b.x0 - a.x1 <= GROOVE_GAP + gap then
                            c = (b.x0 + b.x1) * 0.5 - (a.x0 + a.x1) * 0.5
                            x, z = (a.x0 + a.x1) * 0.5 + c * 0.5 - width * 0.5, (a.z0 + a.z1) * 0.5 - length * 0.5
                        end
                    elseif math.abs(b.x0 - a.x0) < 0.02 and math.abs(b.x1 - a.x1) < 0.02 and b.z0 >= a.z1 - 0.02
                        and b.z0 - a.z1 <= GROOVE_GAP + gap then
                        c = (b.z0 + b.z1) * 0.5 - (a.z0 + a.z1) * 0.5
                        x, z = (a.x0 + a.x1) * 0.5 - width * 0.5, (a.z0 + a.z1) * 0.5 + c * 0.5 - length * 0.5
                    end
                    if c ~= nil then
                        local dl = a.groove.d
                        local reach = (dl + d) * 0.5 + gap
                        local base = a.base + dl * 0.5 + math.sqrt(math.max(reach * reach - c * c * 0.25, 0)) - d * 0.5
                        local layer = a.layer + 1
                        local better = best == nil or layer < best.layer
                            or (layer == best.layer and (z < best.z - 0.001 or (math.abs(z - best.z) <= 0.001 and x > best.x)))
                        if better and x >= -STACK_EPS and z >= -STACK_EPS and x + width <= self.width + STACK_EPS
                            and z + length <= self.length + STACK_EPS and base + height <= maxHeight + STACK_EPS then
                            -- nothing else where it would be (another bale already in this groove, or anything above)
                            local blocked = false
                            for k = 1, #rects do
                                local r = rects[k]
                                if r ~= a and r ~= b and x < r.x1 - STACK_EPS and x + width > r.x0 + STACK_EPS
                                    and z < r.z1 - STACK_EPS and z + length > r.z0 + STACK_EPS
                                    and r.base < base + height - STACK_EPS and r.top > base + STACK_EPS then
                                    blocked = true
                                    break
                                end
                            end
                            if not blocked then
                                best = { x = x, z = z, base = base, layer = layer }
                            end
                        end
                    end
                end
            end
        end
    end
    if best == nil then
        return nil
    end
    return best.x, best.z, best.base, best.layer
end

-- The top of a rect as a thing of this kind meets it: the nesting step only for its own kind.
local function topFor(rect, kind)
    if rect.kind == kind then
        return rect.top
    end
    return rect.solidTop or rect.top
end

-- (step 7: public, for SaUnload.settleGroup)
SaStack.topFor = topFor

-- The groove (see SaStack:add) of a held round bale lying on its side, from its slot: its height is its diameter,
-- and a turned one (axis across the trailer) has its neighbours along z. nil for anything else.
-- (From our first version; the slot's turn about the up axis is slot.ry here, the old slot.yaw.)
function SaStack.slotGroove(slot)
    if slot.rough and slot.kind ~= nil and string.find(slot.kind, "(on its side)", 1, true) ~= nil and (slot.height or 0) > 0 then
        return { dir = (slot.ry or slot.yaw or 0) ~= 0 and "z" or "x", d = slot.height }
    end
    return nil
end

-- A held thing's solid top (see SaStack:add); slots without it work it out from their height.
function SaStack.slotSolidTop(slot)
    if slot.solidTop ~= nil then
        return slot.solidTop
    end
    if slot.height ~= nil then
        return (slot.base or 0) + slot.height + STACK_GAP
    end
    return nil
end

-- The highest top surface at a point that a thing of this kind can rest on (0 where there is only the deck). An
-- odd-shaped thing only carries things of its own kind, so for any other kind it is no surface. The margin is a
-- little more than the gap left between two things, so a point over that gap still counts as resting on them.
local SURFACE_MARGIN = 0.015
function SaStack:surfaceAt(x, z, kind)
    local top = 0
    for _, rect in ipairs(self.rects) do
        if (not rect.rough or rect.kind == kind) and x >= rect.x0 - SURFACE_MARGIN and x <= rect.x1 + SURFACE_MARGIN and z >= rect.z0 - SURFACE_MARGIN
            and z <= rect.z1 + SURFACE_MARGIN and topFor(rect, kind) > top then
            top = topFor(rect, kind)
        end
    end
    return top
end

local function sortedUnique(values, descending)
    table.sort(values, function(a, b)
        if descending then
            return a > b
        end
        return a < b
    end)
    local result = {}
    for _, value in ipairs(values) do
        if #result == 0 or math.abs(value - result[#result]) > 0.001 then
            result[#result + 1] = value
        end
    end
    return result
end

-- Whether a thing of this kind and depth may start at z in this layer: it joins a row of the same kind and depth
-- that is already there (a place left in it), or it starts a new row after the last row of the layer.
function SaStack:rowAllows(kind, z, depth, layer)
    local layerEnd = 0
    for _, rect in ipairs(self.rects) do
        if rect.layer == layer and rect.z1 > layerEnd then
            layerEnd = rect.z1
        end
    end
    for _, rect in ipairs(self.rects) do
        if rect.layer == layer and rect.kind == kind and math.abs(rect.z0 - z) <= 0.02
            and math.abs((rect.z1 - rect.z0) - depth) <= 0.02 then
            return true
        end
    end
    return z >= layerEnd - 0.02
end

-- (2026-12-16) Whether a lying round bale at x, z (resting at base, this tall) would be closer than SaStack.GAP + gap to
-- another lying round bale beside it, along the way that one rolls (its groove dir). A candidate lined up with some
-- other thing can land inside that space, so it is checked, not only left out of the candidates. Things it overlaps
-- seen from above (under or over it) are not beside it.
local function tooCloseToLying(rects, x, z, width, length, base, height, gap)
    local need = STACK_GAP + gap - 0.001
    for i = 1, #rects do
        local r = rects[i]
        if r.groove ~= nil and r.base < base + height - STACK_EPS and r.top > base + STACK_EPS then
            local apart
            if r.groove.dir == "z" and x < r.x1 - STACK_EPS and x + width > r.x0 + STACK_EPS then
                apart = math.max(z - r.z1, r.z0 - (z + length))
            elseif r.groove.dir == "x" and z < r.z1 - STACK_EPS and z + length > r.z0 + STACK_EPS then
                apart = math.max(x - r.x1, r.x0 - (x + width))
            end
            if apart ~= nil and apart > -STACK_EPS and apart < need then
                return true
            end
        end
    end
    return false
end

-- Where a thing of this size (width across, length along, height) goes: returns x, z, its base height, and its layer,
-- or nil if there is no room. kind and rough as in add; keepOffDeck is true for an odd-shaped pallet that must not
-- go on the deck. supportTolerance is how much lower than its resting height the surface under any of its corners or
-- its middle may be. maxHeight is the top of the load space.
-- grooveOnly: a round bale lying on its side, which never rests straight on top of another lying round bale (it goes in
-- the groove between two instead, findGroovePosition).
-- (Fixed in step 4: the key of the "no room" memory now includes maxHeight. Without it, the second question SaHold.load
-- asks - would it fit with no height limit? - got the first answer back, so "the load height is reached" was never said.)
function SaStack:findRowPosition(width, length, height, maxHeight, supportTolerance, kind, rough, keepOffDeck, grooveOnly)
    local key = string.format("%.3f:%.3f:%.3f:%.3f:%s:%s:%s:%s:%.3f", width, length, height, maxHeight, tostring(kind), tostring(rough),
        tostring(keepOffDeck), tostring(grooveOnly), grooveOnly and baleGap() or 0)
    if self.failed[key] then
        return nil, nil, nil, nil
    end
    local maxX, maxZ = self.width - width, self.length - length
    if maxX < -STACK_EPS or maxZ < -STACK_EPS or height > maxHeight + STACK_EPS then
        self.failed[key] = true
        return nil, nil, nil, nil
    end
    -- where a thing can start: against the edges of the deck, or touching or lined up with a thing there
    -- (2026-12-16: a lying round bale next to another one keeps BALE_GAP more, along the way that one rolls)
    local gap = grooveOnly and baleGap() or 0
    local zs, xs = { 0 }, { maxX, 0 }
    for _, rect in ipairs(self.rects) do
        local rolls = gap > 0 and rect.groove ~= nil
        local gapZ = (rolls and rect.groove.dir == "z") and STACK_GAP + gap or STACK_GAP
        local gapX = (rolls and rect.groove.dir == "x") and STACK_GAP + gap or STACK_GAP
        zs[#zs + 1] = rect.z1 + gapZ
        zs[#zs + 1] = rect.z0 - length - gapZ
        zs[#zs + 1] = rect.z0
        zs[#zs + 1] = rect.z1 - length
        xs[#xs + 1] = rect.x0 - width - gapX
        xs[#xs + 1] = rect.x1 + gapX
        xs[#xs + 1] = rect.x0
        xs[#xs + 1] = rect.x1 - width
    end
    local validZ, validX = {}, {}
    for _, z in ipairs(zs) do
        if z >= -STACK_EPS and z <= maxZ + STACK_EPS then
            validZ[#validZ + 1] = math.max(math.min(z, maxZ), 0)
        end
    end
    for _, x in ipairs(xs) do
        if x >= -STACK_EPS and x <= maxX + STACK_EPS then
            validX[#validX + 1] = math.max(math.min(x, maxX), 0)
        end
    end
    validZ, validX = sortedUnique(validZ, false), sortedUnique(validX, true)
    local rects = self.rects
    local bestX, bestZ, bestBase, bestLayer
    for _, z in ipairs(validZ) do
        for _, x in ipairs(validX) do
            -- it rests on the highest top below its rectangle, and stands one layer above the highest layer there
            local base, layerBelow, onOddShape = 0, 0, false
            for i = 1, #rects do
                local rect = rects[i]
                if x < rect.x1 - STACK_EPS and x + width > rect.x0 + STACK_EPS
                    and z < rect.z1 - STACK_EPS and z + length > rect.z0 + STACK_EPS then
                    if rect.rough and (rect.kind ~= kind or (grooveOnly and rect.groove ~= nil)) then
                        onOddShape = true
                        break
                    end
                    if topFor(rect, kind) > base then
                        base = topFor(rect, kind)
                    end
                    if rect.layer > layerBelow then
                        layerBelow = rect.layer
                    end
                end
            end
            local layer = layerBelow + 1
            -- the lowest layer first, then the nearest to the start of the deck, then the right side: a candidate
            -- only has to beat the best found so far
            local promising = bestLayer == nil or layer < bestLayer
                or (layer == bestLayer and (z < bestZ - 0.001 or (math.abs(z - bestZ) <= 0.001 and x > bestX)))
            if promising and not onOddShape and base + height <= maxHeight + STACK_EPS
                and not (rough and keepOffDeck and layer == 1) and self:rowAllows(kind, z, length, layer)
                and not (gap > 0 and tooCloseToLying(rects, x, z, width, length, base, height, gap)) then
                local supported = true
                if base > 0 then
                    -- the corners are tested a little inside the thing, so one standing next to it does not count
                    local inset = math.min(0.04, width * 0.25, length * 0.25)
                    for _, point in ipairs({ { x + inset, z + inset }, { x + width - inset, z + inset },
                        { x + inset, z + length - inset }, { x + width - inset, z + length - inset },
                        { x + width * 0.5, z + length * 0.5 } }) do
                        if base - self:surfaceAt(point[1], point[2], kind) > supportTolerance then
                            supported = false
                            break
                        end
                    end
                end
                if supported then
                    bestX, bestZ, bestBase, bestLayer = x, z, base, layer
                end
            end
        end
    end
    if bestX == nil then
        self.failed[key] = true
        return nil, nil, nil, nil
    end
    return bestX, bestZ, bestBase, bestLayer
end
