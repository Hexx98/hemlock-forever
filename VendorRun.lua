if (select(2, UnitClass("player"))) ~= "ROGUE" then return end

--[[*** Hemlock Forever: the vendor run ***]]--
-- Walk up to a poison vendor and Hemlock buys everything your thresholds imply, then asks
-- whether to make it. The shape of the feature comes from two facts about the client:
--
--  * Purchases do not land in your bags when BuyMerchantItem returns; they arrive later on
--    BAG_UPDATE. Hemlock already tracks that with buyTable.OnQueue and re-enables its
--    buttons when the queue drains. That drain is the signal to move on to crafting.
--  * Crafting needs a hardware event and the Poisons window open - see the Crafting
--    section below, which records what was measured. So the buy half runs by itself and
--    the craft half rides on a confirmation click, one poison at a time.
--
-- It buys EVERYTHING first and only then opens the Poisons window, rather than looping
-- poison by poison. That matters: opening ProfessionsFrame may well evict MerchantFrame,
-- and this ordering means we are finished with the merchant before we find out.

local api = Hemlock.api
local GetItemCount = api.GetItemCount
local GetItemInfo = api.GetItemInfo
local GetMerchantItemInfo = api.GetMerchantItemInfo
local GetCoinTextureString = api.GetCoinTextureString
local PoisonsWindowReady = api.PoisonsWindowReady

local DRAIN_TIMEOUT = 10   -- seconds to wait for purchases to show up before giving up on them
local CRAFT_POLL    = 0.4  -- how often to check whether a craft has finished
local CRAFT_SETTLE  = 2    -- grace period for a cast to appear after CraftRecipe
local CRAFT_TIMEOUT = 120  -- hard stop, so a stuck craft cannot leave the run hanging
local CRAFT_LAND    = 2    -- how long to keep looking for the poison after the cast ends

local function ItemName(itemID)
	return (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID))
		or GetItemInfo(itemID)
		or ("item:" .. itemID)
end

local function Copper(amount)
	return GetCoinTextureString(math.floor(amount + 0.5))
end

--[[*** Trace ***]]--
-- The craft phase writes what it does to SavedVariables, where it can be read off disk
-- after a /reload. Chat is no good for this: the failures worth finding here are silent
-- Lua errors, BugGrabber is deliberately quietened in this install, and there is no way to
-- copy chat text out of the client anyway. Capped, and reset at the start of each run.
local TRACE_MAX = 300
local BUILD = "1.3.0-dev1" -- bumped by hand; the TOC version can be served stale from launch
Hemlock.build = BUILD

-- Diagnostics are gated on this rather than on the TOC version, which can be served from a
-- cache dating back to client launch and so cannot be trusted to say what is running.
function Hemlock:IsDev()
	return (self.build or ""):find("dev") and true or false
end

function Hemlock:VRLog(fmt, ...)
	if not (self.db and self.db.profile) then return end
	local t = self.db.profile.vrTrace
	if not t then t = {} ; self.db.profile.vrTrace = t end
	local ok, line = pcall(string.format, fmt, ...)
	tinsert(t, ("%8.1f  %s"):format(GetTime() % 100000, ok and line or tostring(fmt)))
	while #t > TRACE_MAX do tremove(t, 1) end
end

function Hemlock:VRTraceReset(why)
	if not (self.db and self.db.profile) then return end
	-- Deliberately does not clear. Wiping on each run start meant a later run destroyed the
	-- evidence from the one actually being investigated; TRACE_MAX bounds the size instead.
	self.db.profile.vrTrace = self.db.profile.vrTrace or {}
	self:VRLog("=== %s === build=%s", tostring(why), BUILD)
	-- Which craft entry points this client actually has, so the next attempt is not a guess.
	self:VRLog("api: CraftRecipe=%s OpenRecipe=%s DoTradeSkill=%s SetRepeat=%s GetSchematic=%s",
		tostring(C_TradeSkillUI.CraftRecipe ~= nil),
		tostring(C_TradeSkillUI.OpenRecipe ~= nil),
		tostring(DoTradeSkill ~= nil),
		tostring(C_TradeSkillUI.SetRecipeRepeatCount ~= nil),
		tostring(C_TradeSkillUI.GetRecipeSchematic ~= nil))
end

-- What PoisonsWindowReady() is made of, so a false can be attributed rather than guessed.
function Hemlock:VRLogWindow(where)
	local info = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
	self:VRLog("%s: ready=%s shown=%s profession=%s tradeskillready=%s",
		where,
		tostring(PoisonsWindowReady()),
		tostring(ProfessionsFrame and ProfessionsFrame:IsShown()),
		tostring(info and info.professionID),
		tostring(C_TradeSkillUI.IsTradeSkillReady and C_TradeSkillUI.IsTradeSkillReady()))
end

--[[*** Recipe cache ***]]--
-- Recipes are only readable while the Poisons window is open, and at a vendor it is shut.
-- So remember each poison's reagents the same way Hemlock already remembers its rank, and
-- plan the shopping list from that instead of opening the window to ask.

-- Read a poison's recipe from the Poisons window and remember it. Returns the recipe and
-- why, if it could not: "closed" (window shut - expected at a vendor), "notlearned" (no
-- rank of it is known on this character) or "unreadable" (known, but the schematic came
-- back shapeless). Telling those apart matters: only one of them is a problem.
function Hemlock:ReadRecipeLive(poisonName)
	if not (self.db and self.db.profile) then return nil, "closed" end
	if not PoisonsWindowReady() then return nil, "closed" end
	local _, recipeID = self:GetMaxPoisonRank(poisonName)
	if not recipeID then return nil, "notlearned" end
	local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, recipeID, false)
	if not ok or type(schematic) ~= "table" then return nil, "unreadable" end
	local reagents = {}
	for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
		local reagent = slot.reagents and slot.reagents[1]
		if reagent and reagent.itemID then
			tinsert(reagents, {
				id = reagent.itemID,
				name = ItemName(reagent.itemID),
				count = slot.quantityRequired or 1,
			})
		end
	end
	-- A recipe with NO reagents is a real answer, not a failed read. The Reagent Economy
	-- legacy perk makes poisons cost nothing, and the schematic then reports zero reagent
	-- slots - confirmed in game 2026-12-22, where /hemdebug printed "reagent slots=0" for
	-- Deadly Poison IV while that same recipe crafted happily out of an empty bag.
	--
	-- Rejecting it was the bug: BuildVendorPlan fell back to the recipe cached from before
	-- the perk, so Hemlock went shopping for reagents the game no longer wants and then
	-- refused to craft, having divided an empty bag by the old quantities. Accepting it
	-- also replaces that stale cache entry, which is the only thing that clears it.
	--
	-- Still rejected: a schematic with no reagent list at all, which is a read that gave us
	-- nothing rather than a recipe that costs nothing. This runs behind PoisonsWindowReady,
	-- which demands IsTradeSkillReady and the Poisons profession, so a half-loaded window
	-- does not reach here in the first place.
	if #reagents == 0 and type(schematic.reagentSlotSchematics) ~= "table" then
		return nil, "unreadable"
	end
	local recipe = {
		id = recipeID,
		makes = math.max(schematic.quantityMin or 1, 1),
		reagents = reagents,
	}
	self.db.profile.recipeCache = self.db.profile.recipeCache or {}
	self.db.profile.recipeCache[poisonName] = recipe
	return recipe, "ok"
end

-- Kept for the hook in RefreshRankCache, which runs whenever the Poisons window opens.
function Hemlock:RememberRecipe(poisonName)
	self:ReadRecipeLive(poisonName)
end

function Hemlock:GetCachedRecipe(poisonName)
	local cache = self.db and self.db.profile and self.db.profile.recipeCache
	return cache and cache[poisonName]
end

-- Prefer a live read, which also keeps a run honest when you have trained a higher rank
-- since the cache was filled, and fall back to what we remembered.
function Hemlock:RefreshRecipe(poisonName)
	return self:ReadRecipeLive(poisonName) or self:GetCachedRecipe(poisonName)
end

--[[*** Planning ***]]--

-- Every poison that is short of its threshold, and the reagents that implies in total.
-- Reagent needs are summed across poisons, so two poisons wanting the same vials ask for
-- the sum rather than each ignoring the other.
function Hemlock:BuildVendorPlan()
	local plan, need, unknown, notLearned = {}, {}, {}, {}
	self:VRLog("BuildVendorPlan: windowready=%s ignorelowerranks=%s",
		tostring(PoisonsWindowReady()), tostring(self.db.profile.options.ignoreLowerRankPoisons))
	for poisonName, wanted in pairs(self.db.profile.poisonRequirements or {}) do
		if (wanted or 0) > 0 and not self.db.profile.dontUse[poisonName] then
			local have = self:GetPoisonsInInventory(poisonName)
			-- Spell out how "have" was arrived at. The live rank, the remembered rank and
			-- the count-every-rank fallback give different answers, and until now which one
			-- ran was invisible.
			local liveRank = self:GetMaxPoisonRank(poisonName)
			local cachedRank = self:GetCachedRank(poisonName)
			self:VRLog("  %s: wanted=%s have=%s short=%s rank=%s cachedrank=%s countof_rank=%s",
				tostring(poisonName), tostring(wanted), tostring(have), tostring(wanted - have),
				tostring(liveRank), tostring(cachedRank),
				tostring(liveRank and GetItemCount(liveRank) or "n/a"))
			if wanted - have > 0 then
				-- A live read when the window happens to be open, otherwise what we last
				-- remembered - which is the normal case, standing at a vendor.
				local recipe, status = self:ReadRecipeLive(poisonName)
				recipe = recipe or self:GetCachedRecipe(poisonName)
				if recipe then
					local toMake = math.ceil((wanted - have) / recipe.makes)
					tinsert(plan, { name = poisonName, recipe = recipe, wanted = wanted, have = have })
					for _, r in ipairs(recipe.reagents) do
						need[r.id] = (need[r.id] or 0) + r.count * toMake
					end
				elseif status == "notlearned" then
					-- Nothing to fix and nothing to fetch: you simply do not know it.
					tinsert(notLearned, poisonName)
				else
					tinsert(unknown, poisonName)
				end
			end
		end
	end

	-- Standalone reagents are nobody's ingredient: they just have a threshold of their own,
	-- so there is no recipe to read and nothing to make - they are bought and that is all.
	-- Folding them in here means a vendor run keeps Flash Powder stocked without the
	-- per-reagent autobuy toggle being set, which is what "restock" ought to mean.
	local reagents = {}
	for _, itemID in ipairs(self.reagentIDs or {}) do
		local itemName = ItemName(itemID)
		local wanted = (itemName and (self.db.profile.reagentRequirements or {})[itemName]) or 0
		if wanted > 0 and not self.db.profile.dontUse[itemName]
		   and not self.db.profile.autoBuy[itemName] then
			local have = GetItemCount(itemID)
			self:VRLog("  reagent %s: wanted=%s have=%s short=%s", tostring(itemName),
				tostring(wanted), tostring(have), tostring(wanted - have))
			if wanted - have > 0 then
				-- The full threshold: BuildShoppingList subtracts what the bags hold.
				need[itemID] = (need[itemID] or 0) + wanted
				tinsert(reagents, { id = itemID, name = itemName, wanted = wanted, have = have })
			end
		end
	end
	return plan, need, unknown, notLearned, reagents
end

-- Split the reagent shortfall into what this vendor sells and what it does not. A poison
-- vendor stocks all of it (Hemlock recognises one BY Deathweed, item 5173), so the second
-- list should normally be empty - it catches a vendor with a narrower stock.
function Hemlock:BuildShoppingList(need)
	local list, missing, total = {}, {}, 0
	for itemID, wantCount in pairs(need) do
		local short = wantCount - GetItemCount(itemID)
		if short > 0 then
			local name, index, unitPrice = ItemName(itemID), nil, 0
			for i = 1, GetMerchantNumItems() do
				if GetMerchantItemID(i) == itemID then
					local _, _, price, qty = GetMerchantItemInfo(i)
					index, unitPrice = i, (price or 0) / math.max(qty or 1, 1)
					break
				end
			end
			if index then
				total = total + unitPrice * short
				tinsert(list, { id = itemID, name = name, count = short, cost = unitPrice * short })
			else
				tinsert(missing, { name = name, count = short })
			end
		end
	end
	return list, missing, total
end

--[[*** The run ***]]--

StaticPopupDialogs["HEMLOCK_VENDORRUN"] = {
	text = "%s",
	button1 = YES,
	button2 = NO,
	OnAccept = function()
		local vr = Hemlock.vendorRun
		if vr and vr.pending then Hemlock:RunVendorBuy(vr.pending.list, vr.pending.total) end
	end,
	OnCancel = function() Hemlock.vendorRun = nil end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
	preferredIndex = 3,
}

-- Asked at the counter, the instant the purchase goes in, rather than after the wait for
-- it to arrive. It cannot do the crafting itself - the reagents are not in the bags yet and
-- the Poisons window is not open, and one click only ever carries one craft - so this is a
-- gate, not the craft. What it is worth: it appears with no delay at all, it holds you
-- still (movement cancels a craft cast, which is the real cost of wandering off), and the
-- click is spent opening the Poisons window from a genuine hardware event, where the
-- protected fallback is available too.
StaticPopupDialogs["HEMLOCK_STARTCRAFT"] = {
	text = "%s",
	button1 = YES,
	button2 = NO,
	OnAccept = function()
		local vr = Hemlock.vendorRun
		if not vr then return end
		vr.craftAsk, vr.craftOK = nil, true
		-- There is no reason to wait for the whole purchase to arrive. What has to be in the
		-- bags is the FIRST poison's reagents, and those were often there all along - the
		-- purchase is topping up the later ones. Measured on a real run: the wait for the
		-- bags to catch up was 2.3s, and the first poison was fully covered throughout it.
		local can, want = Hemlock:CraftableNow(vr.plan[1])
		local goNow = vr.buyDone or (want > 0 and can >= want)
		Hemlock:VRLog("startcraft: yes gonow=%s buydone=%s first can=%s want=%s",
			tostring(goNow), tostring(vr.buyDone), tostring(can), tostring(want))
		if goNow then
			-- Straight through. PrepareCraft opens the Poisons window from this very click,
			-- which is the only place that works, so nothing is deferred and nothing waits.
			Hemlock:FinishVendorBuy(nil, true)
		else
			-- Still owed something the first poison needs. Open the window on the click all
			-- the same, so that when the reagents land there is nothing left to wait for.
			Hemlock:WithPoisonsWindow(function() Hemlock:VRLogWindow("startcraft: window open") end, true)
			Hemlock:Print(Hemlock:L("vr_standstill"))
		end
	end,
	OnCancel = function()
		local vr = Hemlock.vendorRun
		if not vr then return end
		Hemlock:VRLog("craft declined at the counter")
		vr.craftAsk = nil
		vr.mode = "buy" -- keep the reagents, make nothing
		if vr.buyDone then Hemlock:FinishVendorBuy(nil, true) end
	end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
	preferredIndex = 3,
}

-- manual: triggered by /hemlock run rather than by walking up to a vendor, in which case
-- "off" is treated as "make" - you asked for it explicitly.
function Hemlock:StartVendorRun(manual)
	local mode = self.db.profile.options.vendorRun or "off"
	if mode == "off" then
		if not manual then return end
		mode = "make"
	end
	if self.vendorRun then
		-- A run still waiting for the Poisons window should give way to this fresh visit
		-- rather than blocking every later run.
		local p = self.vendorRun.phase
		if p == "opening" or p == "needwindow" or p == "asking" or self.vendorRun.craftAsk then
			StaticPopup_Hide("HEMLOCK_STARTCRAFT")
			self:ReportVendorRun()
		else
			return -- genuinely mid-run
		end
	end
	if not MerchantFrame:IsVisible() then
		if manual then self:Print(self:L("vr_novendor")) end
		return
	end

	self:VRTraceReset("vendor run start manual=" .. tostring(manual) .. " mode=" .. tostring(mode))
	local plan, need, unknown, notLearned, reagents = self:BuildVendorPlan()
	self:VRLog("plan=%d unknown=%d notlearned=%d reagents=%d", #plan, #unknown, #notLearned, #reagents)
	-- Deliberately no attempt to open the Poisons window here. Nothing in the buy half needs
	-- it, and opening it at the counter may well evict MerchantFrame - so plan from what is
	-- remembered and name what is missing; one click on that poison fixes it for good.
	-- Said quietly: not knowing a recipe is a standing fact about the character, not a
	-- fault in the run.
	for _, name in ipairs(notLearned) do
		self:PrintMessage(self:L("poison_not_learned", name))
	end
	if #unknown > 0 then
		-- Two different complaints, and printing both made the run contradict itself. With
		-- the window open the read genuinely failed; with it shut there is simply nothing
		-- remembered yet, which one click fixes.
		if PoisonsWindowReady() then
			self:Print(self:L("vr_unreadable", table.concat(unknown, ", ")))
		else
			self:Print(self:L("vr_needwindow", table.concat(unknown, ", ")))
		end
	end

	-- Priced before deciding there is nothing to do, because a run can have no poisons to
	-- make and still owe you a stack of Flash Powder.
	local list, missing, total = self:BuildShoppingList(need)
	self:VRLog("shoppinglist=%d missing=%d total=%s money=%s", #list, #missing, tostring(total), tostring(GetMoney()))
	if #plan == 0 and #list == 0 and #missing == 0 then
		-- Say so out loud on a manual run; a quiet note is enough at every vendor.
		if manual then self:Print(self:L("vr_nothing")) else self:PrintMessage(self:L("vr_nothing")) end
		return
	end

	-- Always announce a run that has work to do. Without this a run with nothing left to
	-- buy says nothing at all, so "did it even start?" is unanswerable.
	local intents = {}
	for _, entry in ipairs(plan) do
		tinsert(intents, (entry.wanted - entry.have) .. "x " .. entry.name)
	end
	for _, entry in ipairs(reagents) do
		tinsert(intents, (entry.wanted - entry.have) .. "x " .. entry.name)
	end
	self:Print(self:L("vr_start", table.concat(intents, ", ")))

	self.vendorRun = { phase = "planning", mode = mode, plan = plan, missing = missing,
	                   spent = 0, made = {}, manual = manual }

	if #list == 0 then
		-- manual, not true: a run the player started by clicking still has the click on the
		-- stack here, but one started by the timer in MERCHANT_SHOW does not.
		self:FinishVendorBuy(nil, manual) -- nothing to buy; everything is already in the bags
		return
	end
	if total > GetMoney() then
		self:Print(self:L("vr_broke", Copper(total) .. " (" .. self:L("vr_haveword") .. " " .. Copper(GetMoney()) .. ")"))
		self.vendorRun = nil
		return
	end

	-- Spending is silent under the cap and asks above it, so a threshold set wrong months
	-- ago cannot quietly empty your bags.
	local cap = self.db.profile.options.vendorRunGoldCap or 0
	if cap > 0 and total > cap then
		local lines = {}
		for _, entry in ipairs(list) do tinsert(lines, entry.count .. "x " .. entry.name) end
		self.vendorRun.pending = { list = list, total = total }
		StaticPopup_Show("HEMLOCK_VENDORRUN",
			self:L("vr_confirm", "\n" .. table.concat(lines, "\n")
				.. "\n\n" .. self:L("vr_total") .. ": " .. Copper(total)))
	else
		self:RunVendorBuy(list, total)
	end
end

function Hemlock:RunVendorBuy(list, total)
	local vr = self.vendorRun
	if not vr then return end
	vr.pending = nil
	vr.phase = "buying"

	-- Snapshot before buying: the drain detection in BAG_UPDATE works off the difference
	-- between this and what the bags hold later.
	for _, entry in ipairs(list) do
		self.buyTable.InitialInventory[entry.name] = GetItemCount(entry.id)
	end
	for _, entry in ipairs(list) do
		self.buyTable.OnQueue[entry.name] = (self.buyTable.OnQueue[entry.name] or 0) + entry.count
		if self:BuyVendorItem(entry.name, entry.count) == false then
			self.buyTable.OnQueue[entry.name] = nil
			tinsert(vr.missing, { name = entry.name, count = entry.count })
		else
			vr.spent = vr.spent + (entry.cost or 0)
		end
	end
	self:PrintMessage(self:L("vr_buying", Copper(vr.spent)))
	vr.drainTimer = self:ScheduleTimer(function() Hemlock:FinishVendorBuy(true) end, DRAIN_TIMEOUT)

	-- Ask now, not when the bags catch up. Note the phase stays "buying": BAG_UPDATE and
	-- MERCHANT_CLOSED both test for it, and a phase of its own here would have thrown away
	-- the one moment the drain is detectable.
	if vr.mode == "make" and #vr.plan > 0 then
		vr.craftAsk = true
		pcall(PlaySound, SOUNDKIT and SOUNDKIT.READY_CHECK)
		StaticPopup_Show("HEMLOCK_STARTCRAFT", self:L("vr_startcraft", #vr.plan))
	end
end

-- Called when the buy queue drains (from BAG_UPDATE), when the vendor closes, or on the
-- timeout above. Crafting does not need the merchant, so a closed vendor is not a reason
-- to stop here.
-- fromClick: whether a real click or keypress is still on the stack, which decides whether
-- the Poisons window can be opened from code at all. The drain timer and BAG_UPDATE pass
-- nothing; the prompts at the counter pass true.
function Hemlock:FinishVendorBuy(timedOut, fromClick)
	local vr = self.vendorRun
	if not vr or (vr.phase ~= "buying" and vr.phase ~= "planning") then return end
	if vr.drainTimer then self:CancelTimer(vr.drainTimer, true); vr.drainTimer = nil end
	if timedOut then self:PrintMessage(self:L("vr_slow")) end

	-- Purchases still in flight. Closing the vendor, or opening the Poisons window (which
	-- can evict MerchantFrame and so fire MERCHANT_CLOSED), must not start a craft with half
	-- the reagents in the bags. The queue drain or the timeout calls back.
	local outstanding = 0
	for _ in pairs(self.buyTable.OnQueue) do outstanding = outstanding + 1 end
	if outstanding > 0 and not timedOut then
		-- Crafting with half the reagents would quietly make fewer poisons than asked for,
		-- so this normally waits. But there is nothing to wait for if the next poison is
		-- already covered: its casts take seconds each, and every poison is re-measured
		-- before it is asked about, so the rest of the purchase lands long before its turn.
		local can, want = self:CraftableNow(vr.plan[(vr.index or 0) + 1])
		if not (want > 0 and can >= want) then
			self:VRLog("FinishVendorBuy: %d in flight, next poison can=%s want=%s - waiting",
				outstanding, tostring(can), tostring(want))
			vr.drainTimer = self:ScheduleTimer(function() Hemlock:FinishVendorBuy(true) end, DRAIN_TIMEOUT)
			return
		end
		self:VRLog("FinishVendorBuy: %d in flight but the next poison is covered - going on", outstanding)
	end

	if vr.craftAsk then
		-- The purchase arrived while the player still had the question in front of them.
		-- Record it and stop here: their answer picks the run back up. Nothing is lost by
		-- waiting, and the merchant is not needed from here on.
		self:VRLog("FinishVendorBuy: drained with the question still open")
		vr.buyDone = true
		return
	end
	if vr.mode ~= "make" or #vr.plan == 0 then
		-- Nothing to craft: a reagents-only run ends here rather than opening the Poisons
		-- window for show.
		self:ReportVendorRun()
		return
	end
	-- A gap of a few seconds follows while the Poisons window opens, and nothing on screen
	-- says a prompt is coming. Print, not PrintMessage: this is the warning that makes the
	-- popup make sense. Skipped when the question at the counter already gave it.
	if not vr.craftOK then self:Print(self:L("vr_prepping")) end
	self:PrepareCraft(fromClick)
end

--[[*** Crafting ***]]--
-- Proven in game on 2026-12-05, by tracing to SavedVariables:
--
--  * C_TradeSkillUI.CraftRecipe is ACCEPTED and silently makes nothing unless it is called
--    inside a hardware event - a real click or keypress. pcall returns true either way and
--    no error is raised, so this is invisible without measuring item counts afterwards.
--  * One hardware event buys exactly ONE craft. Chaining the next poison off the end of the
--    previous cast, from a timer, silently makes nothing - which is why a run once made the
--    first poison and skipped the second.
--  * The Poisons window must ALSO be open. Crafting with it shut makes nothing even inside
--    a hardware event.
--
-- So every poison gets its own confirmation popup, and the player's click on OK is the
-- hardware event the call rides in on. Nothing may be deferred between that click and
-- CraftRecipe - not even a zero-second C_Timer hop, which is enough to lose the event.
--
-- Opening the window is attempted from code first: C_TradeSkillUI.OpenTradeSkill is known
-- to work unprivileged on this client. If it turns out to need an event too, the player is
-- asked, and their click covers it.

-- How many of this poison could be made from what the bags hold this instant, and how
-- many are actually wanted. Used to decide whether a run still owes the FIRST poison
-- anything, which is all that has to be true before the asking can start.
function Hemlock:CraftableNow(entry)
	local recipe = entry and (self:RefreshRecipe(entry.name) or entry.recipe)
	if not recipe then return 0, 0 end
	local have = self:GetPoisonsInInventory(entry.name)
	local want = math.max(math.ceil(((entry.wanted or 0) - have) / recipe.makes), 0)
	local can = want
	for _, r in ipairs(recipe.reagents) do
		can = math.min(can, math.floor(GetItemCount(r.id) / r.count))
	end
	return can, want
end

local function IsCrafting()
	if UnitCastingInfo("player") then return true end
	if UnitChannelInfo and UnitChannelInfo("player") then return true end
	local ok, repeating = pcall(C_TradeSkillUI.IsRecipeRepeating)
	return (ok and repeating) and true or false
end

StaticPopupDialogs["HEMLOCK_CRAFT"] = {
	text = "%s",
	button1 = YES,
	button2 = NO,
	-- This is the hardware event. Call CraftRecipe straight from here.
	OnAccept = function() Hemlock:DoPendingCraft() end,
	OnCancel = function()
		-- Declining one poison skips it; the rest of the run carries on.
		Hemlock:VRLog("craft declined, skipping to the next")
		Hemlock:AskNextCraft()
	end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
	preferredIndex = 3,
}

StaticPopupDialogs["HEMLOCK_OPENPOISONS"] = {
	text = "%s",
	button1 = YES,
	button2 = NO,
	OnAccept = function()
		-- A click, so CastSpellByName is available here even where OpenTradeSkill was not.
		Hemlock:WithPoisonsWindow(function() Hemlock:AskNextCraft() end, true)
	end,
	OnCancel = function() Hemlock:ReportVendorRun() end,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
	preferredIndex = 3,
}

-- Get the Poisons window open, then start asking poison by poison.
function Hemlock:PrepareCraft(fromClick)
	local vr = self.vendorRun
	if not vr then return end
	vr.phase = "opening"
	vr.index = 0
	self:VRLogWindow("PrepareCraft")
	-- A click that STARTS a run is a hardware event going spare. The planning, the window
	-- check and the arming all happen inside it and then it is gone, so the player had to
	-- click once to start and again to craft the first poison - which reads as the button
	-- needing a double click, and is exactly what it looked like in game on 2026-12-23.
	-- Only set when the window is ALREADY ready: that is the case where the callback below
	-- runs synchronously, still inside this event. Anything that has to wait for the window
	-- to open has lost the event by the time it arms, and must ask for a fresh click.
	vr.fromClick = (fromClick and PoisonsWindowReady()) and true or nil
	local status = self:WithPoisonsWindow(function() Hemlock:AskNextCraft() end, fromClick)
	local function askForTheWindow()
		local v = Hemlock.vendorRun
		if v and v.phase == "opening" then
			Hemlock:VRLogWindow("PrepareCraft: could not open it, asking the player")
			v.phase = "needwindow"
			pcall(PlaySound, SOUNDKIT and SOUNDKIT.READY_CHECK)
			StaticPopup_Show("HEMLOCK_OPENPOISONS", Hemlock:L("vr_openask"))
		end
	end
	if status == "noclick" then
		-- Nothing was tried and nothing is going to become ready on its own, so ask at once
		-- rather than making the player watch three seconds of nothing happen.
		askForTheWindow()
	else
		-- Opened from a click the window is ready in about a tenth of a second, so there is
		-- no point waiting long before asking the player for a click instead. A window that
		-- was already open has set the phase to "asking" and the guard above sees that.
		self:ScheduleTimer(askForTheWindow, 3)
	end
end

function Hemlock:AskNextCraft()
	local ok, err = pcall(function() Hemlock:AskNextCraftBody() end)
	if not ok then
		self:VRLog("ERROR AskNextCraft: %s", tostring(err))
		self:Print("|cffff5555Hemlock craft error:|r " .. tostring(err))
		self:ReportVendorRun()
	end
end

function Hemlock:AskNextCraftBody()
	local vr = self.vendorRun
	if not vr then return end
	vr.phase = "asking"
	if vr.craftGuard then self:CancelTimer(vr.craftGuard, true); vr.craftGuard = nil end

	-- Walk forward to the next poison that still needs making, re-measuring as we go. The
	-- plan was a wish: a purchase can fall short, and two poisons can want the same vials.
	while true do
		-- Normally step to the next poison; on a retry, ask about the same one again. The
		-- amount is re-measured below either way, so a retry asks only for what is left.
		if vr.retry then
			vr.retry = nil
		else
			vr.index = (vr.index or 0) + 1
		end
		local entry = vr.plan[vr.index]
		if not entry then
			self:VRLog("AskNext: plan exhausted at index %d", vr.index)
			self:ReportVendorRun()
			return
		end
		local recipe = self:RefreshRecipe(entry.name) or entry.recipe
		if not recipe then
			-- Would otherwise error on recipe.makes and take the chain down silently.
			self:VRLog("AskNext[%d]: NO RECIPE for %s - skipping", vr.index, tostring(entry.name))
		else
			local have = self:GetPoisonsInInventory(entry.name)
			local toMake = math.max(math.ceil(((entry.wanted or 0) - have) / recipe.makes), 0)
			self:VRLog("AskNext[%d]: %s recipeid=%s have=%s wanted=%s toMake=%s",
				vr.index, tostring(entry.name), tostring(recipe.id), tostring(have),
				tostring(entry.wanted), tostring(toMake))
			for _, r in ipairs(recipe.reagents) do
				local held = GetItemCount(r.id)
				local capped = math.floor(held / r.count)
				self:VRLog("    reagent %s(%s) need=%s held=%s caps=%s",
					tostring(r.name), tostring(r.id), tostring(r.count), tostring(held), tostring(capped))
				toMake = math.min(toMake, capped)
			end
			if toMake > 0 then
				local rankName = self:GetMaxPoisonRank(entry.name) or entry.name
				vr.pending = { name = entry.name, rank = rankName, recipe = recipe,
				               toMake = toMake, before = have }
				-- One shot, whichever branch below is taken, so a click cannot be banked and
				-- spent later when it is long dead.
				local spendClick = vr.fromClick
				vr.fromClick = nil
				-- A reagentless recipe is one the game will clamp to a single item however
				-- many are asked for, so this poison is going to cost toMake clicks no
				-- matter what. Put them on the button instead of on a dialog per craft.
				if #recipe.reagents == 0 and self:ArmCraftButton(rankName, toMake) then
					self:VRLog("AskNext[%d]: armed the button for %dx %s", vr.index, toMake,
						tostring(rankName))
					if spendClick then
						self:VRLog("AskNext[%d]: spending the starting click on it", vr.index)
						self:DoPendingCraft()
						self:SetCraftButtonBusy()
					end
					return
				end
				self:VRLog("AskNext[%d]: asking to craft %dx %s", vr.index, toMake, tostring(rankName))
				-- A popup that opens while you are looking at the vendor's wares is easy to
				-- miss, and the run waits on it, so make a noise about it.
				pcall(PlaySound, SOUNDKIT and SOUNDKIT.READY_CHECK)
				StaticPopup_Show("HEMLOCK_CRAFT", self:L("vr_craftask", toMake .. "x " .. rankName))
				return
			end
			self:VRLog("AskNext[%d]: nothing to make, moving on", vr.index)
		end
	end
end

-- Called from the popup's OK button. Everything here runs inside that click: do not defer
-- any part of it, or CraftRecipe goes back to silently making nothing.
function Hemlock:DoPendingCraft()
	local vr = self.vendorRun
	if not (vr and vr.pending) then
		self:VRLog("DoPendingCraft: nothing pending")
		return
	end
	local pend = vr.pending
	vr.pending = nil
	vr.phase = "crafting"
	-- expected and the reagent snapshot are only used to work out afterwards what really
	-- happened: whether the poison arrived late, or never got made at all.
	local reagentsBefore = {}
	for _, r in ipairs(pend.recipe.reagents) do reagentsBefore[r.id] = GetItemCount(r.id) end
	vr.crafting = { name = pend.name, before = pend.before, expected = pend.toMake,
	                recipe = pend.recipe, reagentsBefore = reagentsBefore }
	vr.waited, vr.sawCast, vr.settled = 0, false, 0
	-- Re-armed per craft rather than per run, so a long queue cannot trip the leash and
	-- report a run finished while it is still casting.
	if vr.craftGuard then self:CancelTimer(vr.craftGuard, true) end
	vr.craftGuard = self:ScheduleTimer(function() Hemlock:ReportVendorRun() end, CRAFT_TIMEOUT)
	if C_TradeSkillUI.OpenRecipe then pcall(C_TradeSkillUI.OpenRecipe, pend.recipe.id) end
	local craftOk, craftErr = pcall(C_TradeSkillUI.CraftRecipe, pend.recipe.id, pend.toMake)
	self:VRLog("CraftRecipe(%s, %d) ok=%s err=%s windowready=%s",
		tostring(pend.recipe.id), pend.toMake, tostring(craftOk), tostring(craftErr),
		tostring(PoisonsWindowReady()))
	self:ScheduleTimer(function() Hemlock:WaitForCraft() end, CRAFT_POLL)
end

-- One poison at a time: a second CraftRecipe while the first is still casting would cut it
-- short, which would quietly skip every poison but the first.
function Hemlock:WaitForCraft()
	local ok, err = pcall(function() Hemlock:WaitForCraftBody() end)
	if not ok then
		self:VRLog("ERROR WaitForCraft: %s", tostring(err))
		self:Print("|cffff5555Hemlock craft error:|r " .. tostring(err))
		self:ReportVendorRun()
	end
end

function Hemlock:WaitForCraftBody()
	local vr = self.vendorRun
	if not vr or vr.phase ~= "crafting" then
		self:VRLog("WaitForCraft: stopping, run=%s phase=%s", tostring(vr ~= nil), tostring(vr and vr.phase))
		return
	end
	vr.waited = (vr.waited or 0) + CRAFT_POLL
	local casting = IsCrafting()
	self:VRLog("  wait t=%.1f casting=%s sawCast=%s", vr.waited, tostring(casting), tostring(vr.sawCast))
	-- Any sign of casting resets the settle budget: a repeat craft that pauses between
	-- items must not spend it on the gaps and then measure early in the middle of the run.
	if casting then vr.sawCast, vr.settled = true, 0 end
	-- Keep waiting while it casts, and briefly before the cast appears at all.
	if (casting or (not vr.sawCast and vr.waited < CRAFT_SETTLE)) and vr.waited < CRAFT_TIMEOUT then
		self:ScheduleTimer(function() Hemlock:WaitForCraft() end, CRAFT_POLL)
		return
	end
	local c = vr.crafting
	if c then
		-- The cast ending is not the item arriving. A finished craft lands on a later
		-- BAG_UPDATE, and measuring the instant IsCrafting() goes false read the count
		-- before the poison existed - reporting made=0 for a craft that worked, and leaving
		-- the poison a short of its threshold so the next run asked for it all over again.
		-- So keep looking for a couple of seconds, and stop early once it turns up.
		local now = self:GetPoisonsInInventory(c.name)
		if now < c.before + (c.expected or 1) and (vr.settled or 0) < CRAFT_LAND then
			vr.settled = (vr.settled or 0) + CRAFT_POLL
			self:VRLog("  settling %s: now=%s want=%s waited=%.1f",
				tostring(c.name), tostring(now), tostring(c.before + (c.expected or 1)), vr.settled)
			self:ScheduleTimer(function() Hemlock:WaitForCraft() end, CRAFT_POLL)
			return
		end
		local made = now - c.before
		self:VRLog("  finished %s: before=%s now=%s made=%s asked=%s settled=%.1f",
			tostring(c.name), tostring(c.before), tostring(now), tostring(made),
			tostring(c.expected), vr.settled or 0)
		-- Whether the reagents went says which failure this was: consumed but no poison is
		-- a counting problem, untouched means the craft never happened (a cast interrupted
		-- by moving, most likely).
		if made < (c.expected or 1) and c.reagentsBefore then
			for id, had in pairs(c.reagentsBefore) do
				self:VRLog("    reagent %s: before=%s after=%s", tostring(id), tostring(had),
					tostring(GetItemCount(id)))
			end
		end
		if made > 0 then tinsert(vr.made, made .. "x " .. c.name) end

		-- Short of what was asked. Ask again for the remainder rather than moving on and
		-- reporting the run as done: each popup is its own hardware event, so a second ask
		-- really can make what the first one did not - and finishing quietly one poison
		-- under the threshold is what had a run ending at 19 of 20 every time.
		local entry = vr.plan and vr.plan[vr.index or 0]
		if entry and made < (c.expected or 1) then
			-- Only a craft that made NOTHING counts against the budget. A craft that made
			-- something and stopped short has advanced the run, and asking again is how it
			-- finishes - which matters most with Reagent Economy, where the game clamps
			-- every craft to one item so EVERY ask comes up short by design. Counting those
			-- as failures abandoned the poison after three of them. This still terminates:
			-- each success raises what the bags hold, so the amount asked for shrinks.
			if made == 0 then entry.attempts = (entry.attempts or 0) + 1 end
			-- Bounded against a craft that keeps making nothing at all.
			vr.retry = made > 0 or (entry.attempts or 0) < 3
			self:VRLog("  short on %s: made %s of %s, attempt %s, retry=%s", tostring(c.name),
				tostring(made), tostring(c.expected), tostring(entry.attempts), tostring(vr.retry))
		end
		vr.crafting = nil
	end
	self:AskNextCraft()
end

-- Say what happened, including what it could not finish. A run cut short for want of a
-- reagent should read as short, not as broken.
function Hemlock:ReportVendorRun()
	local vr = self.vendorRun
	if not vr then return end
	self:VRLog("ReportVendorRun: phase=%s spent=%s made=%d missing=%d",
		tostring(vr.phase), tostring(vr.spent), #(vr.made or {}), #(vr.missing or {}))
	self.vendorRun = nil
	pcall(self.DisarmCraftButton, self)
	if vr.drainTimer then self:CancelTimer(vr.drainTimer, true) end
	if vr.craftGuard then self:CancelTimer(vr.craftGuard, true) end
	if vr.windowTimer then self:CancelTimer(vr.windowTimer, true) end

	-- Counted here at the end, against the snapshot taken when the run was planned. By now
	-- anything that was going to land has landed, so this figure cannot be the timing
	-- artefact that per-craft measuring turned out to be. The per-craft numbers stay in the
	-- trace, where their disagreeing with this is itself worth seeing.
	local done = {}
	if (vr.spent or 0) > 0 then tinsert(done, Copper(vr.spent)) end
	for _, entry in ipairs(vr.plan or {}) do
		local made = self:GetPoisonsInInventory(entry.name) - (entry.have or 0)
		self:VRLog("  tally %s: planstart=%s now=%s made=%s", tostring(entry.name),
			tostring(entry.have), tostring(entry.have + made), tostring(made))
		if made > 0 then tinsert(done, made .. "x " .. entry.name) end
	end
	if #done > 0 then
		self:Print(self:L("vr_done", table.concat(done, ", ")))
	end
	if #vr.missing > 0 then
		local short = {}
		for _, m in ipairs(vr.missing) do tinsert(short, m.count .. "x " .. m.name) end
		self:Print(self:L("vr_short", table.concat(short, ", ")))
	end
	if #done == 0 and #vr.missing == 0 then
		if vr.plan and #vr.plan > 0 then
			-- It had work to do and produced nothing. Never call that "at threshold".
			self:Print(self:L("vr_madenothing", #vr.plan))
		else
			self:PrintMessage(self:L("vr_nothing"))
		end
	end
end


-- /hemlock craft - the craft half alone, from what is already in the bags. The buy phase
-- and the craft phase fail identically from the outside, and this tells them apart. Open
-- the Poisons window first and no protected call is needed at all, which removes the
-- hardware-event question from the test as well.
function Hemlock:StartCraftOnly()
	if self.vendorRun then
		self:Print(self:L("vr_inprogress"))
		return
	end
	self:VRTraceReset("craft only")
	local plan, need, unknown, notLearned = self:BuildVendorPlan()
	self:VRLog("craftonly plan=%d unknown=%d notlearned=%d", #plan, #unknown, #notLearned)
	self:VRLogWindow("craftonly")
	for _, name in ipairs(notLearned) do
		self:PrintMessage(self:L("poison_not_learned", name))
	end
	if #plan == 0 then
		self:Print(self:L("vr_nothing"))
		return
	end
	local intents = {}
	for _, entry in ipairs(plan) do
		tinsert(intents, (entry.wanted - entry.have) .. "x " .. entry.name)
	end
	self:Print(self:L("vr_start", table.concat(intents, ", ")))
	self.vendorRun = { phase = "readytocraft", mode = "make", plan = plan, missing = {},
	                   spent = 0, made = {}, manual = true }
	self:PrepareCraft(true) -- /hemlock craft, so the keypress is still on the stack
end


-- /hemlock craftnow - a one-variable test, not a feature. Craft the first short poison
-- straight from its cached recipe, making NO attempt to open the Poisons window. This runs
-- synchronously from the slash handler, so the hardware event is live - which has already
-- been shown to be what CraftRecipe needs. The only thing left varying is whether the
-- Poisons window has to be open at all. If this crafts with the window shut, the vendor
-- run never needs to open it.
function Hemlock:CraftNowTest()
	self:VRTraceReset("craftnow test")
	local plan = self:BuildVendorPlan()
	if #plan == 0 then
		self:Print(self:L("vr_nothing"))
		return
	end
	local entry = plan[1]
	local recipe = entry.recipe
	local before = self:GetPoisonsInInventory(entry.name)
	local toMake = math.max(math.ceil(((entry.wanted or 0) - before) / recipe.makes), 0)
	for _, r in ipairs(recipe.reagents) do
		toMake = math.min(toMake, math.floor(GetItemCount(r.id) / r.count))
	end
	self:VRLog("craftnow: %s recipeid=%s toMake=%d before=%d windowready=%s shown=%s",
		tostring(entry.name), tostring(recipe.id), toMake, before,
		tostring(PoisonsWindowReady()),
		tostring(ProfessionsFrame and ProfessionsFrame:IsShown()))
	if toMake <= 0 then
		self:Print(self:L("vr_nothing"))
		return
	end
	local wasReady = PoisonsWindowReady()
	-- No OpenTradeSkill, no WithPoisonsWindow, no timer between here and the keypress.
	local ok, err = pcall(C_TradeSkillUI.CraftRecipe, recipe.id, toMake)
	self:VRLog("craftnow: CraftRecipe(%s, %d) ok=%s err=%s", tostring(recipe.id), toMake, tostring(ok), tostring(err))
	self:Print(("Craft-now test: asked for %dx %s with the window %s."):format(
		toMake, tostring(entry.name), wasReady and "OPEN" or "SHUT"))
	self:ScheduleTimer(function()
		local now = Hemlock:GetPoisonsInInventory(entry.name)
		Hemlock:VRLog("craftnow result: before=%d now=%d made=%d windowwas=%s",
			before, now, now - before, tostring(wasReady))
		Hemlock:Print(("Craft-now test: made %d (window was %s)."):format(
			now - before, wasReady and "OPEN" or "SHUT"))
	end, 12)
end

--[[*** Diagnostics ***]]--

-- /hemlock vrstatus - every input the vendor run has, in one paste. There are several
-- places a run can legitimately decide to do nothing (mode is buy-only, nothing is short,
-- no Deathweed in the bags), and from the outside they all look the same.
-- Wrapped, because an error part-way through would otherwise just look like the dump
-- stopping early - and a quietened BugGrabber means the error itself may never be seen.
function Hemlock:VendorRunStatus()
	local ok, err = pcall(function() Hemlock:VendorRunStatusBody() end)
	if not ok then
		print("|cffff5555Hemlock vendor run status failed:|r", tostring(err))
	end
end

function Hemlock:VendorRunStatusBody()
	local function out(...) print("|cff55ff55Hemlock vendor run:|r", ...) end
	local o = self.db.profile.options
	out(("mode=%s goldcap=%s merchantopen=%s poisonswindow=%s"):format(
		tostring(o.vendorRun), tostring(o.vendorRunGoldCap),
		tostring(MerchantFrame and MerchantFrame:IsVisible()), tostring(PoisonsWindowReady())))

	-- Every threshold with its verdict, printed first because it is the thing that decides
	-- whether a run happens at all. "short" is what the run acts on: zero or less and the
	-- poison is skipped, which from the outside is indistinguishable from a broken run.
	-- Note that "have" depends on the Poisons window: with it open Hemlock counts only the
	-- highest rank you have learned, and with it shut it falls back to a remembered rank,
	-- so this line can legitimately differ between two runs.
	for poisonName, wanted in pairs(self.db.profile.poisonRequirements or {}) do
		local have = self:GetPoisonsInInventory(poisonName) or 0
		local rank = self:GetMaxPoisonRank(poisonName)
		-- counted=rank means "have" is the count of that one rank; counted=allranks means
		-- the rank could not be resolved and every rank was summed, which inflates it.
		out(("  %s wanted=%s have=%s short=%s rank=%s counted=%s excluded=%s cached=%s"):format(
			tostring(poisonName), tostring(wanted), tostring(have),
			tostring((wanted or 0) - have), tostring(rank),
			rank and "rank" or "allranks",
			tostring(self.db.profile.dontUse[poisonName] and true or false),
			tostring(self:GetCachedRecipe(poisonName) ~= nil)))
	end

	local vr = self.vendorRun
	if not vr then
		out("no run in flight")
	else
		out(("phase=%s index=%s spent=%s made=%d missing=%d waitedforwindow=%s"):format(
			tostring(vr.phase), tostring(vr.index), tostring(vr.spent),
			#(vr.made or {}), #(vr.missing or {}), tostring(vr.waitedForWindow)))
		for _, made in ipairs(vr.made or {}) do out("  made: " .. made) end
		for _, m in ipairs(vr.missing or {}) do out("  could not buy: " .. m.count .. "x " .. m.name) end
	end

	-- What a run would decide right now, which works with nothing in flight too.
	local plan, need, unknown, notLearned = self:BuildVendorPlan()
	out(("would plan %d poison(s). uncached=[%s] notlearned=[%s]"):format(#plan,
		table.concat(unknown, ", "), table.concat(notLearned, ", ")))
	for _, entry in ipairs(plan) do
		local bits = {}
		for _, r in ipairs(entry.recipe.reagents or {}) do
			bits[#bits + 1] = ("%s %d/%d"):format(tostring(r.name), GetItemCount(r.id), r.count)
		end
		out(("  %s wanted=%s have=%s recipe=%s makes=%s [%s]"):format(entry.name,
			tostring(entry.wanted), tostring(entry.have), tostring(entry.recipe.id),
			tostring(entry.recipe.makes), table.concat(bits, ", ")))
	end
	for itemID, count in pairs(need) do
		out(("  needs %dx %s (bags hold %d)"):format(count, ItemName(itemID), GetItemCount(itemID)))
	end
	if MerchantFrame and MerchantFrame:IsVisible() then
		local list, missing, total = self:BuildShoppingList(need)
		out(("shopping list: %d buyable, %d not sold here, total %s"):format(
			#list, #missing, Copper(total)))
		for _, e in ipairs(list) do out(("  buy %dx %s"):format(e.count, e.name)) end
		for _, m in ipairs(missing) do out(("  not sold here: %dx %s"):format(m.count, m.name)) end
	else
		out("not at a vendor, so no shopping list")
	end
end
