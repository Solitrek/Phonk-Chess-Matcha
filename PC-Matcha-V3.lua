-- Stockfish arrow for Phonk Chess (Matcha)
-- Friend-match compatibility patch: analyzes an active match with a valid PlayerSide.
-- Requires the same ForkStudy board hierarchy and turn attributes as the original.
-- Remote Stockfish/Kiri requests still require internet; this is not an offline engine.
-- Auto play remains OFF by default (F6). Use in agreed private matches only.
-- Auto replay (OFF by default) restarts confirmed bot rounds only, once per round.
-- Main > Auto replay. F8 binds the visible restart button under the cursor.
-- Run before the bot round ends; keep Roblox focused and close Kiri with End.
-- Engine: https://stockfish.online (only the board position is sent).
-- Needs "Allow Unsafe LuaU" for memory_read (read only, used to skip hidden pieces).
-- Menu: Kiri (https://github.com/kurx3/kiri, MIT). End shows or hides it.
-- Stop: Settings > Unload, or run  _G.SFArrow.stop()

if _G.SFArrow and _G.SFArrow.stop then pcall(_G.SFArrow.stop) end
if UI and UI.RemoveTab then pcall(UI.RemoveTab, "Chess") end   -- menu from older versions

local POLL = 0.12
local API = "https://stockfish.online/api/s/v2.php?fen=%s&depth=%d"
-- Pinned to a commit that was read through, so later changes to Kiri can't alter this script.
local KIRI = "https://raw.githubusercontent.com/kurx3/kiri/a956059479793f04d3af676dc3bd2b28a2b3344d/kiri.lua"

local cfg = { on = true, info = true, auto = false, replay = false, replayDelay = 3, human = true, think = 2.5, elo = 3000, rook = false, risk = 1.5, color = Color3.fromRGB(60, 220, 90) }
local Http = game:GetService("HttpService")
local lp = game:GetService("Players").LocalPlayer
local floor, abs, max, min = math.floor, math.abs, math.max, math.min
local running = true

---------------------------------------------------------------------
-- Chess rules. Squares 0..63 (a1 = 0, h8 = 63). White > 0, black < 0.
---------------------------------------------------------------------
local P, N, B, R, Q, K = 1, 2, 3, 4, 5, 6
local TYPE = { p = P, n = N, b = B, r = R, q = Q, k = K }
local CHAR = { "p", "n", "b", "r", "q", "k" }
local VALUE = { 1, 3, 3.2, 5, 9, 100 }
local KNIGHT = { {1,2}, {2,1}, {2,-1}, {1,-2}, {-1,-2}, {-2,-1}, {-2,1}, {-1,2} }
local DIAG = { {1,1}, {1,-1}, {-1,1}, {-1,-1} }
local STRAIGHT = { {1,0}, {-1,0}, {0,1}, {0,-1} }
local ALL = { {1,1}, {1,-1}, {-1,1}, {-1,-1}, {1,0}, {-1,0}, {0,1}, {0,-1} }

local function sqName(i) return string.char(97 + i % 8) .. (floor(i / 8) + 1) end
local function sqIndex(s) return (s:byte(1) - 97) + (s:byte(2) - 49) * 8 end
local function inside(f, r) return f >= 0 and f < 8 and r >= 0 and r < 8 end

local function attacked(b, sq, by)
    local f, r = sq % 8, floor(sq / 8)
    for df = -1, 1, 2 do
        if inside(f + df, r - by) and b[(r - by) * 8 + f + df] == by * P then return true end
    end
    for _, d in ipairs(KNIGHT) do
        if inside(f + d[1], r + d[2]) and b[(r + d[2]) * 8 + f + d[1]] == by * N then return true end
    end
    for i, d in ipairs(ALL) do
        local x, y, dist = f + d[1], r + d[2], 1
        while inside(x, y) do
            local p = b[y * 8 + x] * by
            if p ~= 0 then
                if p == Q or (p == K and dist == 1) or (i <= 4 and p == B) or (i > 4 and p == R) then return true end
                break
            end
            x, y, dist = x + d[1], y + d[2], dist + 1
        end
    end
    return false
end

local function findKing(b, side)
    for i = 0, 63 do if b[i] == side * K then return i end end
end

local function pseudo(pos)
    local b, side, out = pos.b, pos.side, {}
    local function add(from, to, extra)
        local m = extra or {}
        m.from, m.to = from, to
        out[#out + 1] = m
    end
    local function addPawn(from, to, ep)
        local rank = floor(to / 8)
        if rank == 0 or rank == 7 then
            for _, t in ipairs({ Q, R, B, N }) do add(from, to, { promo = t }) end
        else
            add(from, to, ep and { ep = ep } or nil)
        end
    end
    for from = 0, 63 do
        local p = b[from] * side
        if p > 0 then
            local f, r = from % 8, floor(from / 8)
            if p == P then
                local one = from + 8 * side
                if inside(f, r + side) and b[one] == 0 then
                    addPawn(from, one)
                    if r == (side == 1 and 1 or 6) and b[one + 8 * side] == 0 then add(from, one + 8 * side, { double = true }) end
                end
                for df = -1, 1, 2 do
                    if inside(f + df, r + side) then
                        local to = one + df
                        if b[to] * side < 0 then addPawn(from, to)
                        elseif to == pos.ep then addPawn(from, to, to - 8 * side) end
                    end
                end
            elseif p == N or p == K then
                for _, d in ipairs(p == N and KNIGHT or ALL) do
                    local x, y = f + d[1], r + d[2]
                    if inside(x, y) and b[y * 8 + x] * side <= 0 then add(from, y * 8 + x) end
                end
            else
                for _, d in ipairs(p == B and DIAG or p == R and STRAIGHT or ALL) do
                    local x, y = f + d[1], r + d[2]
                    while inside(x, y) do
                        local t = b[y * 8 + x] * side
                        if t > 0 then break end
                        add(from, y * 8 + x)
                        if t < 0 then break end
                        x, y = x + d[1], y + d[2]
                    end
                end
            end
        end
    end
    local home = side == 1 and 4 or 60
    if b[home] == side * K and not attacked(b, home, -side) then
        if pos.rights[side == 1 and "K" or "k"] and b[home + 3] == side * R and b[home + 1] == 0 and b[home + 2] == 0
            and not attacked(b, home + 1, -side) then
            add(home, home + 2, { rookFrom = home + 3, rookTo = home + 1 })
        end
        if pos.rights[side == 1 and "Q" or "q"] and b[home - 4] == side * R and b[home - 1] == 0 and b[home - 2] == 0
            and b[home - 3] == 0 and not attacked(b, home - 1, -side) then
            add(home, home - 2, { rookFrom = home - 4, rookTo = home - 1 })
        end
    end
    return out
end

local ROOK_RIGHT = { [0] = "Q", [7] = "K", [56] = "q", [63] = "k" }

local function play(pos, m)
    local b, side = {}, pos.side
    for i = 0, 63 do b[i] = pos.b[i] end
    b[m.to] = m.promo and side * m.promo or b[m.from]
    b[m.from] = 0
    if m.ep then b[m.ep] = 0 end
    if m.rookFrom then b[m.rookTo], b[m.rookFrom] = b[m.rookFrom], 0 end
    local rights = { K = pos.rights.K, Q = pos.rights.Q, k = pos.rights.k, q = pos.rights.q }
    if m.from == 4 then rights.K, rights.Q = nil, nil end
    if m.from == 60 then rights.k, rights.q = nil, nil end
    if ROOK_RIGHT[m.from] then rights[ROOK_RIGHT[m.from]] = nil end
    if ROOK_RIGHT[m.to] then rights[ROOK_RIGHT[m.to]] = nil end
    return { b = b, side = -side, rights = rights, ep = m.double and (m.from + m.to) / 2 or nil }
end

local function legal(pos)
    local out = {}
    for _, m in ipairs(pseudo(pos)) do
        local after = play(pos, m)
        local king = findKing(after.b, pos.side)
        if king and not attacked(after.b, king, -pos.side) then
            m.after = after
            out[#out + 1] = m
        end
    end
    return out
end

local function toFen(pos, ply)
    local rows = {}
    for r = 7, 0, -1 do
        local row, gap = "", 0
        for f = 0, 7 do
            local p = pos.b[r * 8 + f]
            if p == 0 then gap = gap + 1
            else
                if gap > 0 then row, gap = row .. gap, 0 end
                row = row .. (p > 0 and CHAR[p]:upper() or CHAR[-p])
            end
        end
        rows[#rows + 1] = gap > 0 and row .. gap or row
    end
    local c = ""
    for _, k in ipairs({ "K", "Q", "k", "q" }) do if pos.rights[k] then c = c .. k end end
    return table.concat(rows, "/") .. (pos.side == 1 and " w " or " b ") .. (c == "" and "-" or c) .. " "
        .. (pos.ep and sqName(pos.ep) or "-") .. " 0 " .. (floor((ply or 0) / 2) + 1)
end

---------------------------------------------------------------------
-- Elo. The website only takes a search depth, so the rating is an
-- approximation: depth scales with Elo, and below 1900 some picks are
-- replaced by a shallow, noisy "human" move.
---------------------------------------------------------------------
local function depthFor(elo) return max(1, min(15, floor(1.5 + (elo - 800) / 2200 * 14))) end
local function slipChance(elo) return max(0, min(1, (1900 - elo) / 1500)) * 0.8 end

-- The most material the opponent can win with one capture (rough, no long exchanges).
local function exposed(after, me)
    local b, worst = after.b, 0
    for _, reply in ipairs(pseudo(after)) do
        local victim = abs(b[reply.to])
        if victim > 0 and victim < K then
            local loss = VALUE[victim]
            if loss > worst then
                if attacked(b, reply.to, me) then loss = loss - VALUE[abs(b[reply.from])] end
                worst = max(worst, loss)
            end
        end
    end
    return worst
end

local function humanMove(pos, moves, elo)
    local noise = 0.4 + max(0, 1900 - elo) / 600
    local best, bestScore
    for i, m in ipairs(moves) do
        local score = m.ep and 1 or VALUE[abs(pos.b[m.to])] or 0
        if m.promo then score = score + VALUE[m.promo] - 1 end
        local worst = exposed(m.after, pos.side)
        local f, r = m.to % 8, floor(m.to / 8)
        score = score - worst + (3.5 - max(abs(f - 3.5), abs(r - 3.5))) * 0.1 + (math.random() - 0.5) * 2 * noise
        if m.rookFrom then score = score + 0.6 end
        if not bestScore or score > bestScore then best, bestScore = m, score end
        if i % 6 == 0 then task.wait() end
    end
    return best
end

-- The site is free and refuses more than about 6 quick requests, so stay under
-- that (5 per 12 seconds), back off if it ever says no, and remember answers.
local LIMIT, WINDOW, REST = 5, 12, 12
local sent, pausedUntil, known, knownCount = {}, 0, {}, 0

local function secondsUntilFree()
    local now = tick()
    while sent[1] and now - sent[1] > WINDOW do table.remove(sent, 1) end
    return max(pausedUntil - now, #sent >= LIMIT and sent[1] + WINDOW - now or 0, 0)
end

-- patience: give up instead of waiting longer than this many seconds for a free slot.
local function askStockfish(fen, depth, patience, isCurrent)
    local function cancelled()
        return not running or (isCurrent and not isCurrent())
    end
    if cancelled() then return nil, "cancelled" end
    local url = string.format(API, (fen:gsub(" ", "%%20")), depth)
    local hit = known[url]
    if hit then return hit[1], nil, hit[2], hit[3] end
    if patience and secondsUntilFree() > patience then return nil, "no free slot" end
    while secondsUntilFree() > 0 do
        if cancelled() then return nil, "cancelled" end
        task.wait(0.1)
    end
    if cancelled() then return nil, "cancelled" end
    sent[#sent + 1] = tick()
    local ok, body = pcall(httpget, url)
    if cancelled() then return nil, "cancelled" end
    if not ok or type(body) ~= "string" then return nil, "no connection" end
    if body:find("error code: 1015", 1, true) then
        pausedUntil = tick() + REST
        return nil, "site is busy"
    end
    local ok2, data = pcall(function() return Http:JSONDecode(body) end)
    if not ok2 or type(data) ~= "table" then return nil, "bad reply" end
    local move = type(data.bestmove) == "string" and data.bestmove:match("bestmove%s+(%l%d%l%d%l?)")
    if not move then return nil, tostring(data.data or data.error or "no move") end
    if knownCount > 300 then known, knownCount = {}, 0 end
    known[url], knownCount = { move, tonumber(data.mate), tonumber(data.evaluation) }, knownCount + 1
    return move, nil, tonumber(data.mate), tonumber(data.evaluation)
end

---------------------------------------------------------------------
-- Rook sacrifice mode. Finds moves that offer a rook, or build an attack
-- for one, then has Stockfish check the most promising. cfg.risk is how
-- many pawns of evaluation it may give up compared with the best move.
---------------------------------------------------------------------
local function distance(a, b)
    return max(abs(a % 8 - b % 8), abs(floor(a / 8) - floor(b / 8)))
end

-- How much of a rook the opponent can win right now, and on which square.
local function rookOffered(after, me)
    local most, where = 0, nil
    for _, reply in ipairs(legal(after)) do
        if after.b[reply.to] == me * R then
            local net = VALUE[R]
            if attacked(reply.after.b, reply.to, me) then net = net - VALUE[abs(after.b[reply.from])] end
            if net > most then most, where = net, reply.to end
        end
    end
    return most, where
end

-- 1 for a rook given up at the enemy king, 0.6 elsewhere, nil if it is no sacrifice. Also its cost.
local function sacrifice(pos, m)
    local me, gained = pos.side, m.ep and 1 or VALUE[abs(pos.b[m.to])] or 0
    local lost, where = rookOffered(m.after, me)
    if lost - gained < 1.5 then return nil end
    local king = findKing(m.after.b, -me)
    return (distance(where, king) <= 2 or attacked(m.after.b, king, me)) and 1 or 0.6, lost - gained
end

-- Pressure on the enemy king, in rough pawns.
local function pressure(b, me)
    local king = findKing(b, -me)
    local score, shield = 0, 0
    for sq = 0, 63 do
        local p, d = b[sq] * me, distance(sq, king)
        if d <= 1 then
            if p == -P then shield = shield + 1 end
            if attacked(b, sq, me) then score = score + 0.12 end
        end
        if p == R or p == Q then
            if abs(sq % 8 - king % 8) <= 1 then
                local open, ahead = true, sq + 8 * me
                while ahead >= 0 and ahead <= 63 do
                    if b[ahead] == me * P then open = false break end
                    ahead = ahead + 8 * me
                end
                if open then score = score + 0.3 end
            end
            local rank = me == 1 and floor(sq / 8) or 7 - floor(sq / 8)
            if p == R and rank >= 2 then score = score + (rank == 6 and 0.25 or 0.2) end      -- lifted rook
        end
        if p == P and abs(sq % 8 - king % 8) <= 1 and king % 8 ~= 3 and king % 8 ~= 4 then      -- pawn storm
            score = score + 0.08 * ((me == 1 and floor(sq / 8) or 7 - floor(sq / 8)) - 1)
        end
        if (p == Q or p == N or p == B) and d <= 3 then score = score + 0.2 end
    end
    return score + (3 - min(3, shield)) * 0.12
end

-- Would a rook sacrifice at the king be possible next move?
local function threatens(after, me)
    if attacked(after.b, findKing(after.b, -me), me) then return false end
    local again = { b = after.b, side = me, rights = after.rights }
    for _, m in ipairs(legal(again)) do
        if after.b[m.from] == me * R and sacrifice(again, m) == 1 then return true end
    end
    return false
end

local function myEval(side, mate, eval)
    if mate then return (mate > 0 and 1 or -1) * side * (100 - min(50, abs(mate))) end
    return eval and eval * side
end

local function rookMove(pos, moves, base, baseEval, ply, depth, risk, stillWanted)
    local me, sacs, builds = pos.side, {}, {}
    local before, baseKind, baseWant = pressure(pos.b, me), nil, 0
    for i, m in ipairs(moves) do
        local power, cost = sacrifice(pos, m)
        local want
        if power then want = risk * power + 0.3
        else
            want = (pressure(m.after.b, me) - before) * (0.7 + risk * 0.7)
            local gained = m.ep and 1 or VALUE[abs(pos.b[m.to])] or 0
            local loss = exposed(m.after, me) - gained
            if loss > 0.5 then want = want - loss end      -- just hangs something
        end
        local item = { m = m, kind = power and "sac" or "build", want = want, order = want - (cost or 0) * 0.2 }
        if m == base then baseKind, baseWant = item.kind, item.want
        elseif power then sacs[#sacs + 1] = item
        else builds[#builds + 1] = item end
        if i % 5 == 0 then task.wait() end
    end
    local function byWant(x, y) return x.want > y.want end
    table.sort(sacs, function(x, y) return x.order > y.order end)      -- cheapest first
    table.sort(builds, byWant)
    for i = 1, min(6, #builds) do
        if threatens(builds[i].m.after, me) then builds[i].want = builds[i].want + 0.3 * risk end
        task.wait()
    end
    table.sort(builds, byWant)
    if baseKind == "build" then baseWant = min(risk * 0.6, max(0, baseWant + (threatens(base.after, me) and 0.3 * risk or 0))) end

    -- Never drift: each move may cost up to "risk", but not take an even game below -risk.
    local limit = max(baseEval - risk, min(baseEval, -risk))
    local best, bestScore, kind = base, baseEval + baseWant, baseKind
    local refused = false
    local function try(item)
        if refused then return end
        local eval
        if #legal(item.m.after) == 0 then
            eval = attacked(item.m.after.b, findKing(item.m.after.b, -me), me) and 100 or 0
        else
            task.wait(0.03)
            if not stillWanted() then return end
            local found, _, mate, score = askStockfish(toFen(item.m.after, ply + 1), min(depth, 12), 2, stillWanted)
            refused = not found
            eval = myEval(me, mate, score)
        end
        if eval and eval >= limit then
            local want = item.kind == "sac" and item.want or min(risk * 0.6, item.want)
            if eval + want > bestScore then best, bestScore, kind = item.m, eval + want, item.kind end
        end
    end
    for i = 1, min(2, #sacs) do try(sacs[i]) end
    for i = 1, min(#sacs >= 2 and 1 or 2, #builds) do if builds[i].want > 0.1 then try(builds[i]) end end
    return best, kind
end

---------------------------------------------------------------------
-- Reading the game's board
---------------------------------------------------------------------
local gui, board
local sprites, spritesAt = {}, 0
local promoted = {}     -- pieces auto play promoted to something other than a queen
local visOffset

local function locate()
    local pg = lp:FindFirstChild("PlayerGui")
    gui = pg and pg:FindFirstChild("ForkStudy")
    local stage = gui and gui:FindFirstChild("Backdrop")
    stage = stage and stage:FindFirstChild("Stage")
    board = stage and stage:FindFirstChild("Board")
    return board ~= nil
end

local function attr(name) return gui:GetAttribute(name) end

local function refreshSprites()
    sprites, spritesAt = {}, tick()
    for _, c in ipairs(board:GetChildren()) do
        local home, side, kind = c.Name:match("^(%l%d)_([wb])(%l)$")
        if home and TYPE[kind] then
            sprites[#sprites + 1] = { inst = c, addr = c.Address, home = sqIndex(home), code = (side == "w" and 1 or -1) * TYPE[kind] }
        end
    end
end

-- Squares are always visible and move hints almost always hidden, which
-- pins down the Visible byte even if a Roblox update shifts it.
local function findVisOffset()
    local on, off = {}, {}
    for i = 0, 63 do
        local s, h = board:FindFirstChild(sqName(i)), board:FindFirstChild(sqName(i) .. "Hint")
        if s and h then on[#on + 1], off[#off + 1] = s.Address, h.Address end
    end
    if #on < 64 then return nil end
    local function fits(o)
        for _, a in ipairs(on) do if memory_read("byte", a + o) ~= 1 then return false end end
        local hidden = 0
        for _, a in ipairs(off) do
            local v = memory_read("byte", a + o)
            if v == 0 then hidden = hidden + 1 elseif v ~= 1 then return false end
        end
        return hidden >= 36
    end
    if fits(0x345) then return 0x345 end
    for o = 0x80, 0x7FF do if fits(o) then return o end end
end

-- Returns board, {address = square}, signature. Returns nil while pieces are moving.
local function readBoard(flipped)
    if tick() - spritesAt > 2 or #sprites == 0 then refreshSprites() end
    local bp, bs = board.AbsolutePosition, board.AbsoluteSize
    local cell = bs.X / 8
    if cell < 5 then return nil end
    local b, where, kings = {}, {}, { [1] = 0, [-1] = 0 }
    for i = 0, 63 do b[i] = 0 end
    for _, s in ipairs(sprites) do
        if memory_read("byte", s.addr + visOffset) == 1 then
            local p, z = s.inst.AbsolutePosition, s.inst.AbsoluteSize
            local x, y = (p.X + z.X / 2 - bp.X) / cell, (p.Y + z.Y / 2 - bp.Y) / cell
            local col, row = floor(x), floor(y)
            if not inside(col, row) or abs(x - col - 0.5) > 0.1 or abs(y - row - 0.5) > 0.1 then return nil end
            local sq = flipped and row * 8 + 7 - col or (7 - row) * 8 + col
            if b[sq] ~= 0 then return nil end
            local code = s.code
            -- A promoted pawn keeps its pawn name, so treat it as a queen unless auto play chose otherwise.
            if abs(code) == P and (sq < 8 or sq > 55) then code = code * (promoted[s.addr] or Q) end
            if abs(code) == K then kings[code / K] = kings[code / K] + 1 end
            b[sq], where[s.addr] = code, sq
        end
    end
    if kings[1] ~= 1 or kings[-1] ~= 1 then return nil end
    local sig = {}
    for i = 0, 63 do sig[i + 1] = b[i] end
    return b, where, table.concat(sig, ",")
end

---------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------
local shaft, head, label = Drawing.new("Line"), Drawing.new("Triangle"), Drawing.new("Text")
local function paint(c) shaft.Color, head.Color, label.Color = c, c, c end
paint(cfg.color)
head.Filled = true
label.Outline = true
label.Size = 18
-- Matcha Drawing transparency value; adjust both together to taste.
shaft.Transparency, head.Transparency = 0.65, 0.65
shaft.ZIndex, head.ZIndex, label.ZIndex = 10, 11, 11
shaft.Visible, head.Visible, label.Visible = false, false, false

local function hideArrow() shaft.Visible, head.Visible = false, false end

local function centre(sq, flipped)
    local bp, cell = board.AbsolutePosition, board.AbsoluteSize.X / 8
    local f, r = sq % 8, floor(sq / 8)
    if flipped then f = 7 - f else r = 7 - r end
    return bp.X + (f + 0.5) * cell, bp.Y + (r + 0.5) * cell, cell
end

local function drawArrow(from, to, flipped)
    local x1, y1, cell = centre(from, flipped)
    local x2, y2 = centre(to, flipped)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1 then hideArrow() return end
    dx, dy = dx / len, dy / len
    local hl, hw = cell * 0.36, cell * 0.24
    local bx, by = x2 - dx * hl, y2 - dy * hl
    shaft.Thickness = max(3, floor(cell * 0.13))
    shaft.From, shaft.To = Vector2.new(x1, y1), Vector2.new(bx, by)
    head.PointA = Vector2.new(x2, y2)
    head.PointB = Vector2.new(bx - dy * hw, by + dx * hw)
    head.PointC = Vector2.new(bx + dy * hw, by - dx * hw)
    shaft.Visible, head.Visible = true, true
end

local function setLabel(text)
    if not text then label.Visible = false return end
    local bp, bs = board.AbsolutePosition, board.AbsoluteSize
    label.Text = text
    label.Position = Vector2.new(bp.X + bs.X + 14, bp.Y + 6)
    label.Visible = true
end

---------------------------------------------------------------------
-- Menu
---------------------------------------------------------------------
local Kiri, status
local replay -- defined below; callbacks may run while Kiri loads its saved config
local menuOpen = true
do
    local ok, src = pcall(httpget, KIRI)
    if not ok or type(src) ~= "string" or not src:find("_G.Kiri = Kiri", 1, true) then
        for _, d in ipairs({ shaft, head, label }) do d:Remove() end
        notify("Couldn't download the menu. Check your connection and run it again.", "Chess Arrow", 6)
        return
    end
    loadstring(src, "kiri")()
    Kiri = _G.Kiri

    local Window = Kiri:CreateWindow({
        Title = "Chess Arrow", SubTitle = "private matches / bots", Folder = "ChessArrow",
        Theme = "Dusk", MinimizeKey = "End",
        MouseKey = false,   -- its mouse-freeing key writes to game memory, and chess never locks the mouse
    })

    local Main = Window:Tab("Main", "house")
    status = Main:Paragraph("Status", "Waiting for an active match")
    Main:Section("Best move")
    Main:Toggle("Show best move", cfg.on, function(v) cfg.on = v end, { Id = "on" })
    Main:Slider("Elo", 400, 3000, cfg.elo, function(v) cfg.elo = v end, { Id = "elo", Desc = "Approximate. 3000 is the strongest" })
    Main:Section("Auto play")
    Main:Toggle("Auto play", cfg.auto, function(v) cfg.auto = v end,
        { Id = "auto", Keybind = "F6", Desc = "Plays the arrow with your mouse. Waits while this menu is open" })
    Main:Slider("Think time", 0.3, 10, cfg.think, function(v) cfg.think = v end,
        { Id = "think", Rounding = 1, Suffix = " s", Desc = "Average time before each move" })
    Main:Toggle("Human timing", cfg.human, function(v) cfg.human = v end,
        { Id = "human", Desc = "Quick on easy moves, slower on hard ones" })
    Main:Section("Auto replay (bots only)")
    Main:Toggle("Auto replay", cfg.replay, function(v)
        cfg.replay = v
        if replay then replay.cancel() end
    end, { Id = "replay", Desc = "Restarts a finished bot round once. Pauses with this menu open" })
    Main:Slider("Replay delay", 1, 15, cfg.replayDelay, function(v) cfg.replayDelay = v end,
        { Id = "replayDelay", Rounding = 1, Suffix = " s", Desc = "Wait after the round ends before clicking Play again" })
    Main:Paragraph("Replay button", "Auto-detects Play again / Rematch. If not found, close this menu, hover the restart button and press F8. Binding lasts until unload.")
    Main:Section("Look")
    Main:Toggle("Show move and eval", cfg.info, function(v) cfg.info = v end, { Id = "info" })
    Main:ColorPicker("Arrow colour", cfg.color, function(c) cfg.color = c paint(c) end, { Id = "color" })

    local Misc = Window:Tab("Misc", "star")
    Misc:Section("Style")
    Misc:Toggle("Sacrifice the rook", cfg.rook, function(v) cfg.rook = v end,
        { Id = "rook", Desc = "Builds towards giving up a rook for an attack" })
    Misc:Slider("Risk", 0.5, 4, cfg.risk, function(v) cfg.risk = v end,
        { Id = "risk", Rounding = 1, Suffix = " pawns", Desc = "How much it may give up for the sacrifice" })

    Window:SettingsTab()
    Kiri:OnMinimized(function(hidden) menuOpen = not hidden end)
    Kiri:LoadAutoloadConfig()
end

local lastStatus
local function setStatus(text)
    if text ~= lastStatus then lastStatus = text pcall(function() status:SetValue(text) end) end
end
---------------------------------------------------------------------
-- Main loop
---------------------------------------------------------------------
local moved, snaps = {}, {}              -- castling history; piece squares at each of my turns
local lastPly, lastSide, pendingSig, current = -1, nil, nil, nil
local answerKey, answer, busy = nil, nil, false
local gameEpoch = 0
local requestSerial = 0
local failures, retryAt = 0, 0
local seenCfg, cfgAt = nil, 0

local function resetGame()
    gameEpoch = gameEpoch + 1
    requestSerial = requestSerial + 1
    moved, snaps, pendingSig, current = {}, {}, nil, nil
    answerKey, answer, failures, retryAt = nil, nil, 0, 0
    spritesAt, promoted = 0, {}
end

-- Where a piece stood at my previous turn (or at the start of the game).
local function squareBefore(s, ply)
    local snap = snaps[ply - 2]
    if snap then return snap[s.addr] end
    return ply <= 1 and s.home or nil
end

-- The turn flips at a slightly different moment than the piece slides, so a
-- position only counts once one of the opponent's pieces has really moved.
local function ready(where, side, ply)
    if ply == 0 then
        local n = 0
        for _ in pairs(where) do n = n + 1 end
        return n == 32
    end
    if ply > 1 and not snaps[ply - 2] then return true end
    for _, s in ipairs(sprites) do
        local now, before = where[s.addr], squareBefore(s, ply)
        if s.code * side < 0 and now and before and now ~= before then return true end
    end
    return false
end
local function buildPosition(b, where, side, ply)
    local at = {}
    for _, s in ipairs(sprites) do
        if where[s.addr] == s.home and not moved[s.addr] then at[s.home] = s.code end
    end
    local pos = { b = b, side = side, rights = {} }
    if at[4] == K then pos.rights.K, pos.rights.Q = at[7] == R or nil, at[0] == R or nil end
    if at[60] == -K then pos.rights.k, pos.rights.q = at[63] == -R or nil, at[56] == -R or nil end
    -- En passant: an enemy pawn that has jumped two squares since my last turn.
    for _, s in ipairs(sprites) do
        local now = where[s.addr]
        if now and s.code == -side * P then
            local before = squareBefore(s, ply)
            if before and floor(before / 8) == (side == 1 and 6 or 1) and now == before - 16 * side then
                for df = -1, 1, 2 do
                    if inside(now % 8 + df, 0) and b[now + df] == side * P then pos.ep = now + 8 * side end
                end
            end
        end
    end
    return pos
end

local function think(key, pos, ply, elo, rook, risk)
    busy = true
    requestSerial = requestSerial + 1
    local mine = requestSerial
    local function stillWanted()
        return running and requestSerial == mine and answerKey == key
    end
    task.spawn(function()
        local ok, err = pcall(function()
            local moves = legal(pos)
            if #moves == 0 then
                if stillWanted() then answer = { done = true } end
                return
            end
            if not rook and math.random() < slipChance(elo) then
                local m = humanMove(pos, moves, elo)
                if stillWanted() then answer = { from = m.from, to = m.to, text = sqName(m.from) .. " > " .. sqName(m.to), move = m, choices = #moves } end
                return
            end
            local uci, why, mate, eval = askStockfish(toFen(pos, ply), depthFor(elo), nil, stillWanted)
            if not stillWanted() then return end
            assert(uci, tostring(why or "no engine move"))
            local from, to = sqIndex(uci:sub(1, 2)), sqIndex(uci:sub(3, 4))
            local promo, valid = TYPE[uci:sub(5, 5)], nil
            for _, m in ipairs(moves) do if m.from == from and m.to == to and m.promo == promo then valid = m break end end
            assert(valid, "engine move did not match the board")
            local base = myEval(pos.side, mate, eval)
            if rook and base then
                local m, kind = rookMove(pos, moves, valid, base, ply, depthFor(elo), risk, stillWanted)
                if not stillWanted() then return end
                if m ~= valid or kind == "sac" then
                    local text = sqName(m.from) .. " > " .. sqName(m.to) .. (m.promo and " = " .. CHAR[m.promo]:upper() or "")
                    answer, failures = { from = m.from, to = m.to, text = (kind == "sac" and "ROOK SACRIFICE  " or "Building the attack  ") .. text,
                        move = m, choices = #moves, sac = kind == "sac" }, 0
                    return
                end
            end
            local text = sqName(from) .. " > " .. sqName(to)
            if uci:sub(5, 5) ~= "" then text = text .. " = " .. uci:sub(5, 5):upper() end
            if mate then text = text .. "   mate in " .. abs(mate)
            elseif eval then text = text .. string.format("   White %+.2f", eval) end
            answer, failures = { from = from, to = to, text = text, move = valid, choices = #moves, mate = base and base > 40 and abs(mate or 99) or nil }, 0
        end)
        if not ok and stillWanted() then
            failures = failures + 1
            retryAt = tick() + min(20, 1.5 * 2 ^ failures)
            answer = { error = tostring(err) }
        end
        busy = false
    end)
end

---------------------------------------------------------------------
-- Auto play
---------------------------------------------------------------------
local plan, acting = nil, false
local function between(a, b) return a + math.random() * (b - a) end

-- Seconds to "think" before a move. cfg.think is the average.
local function thinkTime(cur, a)
    if not cfg.human then return cfg.think end
    local pos, m = cur.pos, a.move
    local takes = pos.b[m.to] ~= 0 or m.ep
    local pieces = 0
    for i = 0, 63 do if pos.b[i] ~= 0 then pieces = pieces + 1 end end
    local t
    if a.choices == 1 then t = 0.25                                 -- forced
    elseif takes and m.to == cur.enemyTo then t = 0.4               -- taking back
    elseif cur.ply < 12 then t = 0.5                                -- opening
    elseif a.mate and a.mate <= 2 then t = 0.6                      -- sees the mate
    else
        t = 0.75 + min(a.choices, 50) / 60                          -- more options, more thought
        if takes then t = t * 0.85 end
        if pieces <= 10 then t = t * 0.8 end
        if attacked(pos.b, findKing(pos.b, pos.side), -pos.side) then t = t * 0.8 end
        if a.sac then t = t * 1.7 end
        if math.random() < 0.08 then t = t * 1.8 end                -- now and then, a long look
    end
    local bell = math.sqrt(-2 * math.log(max(1e-6, math.random()))) * math.cos(6.2832 * math.random())
    return max(0.25, min(cfg.think * 4, cfg.think * t * math.exp(0.3 * bell)))
end

local mouse = lp:GetMouse()

local function glide(x, y)
    local x0, y0 = mouse.X, mouse.Y
    local dx, dy = x - x0, y - y0
    local dist = math.sqrt(dx * dx + dy * dy)
    local steps = cfg.human and max(5, min(24, floor(dist / 60))) or 3
    local bend = cfg.human and between(-0.07, 0.07) or 0
    for i = 1, steps do
        local k = i / steps
        k = k * k * (3 - 2 * k)
        local side = math.sin(k * 3.1416) * bend
        mousemoveabs(floor(x0 + dx * k - dy * side + 0.5), floor(y0 + dy * k + dx * side + 0.5))
        task.wait(0.012)
    end
end

local function click()
    mouse1press()
    task.wait(between(0.03, 0.08))
    mouse1release()
end

local function gap(a, b) task.wait(cfg.human and between(a, b) or 0.05) end

-- Only touches the mouse while this exact match, player side and turn remain active.
local function mayPlay(cur, a)
    return running and cfg.auto and not menuOpen and current == cur and answer == a and isrbxactive()
        and attr("PlayerSide") == (cur.pos.side == 1 and "w" or "b")
        and not attr("MatchOver") and not attr("HomeOpen") and attr("Ply") == cur.ply
        and attr("Turn") == (cur.pos.side == 1 and "White" or "Black")
end

local PIECE = { [Q] = "Queen", [R] = "Rook", [B] = "Bishop", [N] = "Knight" }

local function choosePromotion(cur, a)
    local menu = gui:FindFirstChild("BattleMenu")
    local sheet = menu and menu:FindFirstChild("Sheet")
    local list = sheet and sheet:FindFirstChild("Contents")
    local stop = tick() + 3
    while list and tick() < stop do
        if memory_read("byte", menu.Address + visOffset) == 1 and list:FindFirstChild("Queen") then
            gap(0.35, 0.8)
            local want = a.move.promo
            local button = list:FindFirstChild(PIECE[want])
            if not button then want, button = Q, list:FindFirstChild("Queen") end
            if not button or not mayPlay(cur, a) then return end
            local p, z = button.AbsolutePosition, button.AbsoluteSize
            glide(p.X + z.X * between(0.35, 0.65), p.Y + z.Y * between(0.35, 0.65))
            if not mayPlay(cur, a) then return end
            for addr, sq in pairs(cur.where) do if sq == a.move.from then promoted[addr] = want end end
            click()
            return
        end
        task.wait(0.05)
    end
end

local function perform(cur, a, flipped)
    local function aim(sq)
        local x, y, cell = centre(sq, flipped)
        glide(x + between(-0.2, 0.2) * cell, y + between(-0.2, 0.2) * cell)
        return mayPlay(cur, a) and not ismouse1pressed()
    end
    if not aim(a.from) then return end
    gap(0.03, 0.12)
    click()
    gap(0.08, 0.25)
    if not aim(a.to) then return end
    gap(0.02, 0.1)
    click()
    if a.move.promo then choosePromotion(cur, a) end
    local stop = tick() + 4
    while tick() < stop and mayPlay(cur, a) do task.wait(0.1) end
end

-- Returns a status note while auto play is waiting on something.
local function autoStep(cur, a, flipped)
    if not cfg.auto or acting then return nil end
    if not plan or plan.answer ~= a then plan = { answer = a, at = cur.at + thinkTime(cur, a), tries = 0 } end
    if menuOpen then return "Auto play: close this menu (End) to start" end
    if not isrbxactive() then return "Auto play: click into Roblox" end
    if plan.tries >= 4 then return "Auto play couldn't make this move, play it by hand" end
    if tick() < plan.at or ismouse1pressed() then return nil end
    if attr("State") ~= "idle" and tick() < plan.at + 8 then return nil end      -- animation playing
    acting, plan.tries = true, plan.tries + 1
    local mine = plan
    task.spawn(function()
        local ok, err = pcall(perform, cur, a, flipped)
        if not ok then warn("[StockfishArrow] auto play: " .. tostring(err)) end
        mine.at = tick() + 1
        acting = false
    end)
end

---------------------------------------------------------------------
-- Auto replay: bot rounds only. No remotes and no hard-coded coordinates.
-- Uses the existing read-only visibility calibration from the board.
---------------------------------------------------------------------
replay = { token = 0, bindDown = false, boundPath = nil, note = nil }

function replay.cancel()
    replay.token = replay.token + 1
    replay.candidate, replay.stableAt, replay.nextScan, replay.reason = nil, nil, 0, nil
end

function replay.resetRound()
    replay.cancel()
    replay.armed, replay.endedAt, replay.clickedAt = false, nil, nil
    replay.roundGui, replay.roundBot, replay.roundSide, replay.ply = nil, nil, nil, nil
end

local function hasBot(v)
    -- Do not confuse false or an empty marker with an actual bot match.
    return v == true or type(v) == "number" or (type(v) == "string" and v ~= "")
end

local function isReplayButton(obj)
    return obj.ClassName == "TextButton" or obj.ClassName == "ImageButton"
end

local function replayRect(obj)
    if not visOffset then return nil end
    local ok, rect = pcall(function()
        if not obj or not obj.Parent or not isReplayButton(obj) then return nil end
        local node, reached = obj, false
        for _ = 1, 40 do
            if node == gui then reached = true break end
            if not node then return nil end
            if node:IsA("GuiObject") and memory_read("byte", node.Address + visOffset) ~= 1 then return nil end
            node = node.Parent
        end
        if not reached then return nil end
        local p, z = obj.AbsolutePosition, obj.AbsoluteSize
        if z.X < 6 or z.Y < 6 then return nil end
        local x, y = p.X + z.X / 2, p.Y + z.Y / 2
        local view = workspace.CurrentCamera.ViewportSize
        -- Also rejects NaN and off-screen / minimized controls.
        if not (x >= 0 and y >= 0 and x < view.X and y < view.Y) then return nil end
        return { x = x, y = y, w = z.X, h = z.Y, left = p.X, top = p.Y }
    end)
    return ok and rect or nil
end

local REPLAY_NAMES = {
    playagain = true, rematch = true, tryagain = true, retry = true,
    restart = true, restartgame = true, newbotgame = true,
}
local function replayName(text)
    if type(text) ~= "string" then return false end
    local s = text:lower():gsub("<[^>]*>", ""):gsub("[^a-z]", "")
    s = s:gsub("button$", ""):gsub("btn$", ""):gsub("^button", ""):gsub("^btn", "")
    return REPLAY_NAMES[s] == true
end

local function replayCaption(obj)
    if replayName(obj.Name) then return true end
    local ok, text = pcall(function() return obj.Text end)
    if ok and replayName(text) then return true end
    -- ImageButtons commonly put their caption in a child TextLabel.
    for _, child in ipairs(obj:GetDescendants()) do
        if child.ClassName == "TextLabel" then
            local got, value = pcall(function() return child.Text end)
            if got and replayName(value) then return true end
        end
    end
    return false
end

local function replayPath(obj)
    local path, node = {}, obj
    for _ = 1, 40 do
        if node == gui then return path end
        if not node then return nil end
        table.insert(path, 1, node.Name)
        node = node.Parent
    end
end

local function resolveReplayPath(path)
    local node = gui
    for _, name in ipairs(path) do
        node = node and node:FindFirstChild(name)
        if not node then return nil end
    end
    return node
end

local function findReplayButton()
    if replay.boundPath then
        local obj = resolveReplayPath(replay.boundPath)
        return replayRect(obj) and obj or nil, "Auto replay: waiting for the bound button"
    end
    local found
    for _, obj in ipairs(gui:GetDescendants()) do
        if isReplayButton(obj) and replayCaption(obj) and replayRect(obj) then
            if found then return nil, "Auto replay: multiple buttons; hover Play again and press F8" end
            found = obj
        end
    end
    -- Deliberately do not match 'Play', 'Review', or 'Replay': those may
    -- enter matchmaking or replay the finished game's move history.
    return found, "Auto replay: hover the restart button and press F8 to bind it"
end

local function bindReplayUnderMouse()
    local x, y, found, area, tied = mouse.X, mouse.Y, nil, nil, false
    for _, obj in ipairs(gui:GetDescendants()) do
        if isReplayButton(obj) then
            local r = replayRect(obj)
            if r and x >= r.left and x < r.left + r.w and y >= r.top and y < r.top + r.h then
                local a = r.w * r.h
                if not area or a < area then found, area, tied = obj, a, false
                elseif a == area then tied = true end
            end
        end
    end
    if not found or tied then return "Auto replay: point at one visible restart button, then press F8" end
    local path = replayPath(found)
    if not path or resolveReplayPath(path) ~= found then
        return "Auto replay: this button's path is ambiguous; use it manually"
    end
    replay.boundPath = path
    replay.cancel()
    replay.endedAt = tick()  -- allow time to move the cursor away after binding
    return "Auto replay: bound " .. table.concat(path, "/")
end

local function sameReplayRect(a, b)
    return a and b and abs(a.x - b.x) < 1 and abs(a.y - b.y) < 1
        and abs(a.w - b.w) < 1 and abs(a.h - b.h) < 1
end

local function mayReplay(token)
    return running and cfg.replay and token == replay.token and replay.armed
        and gui and gui.Parent and board and board.Parent and gui == replay.roundGui
        and hasBot(attr("Bot")) and attr("Bot") == replay.roundBot
        and attr("PlayerSide") == replay.roundSide and attr("MatchOver") == true
        and not attr("HomeOpen") and not menuOpen and not acting and isrbxactive()
        and not ismouse1pressed() and not ismouse2pressed()
end

local function pressReplay(obj, expected)
    local token = replay.token
    if not mayReplay(token) or not sameReplayRect(expected, replayRect(obj)) then return false end
    mousemoveabs(floor(expected.x + 0.5), floor(expected.y + 0.5))
    task.wait(0.05)
    -- Recheck after yielding: focus, round, menu, button and mouse may change.
    if not mayReplay(token) or not sameReplayRect(expected, replayRect(obj)) then return false end
    if abs(mouse.X - expected.x) > 4 or abs(mouse.Y - expected.y) > 4 then return false end
    replay.clickedAt = tick()  -- latch BEFORE pressing: at most one click per round
    replay.ownsMouse = true
    local ok, err = pcall(function()
        mouse1press()
        task.wait(0.05)
    end)
    pcall(mouse1release)  -- always release, including on cancellation/unload/errors
    replay.ownsMouse = false
    if not ok then warn("[StockfishArrow] auto replay: " .. tostring(err)) end
    return true
end

function replay.step(me)
    local now = tick()
    local down = iskeypressed(0x77) -- F8; rising edge only
    local bind = down and not replay.bindDown
    replay.bindDown = down
    local bot, over, home = attr("Bot"), attr("MatchOver") == true, attr("HomeOpen")
    if home or not hasBot(bot) or (me ~= "w" and me ~= "b") then
        replay.resetRound()
        return cfg.replay and over and "Auto replay: no confirmed bot round" or nil
    end
    if not over then
        local ply = tonumber(attr("Ply")) or 0
        local fresh = not replay.armed or replay.roundGui ~= gui or replay.roundBot ~= bot
            or replay.roundSide ~= me or (replay.ply and ply < replay.ply)
        -- A brief MatchOver=false alone must not unlock another replay click.
        if replay.endedAt and not fresh then
            return cfg.replay and "Auto replay: waiting for a new bot round" or nil
        end
        if fresh then replay.resetRound() end
        replay.armed, replay.roundGui, replay.roundBot, replay.roundSide, replay.ply = true, gui, bot, me, ply
        -- Calibrate during a live round even when arrows and autoplay are off.
        if cfg.replay and not visOffset and now >= (replay.calibrateAt or 0) then
            replay.calibrateAt = now + 3
            visOffset = findVisOffset()
        end
        return nil
    end
    if not replay.armed or replay.roundGui ~= gui or replay.roundBot ~= bot or replay.roundSide ~= me then
        replay.resetRound()
        return cfg.replay and "Auto replay: start a bot round first" or nil
    end
    if not replay.endedAt then
        replay.endedAt = now
        replay.ply = tonumber(attr("Ply")) or replay.ply
        replay.cancel()
    end
    if not cfg.replay then return nil end
    if menuOpen then return "Auto replay: close the Kiri menu (End)" end
    if not isrbxactive() then return "Auto replay: focus Roblox to continue" end
    if not visOffset then return "Auto replay: visibility not calibrated; start one bot round manually" end
    if bind then return bindReplayUnderMouse() end
    if replay.clickedAt then
        return now - replay.clickedAt < 8 and "Auto replay: clicked; waiting for the next round"
            or "Auto replay: clicked once; restart manually if the game did not respond"
    end
    if acting or ismouse1pressed() or ismouse2pressed() then return "Auto replay: waiting for the mouse" end
    local delay = max(1, min(15, tonumber(cfg.replayDelay) or 3))
    local remaining = replay.endedAt + delay - now
    if remaining > 0 then return string.format("Auto replay in %.1f s", remaining) end
    if now >= (replay.nextScan or 0) then
        replay.nextScan = now + 0.6
        local obj, why = findReplayButton()
        replay.reason = why
        if not obj then
            replay.candidate, replay.stableAt = nil, nil
            return why
        end
        if obj ~= replay.candidate then replay.candidate, replay.stableAt, replay.rect = obj, nil, nil end
    end
    local obj = replay.candidate
    if not obj then return replay.reason or "Auto replay: looking for the restart button" end
    local rect = replayRect(obj)
    if not rect then replay.cancel() return "Auto replay: waiting for a visible restart button" end
    if not sameReplayRect(rect, replay.rect) then
        replay.rect, replay.stableAt = rect, now
        return "Auto replay: waiting for the button animation"
    end
    if not replay.stableAt or now - replay.stableAt < 0.35 then return "Auto replay: waiting for the button animation" end
    if pressReplay(obj, rect) then return "Auto replay: clicked; waiting for the next round", true end
    return "Auto replay: paused; waiting for the same bot round"
end

local function step()
    if not (gui and board and gui.Parent and board.Parent) then
        hideArrow()
        sprites = {}
        if not locate() then
            replay.resetRound()
            label.Visible = false
            return
        end
        visOffset = nil
    end
    local me = attr("PlayerSide")
    local replayNote, replayClicked = replay.step(me)
    replay.note = replayNote
    if not running then return end
    if replayClicked then
        hideArrow()
        setLabel(nil)
        requestSerial = requestSerial + 1
        current, pendingSig, answerKey, answer, plan = nil, nil, nil, nil, nil
        lastPly = -1
        setStatus(replayNote)
        return -- re-read side, ply and board after the restart settles
    end
    -- Forget the old game whenever one ends or the side changes. (ReviewPly can't be used here:
    -- the game leaves it set after a review, even in the next match.)
    if attr("HomeOpen") or attr("MatchOver") or me ~= lastSide then lastPly = -1 end
    lastSide = me
    local active = (cfg.on or cfg.auto) and (me == "w" or me == "b")
        and not attr("HomeOpen") and not attr("MatchOver")
    if not active then
        hideArrow()
        setLabel(nil)
        if current or answerKey then requestSerial = requestSerial + 1 end
        current, pendingSig, answerKey, answer, plan = nil, nil, nil, nil, nil
        setStatus(replayNote or (not (cfg.on or cfg.auto) and "Turned off" or "Waiting for an active match"))
        return
    end

    visOffset = visOffset or findVisOffset()
    if not visOffset then setLabel("Can't read the board") return end

    local ply = attr("Ply") or 0
    if ply < lastPly or lastPly == -1 then resetGame() end
    lastPly = ply

    local flipped = me == "b"
    local side = flipped and -1 or 1
    local myTurn = attr("Turn") == (flipped and "Black" or "White")
    if not myTurn then
        hideArrow()
        setLabel(nil)
        if current or answerKey then requestSerial = requestSerial + 1 end
        current, pendingSig, answerKey, answer = nil, nil, nil, nil
        setStatus("Opponent's turn")
        return
    end

    if not current or current.ply ~= ply then
        current, answerKey, answer = nil, nil, nil
        local b, where, sig = readBoard(flipped)
        if b and sig == pendingSig and ready(where, side, ply) then
            for _, s in ipairs(sprites) do
                if where[s.addr] and where[s.addr] ~= s.home then moved[s.addr] = true end
            end
            current = { ply = ply, pos = buildPosition(b, where, side, ply), where = where, at = tick() }
            for _, s in ipairs(sprites) do
                local now = where[s.addr]
                if now and s.code * side < 0 and now ~= squareBefore(s, ply) then current.enemyTo = now end
            end
            snaps[ply] = where
        end
        pendingSig = sig
    end

    if current and not busy then
        local elo, rook, risk = floor(cfg.elo), cfg.rook, cfg.risk
        local wanted = elo .. "|" .. (rook and tostring(risk) or "off")
        if wanted ~= seenCfg then seenCfg, cfgAt = wanted, tick() end
        local key = gameEpoch .. "|" .. toFen(current.pos, ply) .. "|" .. wanted
        if key ~= answerKey then
            -- Wait for the slider to rest before asking again.
            if not answerKey or tick() - cfgAt > 0.5 then
                answerKey, answer, failures = key, nil, 0
                think(key, current.pos, ply, elo, rook, risk)
            end
        elseif answer and answer.error and tick() >= retryAt then
            answer = nil
            think(key, current.pos, ply, elo, rook, risk)
        end
    end
    if answer and answer.from then
        if cfg.on then drawArrow(answer.from, answer.to, flipped) else hideArrow() end
        setLabel(cfg.on and cfg.info and answer.text or nil)
        setStatus(autoStep(current, answer, flipped) or answer.text)
    else
        hideArrow()
        local text
        if answer and answer.error then text = "Stockfish: " .. answer.error .. ", retrying"
        elseif busy then text = cfg.rook and "Looking for a rook sacrifice..." or "Thinking..." end
        setLabel(text)
        setStatus(text or "Reading the board")
    end
end
_G.SFArrow = {
    status = function()
        return current and toFen(current.pos, current.ply) or "no position", answer and (answer.text or answer.error) or "no answer", shaft.Visible
    end,
    replayStatus = function()
        return replay.note or "No replay pending", replay.boundPath and table.concat(replay.boundPath, "/") or "automatic"
    end,
    clearReplayBinding = function()
        replay.boundPath = nil
        replay.cancel()
    end,
    stop = function()
        if not running then return end
        running = false
        replay.resetRound()
        if replay.ownsMouse then pcall(mouse1release) replay.ownsMouse = false end
        requestSerial = requestSerial + 1
        answerKey, answer, current, plan = nil, nil, nil, nil
        hideArrow()
        label.Visible = false
        if not Kiri.Unloaded then pcall(function() Kiri:Destroy() end) end
        task.spawn(function()
            task.wait(POLL * 2)
            for _, d in ipairs({ shaft, head, label }) do pcall(function() d:Remove() end) end
        end)
    end,
}

Kiri:OnUnload(function() _G.SFArrow.stop() end)

task.spawn(function()
    local lastErr
    while running do
        local ok, err = pcall(step)
        if not ok and err ~= lastErr then
            lastErr = err
            warn("[StockfishArrow] " .. tostring(err))
        end
        task.wait(POLL)
    end
end)

Kiri:Notify("Chess Arrow", "End hides this menu. Main > Auto replay restarts bot rounds only.", "Success", 5)
