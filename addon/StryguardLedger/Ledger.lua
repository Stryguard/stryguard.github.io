-- Stryguard Auction Ledger
-- Pops up a window when one of your auctions sells, saying what it was and what it went for,
-- and keeps a running count of the gold waiting in your mailbox.
--
-- How the price is known: the sale notice only names the item (and, on the modern auction
-- house, the auction's ID), and the sale mail can take an hour. So the ledger remembers your
-- auctions (from the Auctions tab and from posting) and takes the price from the one that sold.
-- When the mail shows up at a mailbox, the real price from the mail's invoice replaces it.
-- Sales made while you were offline are picked up from the mail too.
--
-- WoW: Forever runs on the modern (12.x) engine with the modern auction house (C_AuctionHouse),
-- not the classic one; both are handled, picked by what the client has.

local ADDON = ...
local DB

local ROWS = 10           -- sales shown in the window
local KEEP = 200          -- sales kept in the log
local CUT = 0.05          -- the auction house's cut at a faction auction house
local MAIL_DAYS = 30      -- auction mail lasts 30 days
local LATE = 2 * 3600     -- after this long, a sale's mail must have come
local DELAY = 3600        -- sale mail comes an hour after the sale

local f, rows, mailText, wayText, totalText, hintText
local popupLater = false

-- Money ------------------------------------------------------------------------------------

local function Money(c)
    if not c then return "|cff9d9d9d?|r" end
    c = math.floor(c + 0.5)
    local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
    local out = {}
    if g > 0 then out[#out + 1] = ("|cffffd700%dg|r"):format(g) end
    if s > 0 or (g > 0 and k > 0) then out[#out + 1] = ("|cffc7c7cf%ds|r"):format(s) end
    if k > 0 or #out == 0 then out[#out + 1] = ("|cffeda55f%dc|r"):format(k) end
    return table.concat(out, " ")
end

local function Net(price)
    return price and math.floor(price * (1 - CUT)) or 0
end

-- Turns a game message like "A buyer has been found for your auction of %s." into a pattern.
local function ToPattern(fmt)
    fmt = fmt:gsub("([%^%$%(%)%.%[%]%*%+%-%?%%])", "%%%1")
    fmt = fmt:gsub("%%%%s", "(.+)")
    return "^" .. fmt .. "$"
end
local SOLD = ToPattern(ERR_AUCTION_SOLD_S or "A buyer has been found for your auction of %s.")

-- Saved data -------------------------------------------------------------------------------

local function Init()
    LedgerDB = LedgerDB or {}
    DB = LedgerDB
    DB.sales = DB.sales or {}       -- newest first: { name, link, count, price, t, pending, confirmed, away, buyer, net }
    DB.auctions = DB.auctions or {} -- your auctions as last seen: { name, link, count, minBid, buyout, bid }
    DB.seen = DB.seen or {}         -- sale mails already counted: { k, a }
    DB.opts = DB.opts or {}
    if DB.opts.popup == nil then DB.opts.popup = true end
    if DB.opts.remind == nil then DB.opts.remind = true end
end

local function AddSale(sale)
    -- Keep the log newest first, even for sales found later in the mail.
    local at = #DB.sales + 1
    for i, s in ipairs(DB.sales) do
        if (s.t or 0) <= sale.t then at = i break end
    end
    table.insert(DB.sales, at, sale)
    while #DB.sales > KEEP do table.remove(DB.sales) end
end

-- Seconds until a sale's mail is due (0 or less: it should be there now).
local function DueIn(s)
    return s.t + DELAY - time()
end

-- 42:17 (60:00 at most, unless the clock was changed).
local function Clock(secs)
    secs = math.max(0, math.floor(secs))
    if secs > DELAY then
        return ("%d:%02d:%02d"):format(math.floor(secs / 3600), math.floor(secs / 60) % 60, secs % 60)
    end
    return ("%d:%02d"):format(math.floor(secs / 60), secs % 60)
end

local function OnTheWay()
    local sum, n, unknown, soonest = 0, 0, 0, nil
    for _, s in ipairs(DB.sales) do
        if s.pending then
            n = n + 1
            if s.price then sum = sum + Net(s.price) else unknown = unknown + 1 end
            local left = DueIn(s)
            if left > 0 and (not soonest or left < soonest) then soonest = left end
        end
    end
    return sum, n, unknown, soonest
end

-- The window -------------------------------------------------------------------------------

local Refresh

local function RowTip(row)
    local s = row.sale
    if not s then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    if s.link then GameTooltip:SetHyperlink(s.link) else GameTooltip:AddLine(s.name) end
    GameTooltip:AddLine(" ")
    if s.confirmed then
        GameTooltip:AddDoubleLine("Sold for", Money(s.price), 1, 1, 1)
        if s.net then GameTooltip:AddDoubleLine("In the mail", Money(s.net), 1, 1, 1) end
        if s.buyer and s.buyer ~= "" then GameTooltip:AddDoubleLine("Buyer", s.buyer, 1, 1, 1, 1, 1, 1) end
        if s.away then GameTooltip:AddLine("Sold while you were away.", 0.6, 0.6, 0.6) end
    else
        GameTooltip:AddDoubleLine("Sold for about", Money(s.price), 1, 1, 1)
        if s.guess then
            GameTooltip:AddLine("You had more than one of these up at different prices;", 0.6, 0.6, 0.6)
            GameTooltip:AddLine("this is the cheapest.", 0.6, 0.6, 0.6)
        end
        if s.mailed then
            if s.net then GameTooltip:AddDoubleLine("In the mail", Money(s.net), 1, 1, 1) end
            GameTooltip:AddLine("Open the sale mail to see the exact price.", 0.6, 0.6, 0.6, true)
        else
            GameTooltip:AddLine("The real price shows when the mail comes.", 0.6, 0.6, 0.6, true)
        end
    end
    if s.pending then
        local left, due = DueIn(s), date("%H:%M", s.t + DELAY)
        if left > 0 then
            GameTooltip:AddLine(("Mail due at %s, in %s."):format(due, Clock(left)), 0.4, 0.8, 1)
        else
            GameTooltip:AddLine(("Mail was due at %s: it should be in your mailbox."):format(due), 0.4, 1, 0.4, true)
        end
    end
    GameTooltip:Show()
end

local function Build()
    if f then return end
    f = CreateFrame("Frame", "StryguardLedgerFrame", UIParent, "BackdropTemplate")
    f:SetSize(380, 104 + ROWS * 18)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        DB.opts.pos = { p, rp, x, y }
    end)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    f:SetBackdropColor(0.07, 0.06, 0.05, 0.94)
    f:SetBackdropBorderColor(0.55, 0.45, 0.25, 1)
    local pos = DB.opts.pos
    if pos then f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else f:SetPoint("TOPRIGHT", -220, -180) end
    tinsert(UISpecialFrames, "StryguardLedgerFrame")

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", 10, -8)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    title:SetText("Auction Ledger")

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)

    rows = {}
    for i = 1, ROWS do
        local r = CreateFrame("Frame", nil, f)
        r:SetSize(360, 18)
        r:SetPoint("TOPLEFT", 10, -32 - (i - 1) * 18)
        r:EnableMouse(true)
        r:SetScript("OnEnter", RowTip)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r.when = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.when:SetPoint("LEFT", 0, 0)
        r.when:SetWidth(38)
        r.when:SetJustifyH("LEFT")
        r.price = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.price:SetPoint("RIGHT", 0, 0)
        r.price:SetJustifyH("RIGHT")
        r.timer = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.timer:SetPoint("RIGHT", r.price, "LEFT", -6, 0)
        r.timer:SetWidth(40)
        r.timer:SetJustifyH("RIGHT")
        r.item = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.item:SetPoint("LEFT", r.when, "RIGHT", 2, 0)
        r.item:SetPoint("RIGHT", r.timer, "LEFT", -4, 0)
        r.item:SetJustifyH("LEFT")
        r.item:SetWordWrap(false)
        rows[i] = r
    end
    hintText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hintText:SetPoint("TOP", 0, -40)
    hintText:SetWidth(340)
    hintText:SetText("Nothing sold yet. Open your Auctions tab once so the ledger knows your prices.")

    local line = f:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(0.55, 0.45, 0.25, 0.6)
    line:SetSize(360, 1)
    line:SetPoint("TOPLEFT", 10, -36 - ROWS * 18)

    mailText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    mailText:SetPoint("TOPLEFT", 10, -44 - ROWS * 18)
    mailText:SetWidth(360)
    mailText:SetJustifyH("LEFT")
    wayText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    wayText:SetPoint("TOPLEFT", mailText, "BOTTOMLEFT", 0, -4)
    wayText:SetWidth(360)
    wayText:SetJustifyH("LEFT")
    totalText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    totalText:SetPoint("TOPLEFT", wayText, "BOTTOMLEFT", 0, -4)
    totalText:SetWidth(360)
    totalText:SetJustifyH("LEFT")

    f:SetScript("OnShow", function() Refresh() end)
    f:Hide()
end

local function When(s)
    if s.away then return "away" end
    if time() - s.t > 20 * 3600 then return date("%d/%m", s.t) end
    return date("%H:%M", s.t)
end

function Refresh()
    if not f or not f:IsShown() then return end
    for i, r in ipairs(rows) do
        local s = DB.sales[i]
        r.sale = s
        if s then
            local name = s.link or s.name
            if (s.count or 1) > 1 then name = name .. " |cffaaaaaax" .. s.count .. "|r" end
            r.when:SetText(When(s))
            r.item:SetText(name)
            if s.confirmed then
                r.price:SetText(Money(s.price))
            elseif s.price then
                r.price:SetText("|cffaaaaaa~|r" .. Money(s.price))
            else
                r.price:SetText("|cffaaaaaaprice in mail|r")
            end
            if s.pending then
                local left = DueIn(s)
                r.timer:SetText(left > 0 and ("|cff66ccff%s|r"):format(Clock(left)) or "|cff40ff40due|r")
            else
                r.timer:SetText("")
            end
            r:Show()
        else
            r:Hide()
        end
    end
    hintText:SetShown(#DB.sales == 0)

    local way, n, unknown, soonest = OnTheWay()
    local m = DB.mail
    if m then
        mailText:SetText(("In the mailbox: %s"):format(Money(m.total)))
        local ago = time() - m.at
        local agoText = ago < 90 and "just now" or ago < 5400 and ("%d min ago"):format(math.floor(ago / 60))
            or ago < 48 * 3600 and ("%d h ago"):format(math.floor(ago / 3600)) or ("%d days ago"):format(math.floor(ago / 86400))
        mailText:SetText(mailText:GetText() .. ("  |cff9d9d9d(counted %s)|r"):format(agoText))
    else
        mailText:SetText("In the mailbox: |cff9d9d9dvisit a mailbox to count it|r")
    end
    if n > 0 then
        local more = unknown > 0 and (" + %d unpriced"):format(unknown) or ""
        local nextText = soonest and ("  |cff66ccff(next in %s)|r"):format(Clock(soonest)) or ""
        wayText:SetText(("On its way: about %s from %d sale%s%s%s"):format(Money(way), n, n == 1 and "" or "s", more, nextText))
    else
        wayText:SetText("|cff9d9d9dNo sale mail on its way.|r")
    end
    totalText:SetText(("Waiting for you: %s%s"):format(n > 0 and "about " or "", Money((m and m.total or 0) + way)))
end

local function Popup()
    if not DB.opts.popup then return end
    if InCombatLockdown() then popupLater = true return end
    Build()
    f:Show()
    Refresh()
    if PlaySound and SOUNDKIT and SOUNDKIT.LOOT_WINDOW_COIN_SOUND then
        pcall(PlaySound, SOUNDKIT.LOOT_WINDOW_COIN_SOUND)
    end
end

-- Safety -----------------------------------------------------------------------------------

-- WoW: Forever runs on the modern (12.x) engine, where some values handed to addons can be
-- "secret": reading or comparing one throws. Treat a secret value as unknown.
local function Plain(v)
    if v ~= nil and issecretvalue and issecretvalue(v) then return nil end
    return v
end

local function Say(msg) print("|cffffd700Auction Ledger:|r " .. msg) end

local function Trace(...)
    if not (DB and DB.opts.trace) then return end
    local parts = {}
    for i = 1, select("#", ...) do
        local v = Plain(select(i, ...))
        parts[#parts + 1] = v == nil and "nil" or tostring(v):gsub("|", "||")
    end
    Say("|cff9d9d9d" .. table.concat(parts, "  ") .. "|r")
end

-- "|cff..|Hitem:..|h[Linen Cloth]|h|r" -> "Linen Cloth"
local function Strip(s)
    s = Plain(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h%[?(.-)%]?|h", "%1")
    return s
end

-- "Linen Cloth (20)" or "Linen Cloth x20" -> "Linen Cloth", 20
local function NameAndCount(s)
    s = Strip(s)
    if not s then return nil end
    local name, n = s:match("^(.-) %((%d+)%)$")
    if not name then name, n = s:match("^(.-) [xX×](%d+)$") end
    if name then return name, tonumber(n) end
    return s, nil
end

local function ItemName(itemID)
    if not itemID then return nil end
    local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID)
    if not name and GetItemInfo then name = GetItemInfo(itemID) end
    return Plain(name)
end

local function AuctionName(a)
    if not a.name and a.itemID then a.name = ItemName(a.itemID) end
    return a.name
end

-- Your auctions ----------------------------------------------------------------------------

-- Two auction houses exist in the client code: the classic one (GetAuctionItemInfo) and the
-- modern one (C_AuctionHouse). Forever uses the modern one, but both are handled.
local MODERN = C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions and true or false
local SOLD_STATUS = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1
local SOLD_NOTE = Enum and Enum.AuctionHouseNotification and Enum.AuctionHouseNotification.AuctionSold

local OnSold -- below

local function IsCommodity(itemKey, link)
    local info = C_AuctionHouse.GetItemKeyInfo and itemKey and C_AuctionHouse.GetItemKeyInfo(itemKey)
    if info and info.isCommodity ~= nil then return info.isCommodity end
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local stack = getInfo and itemKey and itemKey.itemID and select(8, getInfo(itemKey.itemID))
    if stack then return stack > 1 end
    return link == nil
end

local function SaleWithId(id)
    for _, s in ipairs(DB.sales) do if s.id == id then return true end end
    return false
end

local function ScanOwnedModern()
    local list = {}
    local seenIds = {}
    for i = 1, C_AuctionHouse.GetNumOwnedAuctions() or 0 do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info then
            local id = info.auctionID
            local itemID = info.itemKey and info.itemKey.itemID
            if info.status == SOLD_STATUS then
                -- Sold and waiting for the mail. If we had it as up for sale and never heard
                -- the sale, log it now.
                if id and not seenIds[id] and not SaleWithId(id) then
                    for _, a in ipairs(DB.auctions) do
                        if a.id == id then OnSold(AuctionName(a), id) break end
                    end
                end
            else
                local q = info.quantity or 1
                local buy = info.buyoutAmount or 0
                local commodity = IsCommodity(info.itemKey, info.itemLink)
                list[#list + 1] = {
                    id = id, itemID = itemID, name = Strip(info.itemLink) or ItemName(itemID),
                    link = info.itemLink, count = q, commodity = commodity or nil,
                    unit = commodity and buy or nil, buyout = commodity and buy * q or buy,
                    bid = info.bidAmount or 0, minBid = 0,
                }
            end
            if id then seenIds[id] = true end
        end
    end
    DB.auctions = list
    Trace("owned auctions:", #list)
end

local function ScanOwnedClassic()
    local n = GetNumAuctionItems("owner") or 0
    local list = {}
    for i = 1, n do
        local name, _, count, _, _, _, _, minBid, _, buyout, bidAmount, _, _, _, _, saleStatus =
            GetAuctionItemInfo("owner", i)
        if not name then return end -- not loaded yet; another update follows
        if saleStatus ~= 1 then     -- 1 = already sold, waiting for the mail
            list[#list + 1] = {
                name = name, link = GetAuctionItemLink("owner", i), count = count or 1,
                minBid = minBid or 0, buyout = buyout or 0, bid = bidAmount or 0,
            }
        end
    end
    DB.auctions = list
    Trace("owned auctions:", #list)
end

-- Posting: remember the auction straight away, as a fallback until the Auctions tab is opened.
local posts = {} -- posted, waiting for the server to say which auction ID they got

local function Remember(a)
    table.insert(DB.auctions, a)
    posts[#posts + 1] = a
    Trace("posted:", a.name, a.count, a.buyout)
end

local function LocName(item)
    if not item then return nil end
    local ok, name = pcall(C_Item.GetItemName, item)
    local ok2, link = pcall(C_Item.GetItemLink, item)
    return ok and Plain(name) or nil, ok2 and Plain(link) or nil
end

local function OnPostItem(item, _, quantity, bid, buyout)
    local name, link = LocName(item)
    if not name then return end
    Remember({ name = name, link = link, count = quantity or 1, buyout = buyout or 0, bid = 0, minBid = bid or 0 })
end

local function OnPostCommodity(item, _, quantity, unitPrice)
    local name, link = LocName(item)
    if not name then return end
    quantity = quantity or 1
    Remember({ name = name, link = link, count = quantity, commodity = true, unit = unitPrice or 0,
               buyout = (unitPrice or 0) * quantity, bid = 0, minBid = 0 })
end

local function OnPostClassic(minBid, buyout, _, stackSize, numStacks)
    local ok, name, _, count = pcall(GetAuctionSellItemInfo)
    if not ok or not name then return end
    for _ = 1, numStacks or 1 do
        Remember({ name = name, count = stackSize or count or 1, minBid = minBid or 0, buyout = buyout or 0, bid = 0 })
    end
end

local function OnAuctionCreated(id)
    local a = table.remove(posts, 1)
    if a and id then a.id = id end
end

-- Sales ------------------------------------------------------------------------------------

-- What one auction is worth if `sold` of its items went.
local function PriceOf(a, sold)
    if a.unit and a.unit > 0 then return a.unit * (sold or a.count or 1) end
    if a.buyout > 0 then return a.buyout end
    return math.max(a.bid or 0, a.minBid or 0)
end

function OnSold(name, id, sold)
    name = name and Strip(name)
    if not name and not id then return end
    -- The same sale heard twice (the chat line and the auction house notice): keep one.
    for i = 1, math.min(3, #DB.sales) do
        local s = DB.sales[i]
        if time() - s.t < 5 and (s.id == nil or id == nil) and (s.name == name or (id and s.id == id)) then
            if id and not s.id then s.id = id end
            return
        end
    end

    local sale = { name = name, t = time(), pending = true, id = id }
    local pick, pickPrice, prices = nil, nil, {}
    for i, a in ipairs(DB.auctions) do
        if id and a.id == id then pick, pickPrice, prices = i, PriceOf(a, sold), {} break end
        if name and AuctionName(a) == name then
            local p = PriceOf(a, sold)
            prices[p] = true
            if not pickPrice or p < pickPrice then pick, pickPrice = i, p end
        end
    end
    if pick then
        local a = DB.auctions[pick]
        sale.name = sale.name or AuctionName(a)
        sale.link, sale.price = a.link, pickPrice
        sale.count = sold or a.count
        if sold and a.unit and sold < (a.count or 1) then
            a.count = a.count - sold      -- only part of a stack of goods went
            a.buyout = a.unit * a.count
            sale.partial = true
        else
            table.remove(DB.auctions, pick)
        end
        if next(prices, next(prices)) then sale.guess = true end
    else
        sale.count = sold
    end
    if not sale.name then return end
    Trace("sold:", sale.name, sale.count, sale.price, id)
    AddSale(sale)
    Popup()
end

-- The mailbox ------------------------------------------------------------------------------

local SUBJECT = ToPattern(AUCTION_SOLD_MAIL_SUBJECT or "Auction successful: %s")

local function Seen(key, arrived)
    for _, e in ipairs(DB.seen) do
        if e.k == key and math.abs(e.a - arrived) < 1800 then return true end
    end
    return false
end

-- A sale mail we haven't counted before: fix up the guessed sale, or log one made while away.
-- `exact` is true when the mail's invoice was readable (real price, buyer); otherwise only the
-- subject and the gold are known, and a later look at the opened mail fills in the rest.
local function FromMail(itemName, bid, buyer, net, arrived, count, exact)
    local match
    for i = #DB.sales, 1, -1 do -- oldest first
        local s = DB.sales[i]
        if not s.confirmed and s.name == itemName and s.t <= arrived + 300 and (exact or not s.mailed) then
            if exact and s.price == bid then match = s break end
            match = match or s
        end
    end
    if match then
        match.net, match.mailed, match.pending = net, true, nil
        match.count = count or match.count
        if exact then
            match.price, match.buyer = bid, buyer
            match.confirmed, match.guess = true, nil
        end
        return false
    end
    AddSale({ name = itemName, price = bid or math.floor(net / (1 - CUT)), net = net, buyer = buyer,
              count = count, t = arrived, confirmed = exact or nil, mailed = true, away = true })
    return true
end

local function ScanMail()
    local n = Plain(GetInboxNumItems()) or 0
    local now, total, fresh = time(), 0, 0
    for i = 1, n do
        local _, _, _, subject, money, cod, daysLeft = GetInboxHeaderInfo(i)
        money, cod, daysLeft = Plain(money) or 0, Plain(cod) or 0, Plain(daysLeft) or MAIL_DAYS
        total = total + money
        local kind, itemName, buyer, bid, _, deposit, consignment, _, _, count = GetInboxInvoiceInfo(i)
        kind, itemName, buyer, bid = Plain(kind), Plain(itemName), Plain(buyer), Plain(bid)
        local arrived = now - (MAIL_DAYS - daysLeft) * 86400
        local net, exact
        if kind == "seller" and itemName and bid then
            exact = true
            net = bid + (Plain(deposit) or 0) - (Plain(consignment) or 0)
            count = Plain(count)
        else
            -- The invoice isn't loaded until a mail is opened; the subject still says what sold.
            local s = Plain(subject)
            local fromSubject = s and s:match(SUBJECT)
            if fromSubject and money > 0 then
                itemName, count = NameAndCount(fromSubject)
                bid, buyer, net = nil, nil, money
            else
                itemName = nil
            end
        end
        if itemName then
            local key = (exact and "I|" or "S|") .. itemName .. "|" .. net
            if not Seen(key, arrived) then
                table.insert(DB.seen, { k = key, a = arrived })
                if FromMail(itemName, bid, buyer, net, arrived, count, exact) then fresh = fresh + 1 end
            end
        end
    end
    -- Forget counted mails once they're past the 30 days.
    for i = #DB.seen, 1, -1 do
        if now - DB.seen[i].a > (MAIL_DAYS + 1) * 86400 then table.remove(DB.seen, i) end
    end
    -- Sale mail takes up to an hour; anything older that still hasn't matched has surely come.
    for _, s in ipairs(DB.sales) do
        if s.pending and now - s.t > LATE then s.pending = nil end
    end
    DB.mail = { total = total, count = n, at = now }
    Trace("mailbox:", n, "letters,", total, "copper")
    if fresh > 0 then Popup() else Refresh() end
end

-- The hour's wait --------------------------------------------------------------------------

-- Once a second: keep the countdowns moving, and say in chat when a sale's mail is due.
local function Tick()
    if not DB then return end
    local due, gold = {}, 0
    for _, s in ipairs(DB.sales) do
        if s.pending and not s.dueSaid and DueIn(s) <= 0 then
            s.dueSaid = true
            due[#due + 1] = s
            gold = gold + Net(s.price)
        end
    end
    if #due > 0 and DB.opts.remind then
        if #due == 1 then
            local s = due[1]
            Say(("the gold for %s%s (%s) should be in your mailbox now."):format(s.link or s.name,
                (s.count or 1) > 1 and (" x" .. s.count) or "", s.price and Money(Net(s.price)) or "price in mail"))
        else
            Say(("the gold for %d sales (about %s) should be in your mailbox now."):format(#due, Money(gold)))
        end
        if PlaySound and SOUNDKIT and SOUNDKIT.TELL_MESSAGE then pcall(PlaySound, SOUNDKIT.TELL_MESSAGE) end
    end
    Refresh()
end

-- Events -----------------------------------------------------------------------------------

local ev = CreateFrame("Frame")
local registered, missing = {}, {}

-- Registering an event the client doesn't have throws, so try each one on its own.
local function Listen(event)
    if C_EventUtils and C_EventUtils.IsEventValid and not C_EventUtils.IsEventValid(event) then
        missing[#missing + 1] = event
        return
    end
    if pcall(ev.RegisterEvent, ev, event) then registered[#registered + 1] = event
    else missing[#missing + 1] = event end
end

local function Hook(tbl, name, fn)
    if tbl and type(tbl[name]) == "function" then
        if tbl == _G then hooksecurefunc(name, fn) else hooksecurefunc(tbl, name, fn) end
        return true
    end
end

local hooked = {}

local handlers = {}
function handlers.CHAT_MSG_SYSTEM(msg)
    msg = Plain(msg)
    local name = type(msg) == "string" and msg:match(SOLD)
    if name then OnSold(name) end
end
function handlers.AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION(note, text, id)
    note, text, id = Plain(note), Plain(text), Plain(id)
    Trace("AH notice", note, text, id)
    if SOLD_NOTE == nil or note ~= SOLD_NOTE then return end
    local name, n = NameAndCount(text)
    OnSold(name, id, n)
end
function handlers.OWNED_AUCTIONS_UPDATED() ScanOwnedModern() end
function handlers.AUCTION_OWNED_LIST_UPDATE() ScanOwnedClassic() end
function handlers.AUCTION_HOUSE_AUCTION_CREATED(id) OnAuctionCreated(Plain(id)) end
function handlers.MAIL_SHOW() ScanMail() end
function handlers.MAIL_INBOX_UPDATE() ScanMail() end
function handlers.PLAYER_REGEN_ENABLED()
    if popupLater then popupLater = false Popup() end
end

ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON then return end
        Init()
        self:UnregisterEvent("ADDON_LOADED")
        for _, e in ipairs({ "CHAT_MSG_SYSTEM", "MAIL_SHOW", "MAIL_INBOX_UPDATE", "PLAYER_REGEN_ENABLED" }) do
            Listen(e)
        end
        if MODERN then
            Listen("AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION")
            Listen("OWNED_AUCTIONS_UPDATED")
            Listen("AUCTION_HOUSE_AUCTION_CREATED")
            hooked.PostItem = Hook(C_AuctionHouse, "PostItem", OnPostItem)
            hooked.PostCommodity = Hook(C_AuctionHouse, "PostCommodity", OnPostCommodity)
        else
            Listen("AUCTION_OWNED_LIST_UPDATE")
            hooked.PostAuction = Hook(_G, "PostAuction", OnPostClassic)
            hooked.StartAuction = Hook(_G, "StartAuction", OnPostClassic)
        end
        if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(1, function() pcall(Tick) end) end
        return
    end
    local h = handlers[event]
    if h then
        local ok, err = pcall(h, ...)
        if not ok then Say("|cffff6060error in " .. event .. ": " .. tostring(err) .. "|r") end
    end
end)

-- Slash commands ---------------------------------------------------------------------------

local function Status()
    Say(("auction house: %s.  Listening to %d events%s."):format(MODERN and "modern" or "classic",
        #registered, #missing > 0 and (" (not on this client: " .. table.concat(missing, ", ") .. ")") or ""))
    local h = {}
    for k, v in pairs(hooked) do if v then h[#h + 1] = k end end
    Say("watching posts through: " .. (#h > 0 and table.concat(h, ", ") or "nothing"))
    Say(("remembers %d of your auctions, %d sales logged."):format(#DB.auctions, #DB.sales))
    if DB.mail then
        Say(("mailbox last counted %s: %d letters, %s."):format(date("%d/%m %H:%M", DB.mail.at), DB.mail.count, Money(DB.mail.total)))
    else
        Say("mailbox not counted yet; open a mailbox.")
    end
end

SLASH_STRYGUARDLEDGER1 = "/ledger"
SLASH_STRYGUARDLEDGER2 = "/ahsold"
SlashCmdList.STRYGUARDLEDGER = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "popup" or msg == "popup on" or msg == "popup off" then
        if msg == "popup" then DB.opts.popup = not DB.opts.popup else DB.opts.popup = msg == "popup on" end
        Say("pop up on a sale: " .. (DB.opts.popup and "on" or "off"))
    elseif msg == "remind" or msg == "remind on" or msg == "remind off" then
        if msg == "remind" then DB.opts.remind = not DB.opts.remind else DB.opts.remind = msg == "remind on" end
        Say("say in chat when sale mail is due: " .. (DB.opts.remind and "on" or "off"))
    elseif msg == "clear" then
        wipe(DB.sales)
        Say("sales log cleared.")
        Refresh()
    elseif msg == "test" then
        -- Sold 59 minutes ago, so its mail comes due in a minute.
        AddSale({ name = "Linen Cloth", count = 20, price = 4250, t = time() - DELAY + 60, pending = true, test = true })
        Say("added a pretend sale, its mail due in a minute. /ledger clear removes it.")
        Popup()
    elseif msg == "status" then
        Status()
    elseif msg == "trace" then
        DB.opts.trace = not DB.opts.trace
        Say("trace " .. (DB.opts.trace and "on: auction and mail events print here." or "off."))
    elseif msg == "help" then
        Say("/ledger opens the window.  /ledger popup on|off  /ledger remind on|off  /ledger clear  /ledger test  /ledger status  /ledger trace")
    else
        Build()
        f:SetShown(not f:IsShown())
    end
end
