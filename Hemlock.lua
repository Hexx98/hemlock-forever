if (select(2, UnitClass("player"))) ~= "ROGUE" then return end

--[[
Name: Hemlock Forever
Revision: $Rev: 1.0.0-forever $
WoW Forever port by Hexx, based on Hemlock for SoD
Developed by: Antiarc
Currently maintained by: Grome
Documentation:
Github: https://github.com/taxidriveer/Hemlock
Description: Minimalistic addon to automate poison buying and creation
Dependencies: Ace-3.0, LibDropdown-1.0
]]--

--[[*** WoW Forever compatibility (1.60.1, interface 16001) ***]]--
-- This client runs the modern engine: the classic tradeskill and spellbook APIs and several
-- item / merchant globals are gone. File-local stand-ins keep the rest of Hemlock unchanged
-- without creating globals that other addons might trip over.
local POISONS_PROFESSION_ID = 40 -- skill line of the Poisons profession
local POISONS_SPELL_ID = 2842    -- the "Poisons" spell

local GetItemCount = (C_Item and C_Item.GetItemCount) or GetItemCount
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local IsUsableSpell = (C_Spell and C_Spell.IsSpellUsable) or IsUsableSpell
local getglobal = getglobal or function(name) return _G[name] end

local GetMerchantItemInfo = GetMerchantItemInfo or function(index)
	local info = C_MerchantFrame.GetItemInfo(index)
	if not info then return nil end
	return info.name, info.texture, info.price, info.stackCount, info.numAvailable,
		info.isPurchasable, info.isUsable, info.hasExtendedCost
end

local GetCoinTextureString = (C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString)
	or GetCoinTextureString
	or function(copper)
		local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
		local out = ""
		if g > 0 then out = out .. g .. "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t " end
		if g > 0 or s > 0 then out = out .. s .. "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t " end
		return out .. c .. "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"
	end

-- Poisons now lives in the unified professions window, and its recipes are only
-- available once that window is showing Poisons and has finished loading.
local function PoisonsWindowReady()
	-- Deliberately does NOT require ProfessionsFrame. That global comes from
	-- Blizzard_Professions, which is load-on-demand: before the professions UI has been
	-- opened once in a session the global is nil, and a nil check here made this function
	-- permanently false - which is exactly what left a parked vendor run polling for ten
	-- minutes and then giving up. What matters is whether poison recipes are readable, and
	-- the API says so without reference to any frame.
	local ok, info = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
	if not ok or type(info) ~= "table" then return false end
	if info.professionID ~= POISONS_PROFESSION_ID then return false end
	local readyOk, ready = pcall(C_TradeSkillUI.IsTradeSkillReady)
	return (readyOk and ready) and true or false
end

-- Positively some OTHER tradeskill, which is not the same thing as "Poisons but not loaded
-- yet". The window names its profession the moment it changes, well before the recipe list
-- can be read, so this tells a Blacksmithing window from a Poisons window still filling in -
-- a distinction that matters, because tearing a run down on a merely not-ready window would
-- kill every run Hemlock starts for itself.
local function OtherProfessionOpen()
	local ok, info = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
	if not ok or type(info) ~= "table" or not info.professionID then return false end
	return info.professionID ~= POISONS_PROFESSION_ID
end

-- Open the Blizzard-panel version of the options. The id has to be the NUMBER Blizzard
-- assigned the category (see the note in Options.lua); passing the addon name here is
-- what used to make this command throw. Both calls are pcall'd because a slash command
-- has no business handing the player a Lua error if this API moves again - it falls
-- through to Hemlock's own settings window, which is the better panel anyway.
local function OpenOptionsPanel()
	local panel = HemlockOptions
	local category = panel and panel.settingsCategory
	local id = category and ((category.GetID and category:GetID()) or category.ID)
	if Settings and Settings.OpenToCategory and type(id) == "number" then
		if pcall(Settings.OpenToCategory, id) then return end
	end
	if InterfaceOptionsFrame_OpenToCategory and panel then
		if pcall(InterfaceOptionsFrame_OpenToCategory, panel) then return end
	end
	if Hemlock and Hemlock.OpenConfigWindow then Hemlock:OpenConfigWindow() end
end

--[[*** Configuration ***]]--

--[[
	-- Item IDs - using these precludes the need to hardcode icon paths or localize item names.
	Crippling: 3775
	Instant: 6947
	Wound: 10918
	Mind-numbing: 5237
	Anesthetic: 21835
	Deadly: 2892

	-- I need the Deathweed to check if it's a poison vendor. Yay for locale-agnostic code!
	Deathweed: 5173

	These are the IDs of items that Hemlock should check to decide if we have an empty cache or not.
	It's not foolproof, but it should help a bit.
]]--

--[[ These should be the rank 1 poison IDs - ie, without a rank suffix! ]]--
local poisonIDs = {6947, 2892, 3775, 10918, 5237}

--[[ These are all the Wound Poison item IDs, used for alternative icon ]]--
local woundPoisonIDs = {10918,10920,10921,10922}
local cripplingPoisonIDs = {3775,3776}

--[[ Flash powder. Don't need anything else right now. ]]--
local reagentIDs = {5140}

--[[*** End Configuration ***]]--

--[[ Some poisons (e.g. Occult Poison I) carry their rank as part of the base item name.
     Strip a trailing " I"/" II"/... so rank tracking works like every other poison. ]]--
local function StripPoisonRank(name)
	if not name then return name end
	return (name:gsub("%s+[IVX]+$", ""))
end

Hemlock = LibStub("AceAddon-3.0"):NewAddon("Hemlock", "AceConsole-3.0", "AceEvent-3.0", "AceTimer-3.0")

-- Shared with VendorRun.lua and Minimap.lua, which need the same compatibility shims rather than
-- their own copies. The shims above are file-locals and are NOT visible in those files: every new
-- file must take them from here. Forgetting caused the 1.2.1 minimap tooltip bug.
Hemlock.api = {
	GetItemCount = GetItemCount,
	GetItemInfo = GetItemInfo,
	GetMerchantItemInfo = GetMerchantItemInfo,
	GetCoinTextureString = GetCoinTextureString,
	PoisonsWindowReady = PoisonsWindowReady,
}

-- Reagents that are not an ingredient of any poison and simply have their own threshold
-- (Flash Powder). The vendor run needs the list to restock them.
Hemlock.reagentIDs = reagentIDs

local defaults = {
	profile = {
		poisonRequirements = {},
		reagentRequirements = {},
		autoBuy = {},
		dontUse = {},
		-- false, so that setting it to true survives AceDB's removeDefaults at logout.
		bindingSeeded = false,
		options = {}
	}
}

function Hemlock:Register()
	local options = {
		type='group',
		args = {
			-- order matters here now that this tree is also shown as a window: without it
			-- AceConfigDialog lists everything alphabetically, which buries the settings
			-- among the one-off buttons.
			autobuy = {
				type = "toggle",
				order = 1,
				cmdHidden = true,
				name = self:L("option_vendorRunBuy"),
				desc = self:L("option_vendorRunBuy_desc"),
				get = function() return (Hemlock.db.profile.options.vendorRun or "off") ~= "off" end,
				set = function(_, v)
					if v then
						-- Only ever promotes "off" to "buy": ticking this must not quietly
						-- turn crafting off for someone who had "make" set.
						if (Hemlock.db.profile.options.vendorRun or "off") == "off" then
							Hemlock.db.profile.options.vendorRun = "buy"
						end
					else
						Hemlock.db.profile.options.vendorRun = "off"
					end
					Hemlock:RefreshOptions()
				end,
			},
			automake = {
				type = "toggle",
				order = 2,
				cmdHidden = true,
				name = self:L("option_vendorRunMake"),
				desc = self:L("option_vendorRunMake_desc"),
				-- Making implies buying, so ticking this turns both on. The pair cannot
				-- express "make without buy", which is the point of using two of them.
				get = function() return (Hemlock.db.profile.options.vendorRun or "off") == "make" end,
				set = function(_, v)
					Hemlock.db.profile.options.vendorRun = v and "make" or "buy"
					Hemlock:RefreshOptions()
				end,
			},
			woundIcon = {
				type = "toggle",
				order = 9,
				cmdHidden = true,
				name = self:L("option_alternativeWoundPoisonIcon"),
				desc = self:L("option_alternativeWoundPoisonIcon_desc"),
				get = function() return Hemlock.db.profile.options.alternativeWoundPoisonIcon end,
				set = function(_, v)
					Hemlock.db.profile.options.alternativeWoundPoisonIcon = v
					Hemlock:InitFrames()
					Hemlock:RefreshOptions()
				end,
			},
			crippleIcon = {
				type = "toggle",
				order = 10,
				cmdHidden = true,
				name = self:L("option_alternativeCripplingPoisonIcon"),
				desc = self:L("option_alternativeCripplingPoisonIcon_desc"),
				get = function() return Hemlock.db.profile.options.alternativeCripplingPoisonIcon end,
				set = function(_, v)
					Hemlock.db.profile.options.alternativeCripplingPoisonIcon = v
					Hemlock:InitFrames()
					Hemlock:RefreshOptions()
				end,
			},
			autorun = {
				dialogHidden = true,
				type = "select",
				order = 1,
				name = self:L("option_vendorRun"),
				desc = self:L("option_vendorRun_desc"),
				values = {
					off  = self:L("option_vendorRun_off"),
					buy  = self:L("option_vendorRun_buy"),
					make = self:L("option_vendorRun_make"),
				},
				get = function() return Hemlock.db.profile.options.vendorRun or "off" end,
				set = function(_, v)
					Hemlock.db.profile.options.vendorRun = v
					Hemlock:Print(self:L("option_vendorRun"), "-|cffffd200", self:L("option_vendorRun_" .. v) .. "|r")
					Hemlock:RefreshOptions()
				end,
			},
			goldcap = {
				type = "range",
				order = 3,
				name = self:L("option_vendorRunGoldCap"),
				desc = self:L("option_vendorRunGoldCap_desc"),
				min = 0,
				max = 500,
				step = 1,
				get = function() return (Hemlock.db.profile.options.vendorRunGoldCap or 0) / 10000 end,
				set = function(_, v) Hemlock.db.profile.options.vendorRunGoldCap = v * 10000 end,
			},
			minimap = {
				type = "toggle",
				order = 4,
				name = self:L("option_minimap"),
				desc = self:L("option_minimap_desc"),
				get = function() return not Hemlock.db.profile.options.minimapHide end,
				set = function(_, v)
					Hemlock.db.profile.options.minimapHide = not v
					Hemlock:UpdateMinimapButton()
				end,
			},
			smartPoisonCount = {
				type = "toggle",
				order = 5,
				name = self:L("option_smartPoisonCount"),
				desc = self:L("option_smartPoisonCount_desc"),
				get = function() return Hemlock.db.profile.options.smartPoisonCount end,
				set = function(_, v)
					Hemlock.db.profile.options.smartPoisonCount = v
					Hemlock:InitFrames()
					Hemlock:RefreshOptions()
				end,
			},
			chatMessages = {
				type = "toggle",
				order = 6,
				name = self:L("option_chatMessages"),
				desc = self:L("option_chatMessages_desc"),
				get = function() return Hemlock.db.profile.options.chatMessages end,
				set = function(_, v)
					Hemlock.db.profile.options.chatMessages = v
					Hemlock:RefreshOptions()
				end,
			},
			buyConfirmation = {
				type = "toggle",
				order = 7,
				name = self:L("option_buyConfirmation"),
				desc = self:L("option_buyConfirmation_desc"),
				get = function() return Hemlock.db.profile.options.buyConfirmation end,
				set = function(_, v)
					Hemlock.db.profile.options.buyConfirmation = v
					Hemlock:RefreshOptions()
				end,
			},
			ignoreLowerRankPoisons = {
				type = "toggle",
				order = 8,
				name = self:L("option_ignoreLowerRankPoisons"),
				desc = self:L("option_ignoreLowerRankPoisons_desc"),
				get = function() return Hemlock.db.profile.options.ignoreLowerRankPoisons end,
				set = function(_, v)
					Hemlock.db.profile.options.ignoreLowerRankPoisons = v
					Hemlock:InitFrames()
					Hemlock:RefreshOptions()
				end,
			},
			run = {
				type = "execute",
				order = 20,
				name = self:L("cmd_run"),
				desc = self:L("cmd_run_desc"),
				func = function() Hemlock:StartVendorRun(true) end,
			},
			craft = {
				type = "execute",
				order = 21,
				name = self:L("cmd_craft"),
				desc = self:L("cmd_craft_desc"),
				func = function() Hemlock:StartCraftOnly() end,
			},
			scan = {
				dialogHidden = true,
				type = "execute",
				order = 12,
				func = function() Hemlock:ScanPoisons(1) end,
				name = self:L("Scan_Poisons"),
				desc = self:L("Scan_Poison_Desc")
			},
			vrstatus = {
				dialogHidden = true,
				type = "execute",
				order = 13,
				name = self:L("cmd_vrstatus"),
				desc = self:L("cmd_vrstatus_desc"),
				func = function() Hemlock:VendorRunStatus() end,
			},
			ui = {
				dialogHidden = true,
				type = "execute",
				order = 14,
				name = self:L("cmd_ui"),
				desc = self:L("cmd_ui_desc"),
				func = function() Hemlock:OpenConfigWindow() end,
			},
			craftnow = {
				dialogHidden = true,
				type = "execute",
				order = 90,
				-- A diagnostic, not a feature: hidden outside -dev builds, which also takes
				-- it out of the command list and the window.
				hidden = function() return not Hemlock:IsDev() end,
				name = "Craft now (test)",
				desc = "Diagnostic: craft one poison without opening the Poisons window.",
				func = function() Hemlock:CraftNowTest() end,
			},
			reset = {
				type = "execute",
				order = 98,
				-- Only in the window: a misclick there costs every threshold, where typing
				-- /hemlock reset is already deliberate enough.
				confirm = function() return Hemlock:L("cmd_reset_desc") end,
				func = function() Hemlock:Reset() end,
				name = self:L("cmd_reset"),
				desc = self:L("cmd_reset_desc"),
			},
			options = {
				dialogHidden = true,
				type = "execute",
				order = 99,
				func = OpenOptionsPanel,
				name = self:L("cmd_options"),
				desc = self:L("cmd_options_desc"),
			},
			woundicon = {
				dialogHidden = true,
				type = "execute",
				func = function()
					if Hemlock.db.profile.options.alternativeWoundPoisonIcon == true then
						local optionName = self:L("option_alternativeWoundPoisonIcon")
						local optionState = self:L("option_StateOff")
						Hemlock.db.profile.options.alternativeWoundPoisonIcon = false
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					else
						local optionName = self:L("option_alternativeWoundPoisonIcon")
						local optionState = self:L("option_StateOn")
						Hemlock.db.profile.options.alternativeWoundPoisonIcon = true
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					end
					Hemlock:RefreshOptions()
				end,
				name = self:L("option_alternativeWoundPoisonIcon"),
				desc = self:L("option_alternativeWoundPoisonIcon_desc"),
			},
			cripplingicon = {
				dialogHidden = true,
				type = "execute",
				func = function()
					if Hemlock.db.profile.options.alternativeCripplingPoisonIcon == true then
						local optionName = self:L("option_alternativeCripplingPoisonIcon")
						local optionState = self:L("option_StateOff")
						Hemlock.db.profile.options.alternativeCripplingPoisonIcon = false
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					else
						local optionName = self:L("option_alternativeWoundPoisonIcon")
						local optionState = self:L("option_StateOn")
						Hemlock.db.profile.options.alternativeCripplingPoisonIcon = true
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					end
					Hemlock:RefreshOptions()
				end,
				name = self:L("option_alternativeCripplingPoisonIcon"),
				desc = self:L("option_alternativeCripplingPoisonIcon_desc"),
			},
			messages = {
				dialogHidden = true,
				type = "execute",
				func = function()
					if Hemlock.db.profile.options.chatMessages == true then
						local optionName = self:L("option_chatMessages")
						local optionState = self:L("option_StateOff")
						Hemlock.db.profile.options.chatMessages = false
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
					else
						local optionName = self:L("option_chatMessages")
						local optionState = self:L("option_StateOn")
						Hemlock.db.profile.options.chatMessages = true
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
					end
					Hemlock:RefreshOptions()
				end,
				name = self:L("option_chatMessages"),
				desc = self:L("option_chatMessages_desc"),
			},
			smart = {
				dialogHidden = true,
				type = "execute",
				func = function()
					if Hemlock.db.profile.options.smartPoisonCount == true then
						local optionName = self:L("option_smartPoisonCount")
						local optionState = self:L("option_StateOff")
						Hemlock.db.profile.options.smartPoisonCount = false
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					else
						local optionName = self:L("option_smartPoisonCount")
						local optionState = self:L("option_StateOn")
						Hemlock.db.profile.options.smartPoisonCount = true
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					end
					Hemlock:RefreshOptions()
				end,
				name = self:L("option_smartPoisonCount"),
				desc = self:L("option_smartPoisonCount_desc"),
			},
			ranks = {
				dialogHidden = true,
				type = "execute",
				func = function()
					if Hemlock.db.profile.options.ignoreLowerRankPoisons == true then
						local optionName = self:L("option_ignoreLowerRankPoisons")
						local optionState = self:L("option_StateOff")
						Hemlock.db.profile.options.ignoreLowerRankPoisons = false
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					else
						local optionName = self:L("option_ignoreLowerRankPoisons")
						local optionState = self:L("option_StateOn")
						Hemlock.db.profile.options.ignoreLowerRankPoisons = true
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					end
					Hemlock:RefreshOptions()
				end,
				name = self:L("option_ignoreLowerRankPoisons"),
				desc = self:L("option_ignoreLowerRankPoisons_desc"),
			},
			confirmation = {
				dialogHidden = true,
				type = "execute",
				func = function()
					if Hemlock.db.profile.options.buyConfirmation == true then
						local optionName = self:L("option_buyConfirmation")
						local optionState = self:L("option_StateOff")
						Hemlock.db.profile.options.buyConfirmation = false
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					else
						local optionName = self:L("option_buyConfirmation")
						local optionState = self:L("option_StateOn")
						Hemlock.db.profile.options.buyConfirmation = true
						Hemlock:Print(optionName,"-|cffffd200",optionState.."|r")
						self:InitFrames()
					end
					Hemlock:RefreshOptions()
				end,
				name = self:L("option_buyConfirmation"),
				desc = self:L("option_buyConfirmation_desc"),
			}
		}
	}
	for k, v in pairs(self.db.profile.poisonRequirements) do
		options.args[gsub(k, " ", "")] = {
			type = "group",
			name = k,
			desc = self:L("cmd_poison_description"),
			args = {
				amount = {
					type = 'range',
					name = k,
					min = 0,
					max = 100,
					step = 5,
					isPercent = false,
					desc = self:L("specify_make", k),
					get = function()
						return self.db.profile.poisonRequirements[k]
					end,
					set = function(_,v2)
						self.db.profile.poisonRequirements[k] = v2
						self:InitFrames()
					end
				},
				exclude = {
					type = "toggle",
					name = self:L("dont_include", k),
					desc = self:L("dont_include_desc", k),
					get = function()
						return self.db.profile.dontUse[k]
					end,
					set = function(_,v2)
						self.db.profile.dontUse[k] = v2
						self:InitFrames()
					end
				}
			}
		}
	end
	for k, v in pairs(self.db.profile.reagentRequirements) do
		options.args[gsub(k, " ", "")] = {
			type = "group",
			name = k,
			desc = self:L("cmd_reagent_description"),
			args = {
				amount = {
					type = 'range',
					name = k,
					min = 0,
					max = 100,
					step = 5,
					isPercent = false,
					desc = self:L("specify_make", k),
					get = function()
						return self.db.profile.reagentRequirements[k]
					end,
					set = function(_,v2)
						self.db.profile.reagentRequirements[k] = v2
						self:InitFrames()
					end
				},
				exclude = {
					type = "toggle",
					name = self:L("dont_include", k),
					desc = self:L("dont_include_desc", k),
					get = function()
						return self.db.profile.dontUse[k]
					end,
					set = function(_,v2)
						self.db.profile.dontUse[k] = v2
						self:InitFrames()
					end
				},
				autobuy = {
					type = "toggle",
					name = self:L("autobuy", k),
					desc = self:L("autobuy_desc", itemName, k),
					get = function() return self.db.profile.autoBuy[k] end,
					set	= function(_,v) self.db.profile.autoBuy[k] = v end
				}
			}
		}
	end
	LibStub("AceConfig-3.0"):RegisterOptionsTable("Hemlock", options, {"Hemlock"})
	self.db:RegisterDefaults(defaults)
end

-- Put a real key in the live profile, not just in the defaults table.
--
-- The options tree is built once, by iterating these two tables with pairs(), and pairs()
-- cannot see a key that exists only as an AceDB default - so with nothing but defaults there
-- is nothing to show. The only code that ever wrote a real key was MakeFrame, which runs from
-- MERCHANT_SHOW. A rogue who had never opened a poison vendor therefore got a settings window
-- with no poisons in it, and a vendor run whose plan was empty, so the craft prompts never
-- came either. Every existing user had walked through that one door; the Reagent Economy
-- legacy perk removes the reason to visit a poison vendor at all, which is how it surfaced.
function Hemlock:SeedThreshold(which, itemName)
	if not itemName then return end
	local t = self.db and self.db.profile and self.db.profile[which]
	if not t then return end
	-- nil, not falsy: a saved threshold of 0 is a real answer and must not be overwritten.
	if t[itemName] == nil then
		t[itemName] = 0
		self:RebuildOptionsTable()
	end
end

-- ContinueOnItemLoad fires once per item, so coalesce into a single rebuild on the next frame.
function Hemlock:RebuildOptionsTable()
	if self.optionsRefreshPending then return end
	self.optionsRefreshPending = true
	C_Timer.After(0, function()
		self.optionsRefreshPending = nil
		if not self.db then return end
		-- Idempotent: AceConfigRegistry replaces the table registered under this name, and
		-- AceConsole overwrites /hemlock rather than adding a second copy of it.
		pcall(self.Register, self)
		local reg = LibStub("AceConfigRegistry-3.0", true)
		if reg then pcall(reg.NotifyChange, reg, "Hemlock") end
	end)
end

function Hemlock:InitializeDB()
	for k,v in ipairs(poisonIDs) do
		local item = Item:CreateFromItemID(v)
		item:ContinueOnItemLoad(function()
			local itemName = StripPoisonRank(GetItemInfo(v))
			if itemName then
				defaults.profile.poisonRequirements[itemName] = 0
				Hemlock:SeedThreshold("poisonRequirements", itemName)
			end
		end)
	end
	for k,v in ipairs(reagentIDs) do
		local item = Item:CreateFromItemID(v)
		item:ContinueOnItemLoad(function()
			local itemName = GetItemInfo(v)
			if itemName then
				defaults.profile.reagentRequirements[itemName] = 0
				Hemlock:SeedThreshold("reagentRequirements", itemName)
			end
		end)
	end
	self.db.defaults.profile.options.smartPoisonCount = false
	-- self.db.defaults, not the local `defaults` table: AceDB has already copied that
	-- one, so writing to it left chatMessages nil and silenced every PrintMessage.
	self.db.defaults.profile.options.chatMessages = true
	self.db.defaults.profile.options.buyConfirmation = true
	self.db.defaults.profile.options.alternativeWoundPoisonIcon = false
	self.db.defaults.profile.options.alternativeCripplingPoisonIcon = false
	-- On by default: a stack of Instant Poison I from levelling shouldn't stop Hemlock
	-- making Instant Poison II. Turn it off to count every rank towards your threshold.
	self.db.defaults.profile.options.ignoreLowerRankPoisons = true
	-- The vendor run: "off", "buy" (reagents only) or "make" (buy, then craft). Off by
	-- default, so updating the addon never starts spending gold on its own.
	self.db.defaults.profile.options.vendorRun = "off"
	-- Spend silently up to this much in one run and ask above it, in copper. 0 never asks.
	self.db.defaults.profile.options.vendorRunGoldCap = 100000
	-- The minimap button: shown, parked lower left where few addons put anything. The
	-- angle is in degrees around the minimap's centre and is whatever you drag it to.
	self.db.defaults.profile.options.minimapHide = false
	self.db.defaults.profile.options.minimapAngle = 198
end

function Hemlock:OnInitialize()
	self.db = LibStub("AceDB-3.0"):New("HemlockDB", defaults, true)
	self.db = LibStub("AceDB-3.0"):New("HemlockDBPC", defaults, true)
	self:InitializeDB()
	self:Register()
	-- localization.lua already set these at file scope, in English, so the panel has them
	-- whenever it opens. This only upgrades them to the player's locale.
	BINDING_HEADER_HEMLOCKFOREVER = self:L("binding_header")
	BINDING_NAME_HEMLOCKFOREVER_CRAFT = self:L("binding_craft")
	if pcall(self.ConfirmationPopupCheckbox, self) and confirmationCheckBoxFrame then
		confirmationCheckBoxFrame:Hide()
	end
	self.enabled = false
	self:RegisterEvent("MERCHANT_SHOW");
	self:RegisterEvent("MERCHANT_CLOSED");
	self:RegisterEvent("BAG_UPDATE");
	self:RegisterEvent("PLAYER_LOGIN");
	-- Poisons can be learned mid-session, and PLAYER_LOGIN has already run by then. Without
	-- this the addon stays inert until a reload - which is exactly what a rogue hits the first
	-- time they train Poisons at 20.
	self:RegisterEvent("SPELLS_CHANGED");
	-- Blizzard_Professions is load-on-demand, so the Poisons window does not exist yet. This
	-- is the only way to notice the PLAYER opening it: RefreshRankCache has always run from
	-- inside WithPoisonsWindow, so it only ever ran when Hemlock opened the window itself,
	-- and a recipe cached before the Reagent Economy perk survived taking it.
	self:RegisterEvent("ADDON_LOADED")
	-- Switching profession inside the open window neither shows nor hides ProfessionsFrame, so
	-- without these the craft button stayed beside Blacksmithing's Create button, and did not
	-- appear when you switched the other way. Each is pcall'd and the failure logged, because
	-- the client throws on an event name it does not know and these two only matter where
	-- they exist.
	for _, tradeSkillEvent in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_DATA_SOURCE_CHANGED" }) do
		if not pcall(self.RegisterEvent, self, tradeSkillEvent) then
			self:VRLog("could not register %s", tradeSkillEvent)
		end
	end
	self.frameIndex = 0
	self.frames = {}
	self.buyTable = {}
	self.buyTable["InitialInventory"] = {}
	self.buyTable["CurrentInventory"] = {}
	self.buyTable["OnQueue"] = {}
	self.buyTable["ConfirmationPopup"] = {}
	self.inited = false
end

-- Fires whenever the spellbook changes, so it is the hook for learning Poisons mid-session.
-- Detection is only retried until it succeeds once; after that this does nothing, which
-- matters because SPELLS_CHANGED fires often.
function Hemlock:SPELLS_CHANGED()
	if self.poisonSpellName then return end
	self:PLAYER_LOGIN()
end

function Hemlock:PLAYER_LOGIN()
	-- Before the class check below: a rogue who has not learned Poisons yet still wants the
	-- button, and the file does not load at all for anyone who is not a rogue.
	pcall(self.UpdateMinimapButton, self)
	-- Detect whether or not we know poison. Profession spells are no longer listed in the
	-- spellbook tabs on this client, so ask about the Poisons spell directly.
	local known = IsPlayerSpell and IsPlayerSpell(POISONS_SPELL_ID)
	local professionName
	if C_TradeSkillUI.GetProfessionInfoBySkillLineID then
		local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, POISONS_PROFESSION_ID)
		if ok and type(info) == "table" then
			professionName = info.professionName
			known = known or (info.skillLevel or 0) > 0
		end
	end
	if not known then return end
	self.poisonSpellName = C_Spell.GetSpellName(POISONS_SPELL_ID) or professionName
	if not self.poisonSpellName then return end
	-- Backward compatibility
	if Hemlock.db.profile.options.smartButtonCount == true then
		Hemlock.db.profile.options.smartPoisonCount = true
		Hemlock.db.profile.options.smartButtonCount = nil
	end
end

function Hemlock:MakeFrame(itemID, space, lastFrame, frameType)
	local woundPoison = false
	local cripplingPoison = false
	local alternativeIconApplied = false
	local alternativeWoundPoisonIcon = Hemlock.db.profile.options.alternativeWoundPoisonIcon
	local alternativeCripplingPoisonIcon = Hemlock.db.profile.options.alternativeCripplingPoisonIcon
	local itemName, _, _, _, _, _, _, _, _, invTexture = GetItemInfo(itemID)
	itemName = StripPoisonRank(itemName) -- "Occult Poison I" -> "Occult Poison"
	-- Get wound poison ID based on the rank
	for k,v in ipairs(woundPoisonIDs) do
		if itemID == v then
			woundPoison = true
		end
	end
	-- Get crippling poison ID based on the rank
	for k,v in ipairs(cripplingPoisonIDs) do
		-- print("itemID",itemID, "v",v)
		if itemID == v then
			cripplingPoison = true
		end
	end
	-- Configure requirements to 0 if no entry in the db, used for the first load
	if not itemName then return nil end
	if not self.db.profile.poisonRequirements[itemName] then
		self.db.profile.poisonRequirements[itemName] = 0
	end
	-- Created frame
	local f = getglobal("HemlockPoisonButton" .. itemID)
	if not f then
		f = CreateFrame("Button", "HemlockPoisonButton" .. itemID, HemlockFrame, "HemlockPoisonTemplate")
		tinsert(self.frames, f)
	end
	if self.frameIndex == 0 then
		f:SetPoint("TOP", HemlockFrame, "TOP", 0, space)
	else
		f:SetPoint("TOP", lastFrame, "BOTTOM", 0, space)
	end
	-- Apply alternative poisons icon
	-- WoundPoison
	if (alternativeWoundPoisonIcon and woundPoison) then
		f:SetNormalTexture(134197)
		alternativeIconApplied = true
	else
		if not alternativeIconApplied then
			f:SetNormalTexture(invTexture)
		end
	end
	-- CripplingPoison
	if (alternativeCripplingPoisonIcon and cripplingPoison) then
		f:SetNormalTexture(134799)
		alternativeIconApplied = true
	else
		if not alternativeIconApplied then
			f:SetNormalTexture(invTexture)
		end
	end
	f:Show()
	f.tooltipText = itemName
	-- Ace3 menu
	local menu = {}
	if frameType == 1 then
		menu = {
			type = "group",
			args = {
				slider = {
					type = 'range',
					name = "|cffffffff" .. itemName,
					desc = "|cffffd200" .. self:L("specify_make", itemName),
					min = 0,
					max = 100,
					step = 5,
					order = 200,
					isPercent = false,
					get = function()
						return self.db.profile.poisonRequirements[itemName]
					end,
					set = function(_,v2)
						self.db.profile.poisonRequirements[itemName] = v2
						Hemlock:ButtonText(f,itemName,frameType)
					end,
				},
				exclude = {
					type = "toggle",
					name = "|cffffffff" .. self:L("dont_include", itemName),
					desc = "|cffffd200" .. self:L("dont_include_desc", itemName),
					get = function()
						return self.db.profile.dontUse[itemName]
					end,
					set = function(_,v2)
						self.db.profile.dontUse[itemName] = v2
						commanddItemName = itemName:gsub("%s+", "")
						local buttonStatus = self.db.profile.dontUse[itemName]
						if (buttonStatus) then
							Hemlock:PrintMessage(self:L("exclude_message", commanddItemName))
						end
						self:InitFrames()
					end
				},
			}
		}
		Hemlock:ButtonText(f,itemName,frameType)

		f:RegisterForClicks("LeftButtonUp", "RightButtonUp");
		f:SetScript("OnEnter", function()
				if (LDDMenu) then
					LDDMenu:Release();
				end
				GameTooltip:Hide();
				GameTooltip:SetOwner(UIParent,"ANCHOR_NONE");
				GameTooltip:SetPoint("LEFT", "HemlockPoisonButton" .. itemID, "RIGHT",3, 0);
				GameTooltip:SetText(f.tooltipText, 1, 1, 1);
				-- which rank this will actually make: the buy window doesn't say, and the
				-- recipes are unreadable unless the Poisons window happens to be open
				local rankName = self:GetCachedRank(itemName)
				if rankName and rankName ~= itemName then
					GameTooltip:AddLine(self:L("makesrank", rankName), 0.6, 0.85, 1);
				end
				GameTooltip:AddLine (self:L("clicktobuy"));
				if Hemlock.db.profile.options.smartPoisonCount then
					GameTooltip:AddLine (self:L("clicktosetsmart",itemName,self.db.profile.poisonRequirements[itemName],self:GetPoisonsInInventory(itemName)));
				else
					GameTooltip:AddLine (self:L("clicktoset",itemName));
				end
				GameTooltip:Show()
		end)
		f:SetScript("OnClick", function(self, button)
			if (button == "LeftButton") then
				-- A vendor run parked waiting for the Poisons window: this click is a real
				-- hardware event, so it can open the window where the run could not. Let it
				-- finish the whole run instead of just this one poison.
				local wanted = Hemlock.db.profile.poisonRequirements[itemName] or 0
				local have = Hemlock:GetPoisonsInInventory(itemName)
				if wanted <= have then
					-- already stocked: no need to open the Poisons window at all
					Hemlock:PrintMessage(Hemlock:L("skipping", itemName, wanted, have))
					PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
				else
					Hemlock:WithPoisonsWindow(function()
						Hemlock:GetNeededPoisons(itemName, f)
					end, true) -- a button click
				end
			end
			if (button == "RightButton") then
				GameTooltip:Hide();
				LDDMenu = LibStub("LibDropdown-1.0"):OpenAce3Menu(menu)
				LDDMenu:SetPoint("TOPLEFT", "HemlockPoisonButton" .. itemID, "TOPRIGHT", 3, 1);
			end
		end)
	else
		menu = {
			type = "group",
			args = {
				slider = {
					type = 'range',
					name = "|cffffffff" .. itemName,
					desc = "|cffffd200" .. self:L("specify_make", itemName),
					min = 0,
					max = 100,
					step = 5,
					isPercent = false,
					order = 200,
					get = function()
						return self.db.profile.reagentRequirements[itemName]
					end,
					set = function(_,v2)
						self.db.profile.reagentRequirements[itemName] = v2
						Hemlock:ButtonText(f,itemName,frameType)
					end
				},
				autobuy = {
					type = "toggle",
					name = "|cffffffff" .. self:L("autobuy"),
					desc = "|cffffd200" .. self:L("autobuy_desc", itemName),
					get  = function() return self.db.profile.autoBuy[itemName] end,
					set	= function(_,v) self.db.profile.autoBuy[itemName] = v end
				},
				exclude = {
					type = "toggle",
					name = "|cffffffff" .. self:L("dont_include", itemName),
					desc = "|cffffd200" .. self:L("dont_include_desc", itemName),
					get = function()
						return self.db.profile.dontUse[itemName]
					end,
					set = function(_,v2)
						self.db.profile.dontUse[itemName] = v2
						commanddItemName = itemName:gsub("%s+", "")
						local buttonStatus = self.db.profile.dontUse[itemName]
						if (buttonStatus) then
							Hemlock:PrintMessage(self:L("exclude_message", commanddItemName))
						end
						self:InitFrames()
					end
				}
			}
		}
		Hemlock:ButtonText(f,itemName,frameType)
		f:RegisterForClicks("LeftButtonUp", "RightButtonUp");
		f:SetScript("OnEnter", function()
				if (LDDMenu) then
					LDDMenu:Release();
				end
				GameTooltip:Hide();
				GameTooltip:SetOwner(UIParent,"ANCHOR_NONE");
				GameTooltip:SetPoint("LEFT", "HemlockPoisonButton" .. itemID, "RIGHT", 3, 0);
				GameTooltip:SetText(f.tooltipText, 1, 1, 1);
				GameTooltip:AddLine (self:L("clicktobuy"));
				if Hemlock.db.profile.options.smartPoisonCount then
					GameTooltip:AddLine (self:L("clicktosetsmart",itemName,self.db.profile.reagentRequirements[itemName],GetItemCount(itemName)));
				else
					GameTooltip:AddLine (self:L("clicktoset",itemName));
				end
				GameTooltip:Show()
		end)
		f:SetScript("OnClick", function(self, button)
			if (button == "LeftButton") then
				local toBuy = Hemlock.db.profile.reagentRequirements[itemName] - GetItemCount(itemName)
				if toBuy > 0 then
					f:Disable()
					f:GetNormalTexture():SetDesaturated(true)
					Hemlock:BuyVendorItem(itemName, toBuy)
				else
					Hemlock:PrintMessage(Hemlock:L("skippingReagent", itemName, Hemlock.db.profile.reagentRequirements[itemName], GetItemCount(itemName)))
					PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON);
				end
			end
			if (button == "RightButton") then
				GameTooltip:Hide();
				LDDMenu = LibStub("LibDropdown-1.0"):OpenAce3Menu(menu)
				LDDMenu:SetPoint("TOPLEFT", "HemlockPoisonButton" .. itemID, "TOPRIGHT", 3, 1);
			end
		end)
	end
	f.item_id = itemID
	f.item_type = frameType
	if self.db.profile.dontUse[itemName] then
		f:Hide()
		return nil
	end
	self.frameIndex = self.frameIndex + 1
	return f
end

function Hemlock:InitFrames()
	local lastFrame = nil
	local space = -3
	self.frameIndex = 0
	-- MakeFrame returns nil for two completely different reasons: the item name has not come
	-- back from the client yet, or the player has excluded that button. The fallback below
	-- only makes sense for the second one, so count how many names actually resolved. Without
	-- this a cold item cache looks like "everything is excluded", and Reset wipes the player's
	-- exclusion list and calls straight back in here. At login the cache is routinely cold,
	-- which is why InitializeDB waits on ContinueOnItemLoad rather than calling GetItemInfo.
	local named, pending = 0, 0
	local function tally(id)
		if GetItemInfo(id) then named = named + 1 else pending = pending + 1 end
	end
	for _, v in ipairs(poisonIDs) do tally(v) end
	for _, v in ipairs(reagentIDs) do tally(v) end
	for k,v in pairs(poisonIDs) do
		local lf = Hemlock:MakeFrame(v, space, lastFrame, 1)
		if lf then lastFrame = lf end
	end
	for k,v in pairs(reagentIDs) do
		local lf = Hemlock:MakeFrame(v, space, lastFrame, 2)
		if lf then lastFrame = lf end
	end
	if lastFrame then
		HemlockFrame:SetHeight((lastFrame:GetHeight() + math.abs(space)) * self.frameIndex + math.abs(space))
	elseif named > 0 then
		-- Every button the client could name is excluded. That is the case this was written
		-- for: put them back rather than leaving an empty frame next to the vendor.
		Hemlock:Reset()
	end
	-- Come back for the names that have not arrived yet. MERCHANT_SHOW sets self.inited
	-- whatever happens in here, so one pass is all the vendor ever gets: whatever was missing
	-- stays missing for the session. Reloading at a vendor routinely means the only item the
	-- client can name straight away is Flash Powder, the one already in the player's bags -
	-- hence a vendor with a single button on it. ContinueOnItemLoad is no help here either:
	-- on this client it fires with GetItemInfo still returning nil, which is what used to
	-- throw "table index is nil" out of InitializeDB. Bounded, so items the client never
	-- resolves cost ten seconds rather than the whole session, and MakeFrame reuses its
	-- frames by global name, so a repeated pass rebuilds nothing.
	if pending > 0 and (self.frameRetries or 0) < 40 then
		self.frameRetries = (self.frameRetries or 0) + 1
		C_Timer.After(0.25, function() Hemlock:InitFrames() end)
	else
		self.frameRetries = nil
	end
end

-- /hemdebug <poison name>: everything Hemlock decides with, for one poison.
function Hemlock:DebugPoison(input)
	local name = (input and input ~= "") and input or "Crippling Poison"
	local function out(...) print("|cff55ff55Hemlock debug:|r", ...) end
	out("poison=[" .. name .. "] wanted=" .. tostring(self.db.profile.poisonRequirements[name])
		.. " have=" .. tostring(self:GetPoisonsInInventory(name))
		.. " spell=" .. tostring(self.poisonSpellName) .. " enabled=" .. tostring(self.enabled))
	local keys = {}
	for k, v in pairs(self.db.profile.poisonRequirements) do keys[#keys + 1] = k .. "=" .. tostring(v) end
	out("stored amounts: " .. table.concat(keys, ", "))
	out("poisons window ready=" .. tostring(PoisonsWindowReady()))
	local cached = self.GetCachedRecipe and self:GetCachedRecipe(name)
	if cached then
		local bits = {}
		for _, r in ipairs(cached.reagents or {}) do
			bits[#bits + 1] = r.count .. "x " .. tostring(r.name) .. " (" .. tostring(r.id) .. ")"
		end
		out("remembered recipe: id=" .. tostring(cached.id) .. " makes=" .. tostring(cached.makes)
			.. " reagents=" .. table.concat(bits, ", "))
	else
		out("remembered recipe: NONE - the vendor run cannot plan this poison")
	end
	if not PoisonsWindowReady() then
		out("open the Poisons window and run this again for recipe details")
		return
	end
	local recipeName, recipeID = self:GetMaxPoisonRank(name)
	out("recipe=" .. tostring(recipeName) .. " id=" .. tostring(recipeID))
	if not recipeID then return end
	local schematic = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
	out("makes " .. tostring(schematic.quantityMin) .. "-" .. tostring(schematic.quantityMax)
		.. ", reagent slots=" .. tostring(schematic.reagentSlotSchematics and #schematic.reagentSlotSchematics))
	for i, slot in ipairs(schematic.reagentSlotSchematics or {}) do
		local r = slot.reagents and slot.reagents[1]
		local id = r and r.itemID
		out(("  slot %d: itemID=%s name=%s needs=%s have=%s required=%s type=%s"):format(i,
			tostring(id), tostring(id and C_Item.GetItemNameByID(id)), tostring(slot.quantityRequired),
			tostring(id and GetItemCount(id)), tostring(slot.required), tostring(slot.reagentType)))
	end
end

-- /hembutton: why the Poisons-window button is, or is not, there. The normal path calls
-- UpdateCraftButton inside a pcall, so an error in it leaves no trace at all - here it is
-- deliberately NOT guarded, because a raised error is the answer we are after.
function Hemlock:DebugCraftButton()
	-- Printed AND written to the saved trace, because the chat window cannot be copied out
	-- of. /hembutton then /reload leaves the whole report on disk, where it can be read
	-- verbatim instead of transcribed from a screenshot.
	local function out(...)
		print("|cff55ff55Hemlock button:|r", ...)
		local bits = {}
		for i = 1, select("#", ...) do bits[#bits + 1] = tostring((select(i, ...))) end
		self:VRLog("hembutton: %s", table.concat(bits, " "))
	end
	self:VRLog("=== /hembutton ===")
	local lines, total = self:PoisonShortfall()
	out("free=" .. tostring(self:PoisonsAreFree()) .. " shortfall=" .. tostring(total)
		.. " [" .. table.concat(lines, ", ") .. "]")
	out("window exists=" .. tostring(ProfessionsFrame ~= nil)
		.. " shown=" .. tostring(ProfessionsFrame and ProfessionsFrame:IsShown())
		.. " hooked=" .. tostring(self.poisonsHooked)
		.. " ready=" .. tostring(PoisonsWindowReady()))
	local b = _G.HemlockCraftButton
	out("button exists=" .. tostring(b ~= nil)
		.. " shown=" .. tostring(b and b:IsShown())
		.. " anchor=" .. tostring(self.craftButtonAnchor)
		.. " armed=" .. tostring(self.craftArmed))
	for name, wanted in pairs(self.db.profile.poisonRequirements or {}) do
		if (wanted or 0) > 0 and not self.db.profile.dontUse[name] then
			local recipe = self.RefreshRecipe and self:RefreshRecipe(name)
			out("  " .. name .. ": wanted=" .. tostring(wanted)
				.. " have=" .. tostring(self:GetPoisonsInInventory(name))
				.. " recipe=" .. (recipe and (#recipe.reagents .. " reagents") or "UNREADABLE"))
		end
	end
	-- Guarded only so the error text reaches the trace too; an unguarded throw would take
	-- the report down with it and leave the reason in BugGrabber instead of here.
	local ok, err = pcall(self.UpdateCraftButton, self)
	b = _G.HemlockCraftButton
	out("UpdateCraftButton ok=" .. tostring(ok) .. " err=" .. tostring(err)
		.. " button shown=" .. tostring(b and b:IsShown()))
	if b then
		-- A button can be created, shown, and still invisible: same parent as the crafting
		-- page but a lower frame level means the page draws straight over the top of it.
		-- These are the numbers that tell that apart from a button in the wrong place.
		local parent = b:GetParent()
		out(("  parent=%s strata=%s level=%s visible=%s"):format(
			tostring(parent and parent:GetName()), tostring(b:GetFrameStrata()),
			tostring(b:GetFrameLevel()), tostring(b:IsVisible())))
		out(("  at x=%s y=%s size=%sx%s text=[%s]"):format(tostring(b:GetLeft()),
			tostring(b:GetBottom()), tostring(b:GetWidth()), tostring(b:GetHeight()),
			tostring(b:GetText())))
		local anchor = ProfessionsFrame and ProfessionsFrame.CraftingPage
		if anchor then
			out(("  craftingpage strata=%s level=%s shown=%s left=%s"):format(
				tostring(anchor:GetFrameStrata()), tostring(anchor:GetFrameLevel()),
				tostring(anchor:IsShown()), tostring(anchor:GetLeft())))
		end
		local createBtn = anchor and anchor.CreateButton
		if createBtn then
			out(("  CreateButton shown=%s left=%s level=%s"):format(tostring(createBtn:IsShown()),
				tostring(createBtn:GetLeft()), tostring(createBtn:GetFrameLevel())))
		end
	end
end

function Hemlock:OnEnable()
	self:RegisterChatCommand("hemdebug", "DebugPoison")
	self:RegisterChatCommand("hembutton", "DebugCraftButton")
	self.enabled = true
	-- In case the professions UI was already loaded before us, where no ADDON_LOADED is coming.
	pcall(self.HookPoisonsWindow, self)
end

-- Arg shape differs between AceEvent versions, so look at all of them rather than guess.
function Hemlock:ADDON_LOADED(...)
	for i = 1, select("#", ...) do
		if select(i, ...) == "Blizzard_Professions" then
			pcall(self.HookPoisonsWindow, self)
			return
		end
	end
end

function Hemlock:OnDisable()
	self.enabled = false
end

function Hemlock:Reset()
	-- InitFrames can call this, and this calls InitFrames, so the pair can bounce. Clearing
	-- dontUse normally lets the next pass build a frame and stop, but it cannot when no item
	-- name has resolved - so hold the door shut rather than relying on that. pcall so an error
	-- inside InitFrames cannot leave the flag latched and Reset dead for the session.
	if self.resetting then return end
	self.resetting = true
	self.db.profile.dontUse = {}
	local ok, err = pcall(self.InitFrames, self)
	self.resetting = nil
	self:Print(self:L("cmd_reset_message"))
	if not ok then geterrorhandler()(err) end
end

function Hemlock:PrintMessage(text,arg)
	if (Hemlock.db.profile.options.chatMessages) then
		if arg then
			Hemlock:Print(text, arg)
		else
			Hemlock:Print(text)
		end
	end
end

function Hemlock:ButtonText(f,itemName,frameType)
	if frameType == 1 then
		-- Color the text based on inventory and requirements
		local poisonRequirement = self.db.profile.poisonRequirements[itemName]
		local poisonInventory = self:GetPoisonsInInventory(itemName)
		if (poisonRequirement > poisonInventory) then
			color = "|cffff0055"
		else
			color = "|cff00C621"
		end
		-- Set text to Smart Poison count or default layout
		if (Hemlock.db.profile.options.smartPoisonCount and poisonRequirement and poisonInventory) then
			poisonSmartText = poisonRequirement - poisonInventory
			if poisonSmartText < 1 then
				poisonSmartText = 0
			end
			f:SetText(color .. poisonSmartText)
		else
			f:SetText(poisonRequirement .. "\n" .. color .. poisonInventory)
		end
	else
		local reagentRequirements = self.db.profile.reagentRequirements[itemName] or 0
		local reagentInventory = GetItemCount(itemName) or 0
		if (reagentRequirements > reagentInventory) then
			color = "|cffff0055"
		else
			color = "|cff00C621"
		end
		if (Hemlock.db.profile.options.smartPoisonCount and reagentRequirements and reagentInventory) then
			reagentSmartText = reagentRequirements - reagentInventory
			if reagentSmartText < 1 then
				reagentSmartText = 0
			end
			f:SetText(color .. reagentSmartText)
		else
			f:SetText(reagentRequirements .. "\n" .. color .. reagentInventory)
		end
	end
end

function Hemlock:ConfirmationPopup(popupText,frame,pName)
	-- Get reagents total price
	local totalReagentPrice = 0
	if MerchantFrame:IsVisible() then
		for i = 1, GetMerchantNumItems() do
			local merchandRName, _, merchandRPrice, merchandRQuantity = GetMerchantItemInfo(i)
			if merchandRName then
				for buyrName, buyrToBuy in pairs(self.buyTable.ConfirmationPopup) do
					if buyrName then
						if merchandRName == buyrName then
							local reagentPrice = ((buyrToBuy * merchandRPrice) / merchandRQuantity)
							totalReagentPrice = totalReagentPrice + reagentPrice
						end
					end
				end
			end
		end
	end
	-- Popup dialog
	StaticPopupDialogs["HEMLOCK_CONFIRMATION"] = {
		text = "|cff55ff55Hemlock|r\n" .. popupText .. "\n\n" .. (COSTS_LABEL or "Cost:") .. " " .. GetCoinTextureString(math.floor(totalReagentPrice)),
		button1 = self:L("popup_buy"),
		button2 = self:L("popup_cancel"),
		OnAccept = function()
			Hemlock:ConfirmationPopupAccepted(frame,pName)
		end,
		timeout = 0,
		whileDead = true,
		hideOnEscape = true,
		preferredIndex = 3,
	}
	StaticPopup_Show ("HEMLOCK_CONFIRMATION")
	local checkboxState = Hemlock.db.profile.options.buyConfirmation
	if checkboxState then checkboxState = false else checkboxState = true end
	if confirmationCheckBox then
		confirmationCheckBox:SetChecked(checkboxState);
		confirmationCheckBoxFrame:Show()
	end
end

function Hemlock:ConfirmationPopupAccepted(frame,pName)
	frame:Disable()
	frame:GetNormalTexture():SetDesaturated(true)
	-- failsafe if something goes wrong with the reagents detection, hopefully we never going to need this!
	self:ScheduleTimer((function() frame:Enable(); frame:GetNormalTexture():SetDesaturated(false); end), 10)
	for rName, rToBuy in pairs(self.buyTable.ConfirmationPopup) do
		if rName then
			-- Add reagents to OnQueue
			if Hemlock.buyTable.OnQueue[rName] then
				Hemlock.buyTable.OnQueue[rName] = Hemlock.buyTable.OnQueue[rName] + rToBuy
			else
				self.buyTable.OnQueue[rName] = rToBuy
			end
			local buyResult = self:BuyVendorItem(rName, rToBuy)
			if not buyResult then
				Hemlock:PrintMessage(self:L("unableToBuy", rToBuy, pName))
				self.noMessage = true
			else
				self.noMessage = false
			end
		end
	end
	if not self.noMessage then
		Hemlock:PrintMessage(self:L("pleasepress",  pName))
		return
	end
end

function Hemlock:ConfirmationPopupCheckbox()
	confirmationCheckBox = CreateFrame("CheckButton", "confirmationCheckBoxFrame", StaticPopup3, "ChatConfigCheckButtonTemplate");
	confirmationCheckBox:SetPoint("TOPRIGHT", -8.5, -8.5);
	confirmationCheckBoxFrame:SetScale(0.92);
	confirmationCheckBoxFrameText:SetText(self:L("popup_checkBoxText"));
	confirmationCheckBoxFrameText:SetFont("Fonts\\FRIZQT__.TTF", 9.5)
	confirmationCheckBoxFrameText:SetPoint("LEFT", -23, 0);
	confirmationCheckBox.tooltip = self:L("popup_checkBox");
	confirmationCheckBox:SetScript("OnClick", function(self)
		local value = self:GetChecked()
		if value then value = false else value = true end
		Hemlock.db.profile.options.buyConfirmation = value
		Hemlock:RefreshOptions()
		PlaySound(856)
	end);
end

function Hemlock:RefreshOptions()
	PlaySound(856)
	-- Verify if the options are loaded and update them
	if HemlockCheckBoxSmartPoisonCount then
		HemlockCheckBoxSmartPoisonCount:SetChecked(Hemlock.db.profile.options.smartPoisonCount)
		HemlockCheckBoxChatMessages:SetChecked(Hemlock.db.profile.options.chatMessages)
		HemlockCheckBoxAlternativeWoundPoisonIcon:SetChecked(Hemlock.db.profile.options.alternativeWoundPoisonIcon)
		HemlockCheckBoxAlternativeCripplingPoisonIcon:SetChecked(Hemlock.db.profile.options.alternativeCripplingPoisonIcon)
		HemlockCheckBoxBuyConfirmation:SetChecked(Hemlock.db.profile.options.buyConfirmation)
		HemlockCheckBoxIgnoreLowerRankPoisons:SetChecked(Hemlock.db.profile.options.ignoreLowerRankPoisons)
	end
	if HemlockCheckBoxVendorRunBuy then
		local mode = Hemlock.db.profile.options.vendorRun or "off"
		HemlockCheckBoxVendorRunBuy:SetChecked(mode ~= "off")
		HemlockCheckBoxVendorRunMake:SetChecked(mode == "make")
	end
end

function Hemlock:MERCHANT_SHOW()
	local localclass, trueclass = UnitClass("player")
	-- We clean the previous buy queue to be safe...
	for k, v in pairs(self.buyTable.OnQueue) do self.buyTable.OnQueue[k] = nil end
	self.vendorRunArmed = false
	-- knowing Poisons is settled at login; the classic IsUsableSpell check is not needed
	if trueclass ~= "ROGUE" or not self.poisonSpellName or not self.enabled then return end
	if not self.inited then
		self:InitFrames()
		self.inited = true
	end
	HemlockFrame:Hide()
	-- Autobuy part
	for itemName, v in pairs(self.db.profile.autoBuy) do
		if v then
			local toBuy = self.db.profile.reagentRequirements[itemName] - GetItemCount(itemName)
			if toBuy > 0 then
				Hemlock:BuyVendorItem(itemName, toBuy)
			end
		end
	end
	-- Check marchand items
	local haveNils = false
	self.claimedReagents = {}
	for i = 1, GetMerchantNumItems() do
		local id = GetMerchantItemID(i)
		local item = Item:CreateFromItemID(id)
		item:ContinueOnItemLoad(function()
			local link = GetMerchantItemLink(i)
			-- If this is a deathweed vendor, we'll assume he's selling poison.
			if link and strfind(link, "Hitem:5173:") then
				HemlockFrame:Show()
				Hemlock:BAG_UPDATE()
				-- This is a poison vendor, so the vendor run belongs here. Wait a moment first:
				-- merchant prices are only readable once the item data has loaded.
				if not self.vendorRunArmed then
					self.vendorRunArmed = true
					C_Timer.After(0.5, function() Hemlock:StartVendorRun() end)
				end
				-- Update initial inventory
				for reagent = 1, GetMerchantNumItems() do
					local id = GetMerchantItemID(reagent)
					local item = Item:CreateFromItemID(id)
					item:ContinueOnItemLoad(function()
						local reagentName = GetMerchantItemInfo(reagent)
						self.buyTable.InitialInventory[reagentName] = GetItemCount(reagentName)
					end)
				end
				return
			elseif not link then
				haveNils = true
			end
		end)
	end
	-- We are not supposed to see this anymore since we are using ContinueOnItemLoad
	if haveNils then
		self:Print(self:L("cached_data_warning"))
	end
end

function Hemlock:MERCHANT_CLOSED()
	self.vendorRunArmed = false
	-- Buying needs the vendor, crafting does not, so a closed vendor ends the buy phase and
	-- leaves a run that has got as far as crafting alone.
	if self.vendorRun and self.vendorRun.phase == "buying" then
		self:FinishVendorBuy()
	elseif self.vendorRun and self.vendorRun.phase == "planning" then
		-- The spending confirmation was never answered. Clear it, or the check that stops
		-- two runs overlapping would block every later run until a reload.
		StaticPopup_Hide("HEMLOCK_VENDORRUN")
		self.vendorRun = nil
	end
	local popup_confirmation = StaticPopupDialogs["HEMLOCK_CONFIRMATION"]
	if popup_confirmation then
		if confirmationCheckBoxFrame then confirmationCheckBoxFrame:Hide() end
		StaticPopup_Hide("HEMLOCK_CONFIRMATION");
	end
end

function Hemlock:BAG_UPDATE(bag_id)
	if HemlockFrame:IsVisible() then
		local CurrentInventoryReagents = 0
		local OnQueueReagents = 0
		-- Update button text
		for k, f in pairs(self.frames) do
			if f then
				local itemName, _, _, _, _, _, _, _, _, invTexture = GetItemInfo(f.item_id)
				itemName = StripPoisonRank(itemName)
				if f.item_type == 1 then
					Hemlock:ButtonText(f,itemName,f.item_type)
				elseif f.item_type == 2 then
					Hemlock:ButtonText(f,itemName,f.item_type)
				end
			end
		end
		-- Update CurrentInventory
		for reagent = 1, GetMerchantNumItems() do
			local id = GetMerchantItemID(reagent)
			local item = Item:CreateFromItemID(id)
			item:ContinueOnItemLoad(function()
				local reagentName = GetMerchantItemInfo(reagent)
				self.buyTable.CurrentInventory[reagentName] = GetItemCount(reagentName)
				CurrentInventoryReagents = CurrentInventoryReagents + 1
			end)
		end
		-- Enable frame based on inventory status
		for reagentNameOnQueue, reagentValueOnQueue in pairs(self.buyTable.OnQueue) do
			for reagentNameCurrentInventory, reagentValueCurrentInventory in pairs(self.buyTable.CurrentInventory) do
				if reagentNameOnQueue == reagentNameCurrentInventory then
					-- Hemlock:Print("|cff7777ffChecking queue item:|r",reagentNameCurrentInventory)
					-- Hemlock:Print("In Queue:", reagentValueOnQueue)
					-- Hemlock:Print("Initial inventory:", self.buyTable.InitialInventory[reagentNameCurrentInventory])
					local newReagents = reagentValueCurrentInventory - self.buyTable.InitialInventory[reagentNameCurrentInventory]
					-- Hemlock:Print("New Reagents:",newReagents)
					-- Hemlock:Print("Current Inventory:", reagentValueCurrentInventory)
					if newReagents >= reagentValueOnQueue then
						-- Hemlock:Print("|cffff7777Cleaning:|r",reagentNameOnQueue)
						self.buyTable.OnQueue[reagentNameOnQueue] = nil
					end
					-- Hemlock:Print("------------------")
				end
			end
		end
		-- Count how many reagents we have in our buy queue
		for k, v in pairs(Hemlock.buyTable.OnQueue) do
			OnQueueReagents = OnQueueReagents + 1
		end
		-- Enable Hemlock frames if the queue is empty
		if OnQueueReagents < 1 then
			-- Everything bought has landed in the bags: that is the vendor run's cue to craft.
			-- Deferred by a frame so this handler finishes first - crafting opens the Poisons
			-- window, which may well close the merchant frame the loops below still read.
			if self.vendorRun and self.vendorRun.phase == "buying" then
				C_Timer.After(0, function() Hemlock:FinishVendorBuy() end)
			end
			-- Hemlock:Print("|cff77ff77Enable frames|r")
			for k, v in pairs(self.frames) do
				v:Enable()
				v:GetNormalTexture():SetDesaturated(false)
			end
			-- Hemlock:Print("|cff77ff77Update initial inventory|r")
			for reagent = 1, GetMerchantNumItems() do
				local id = GetMerchantItemID(reagent)
				local item = Item:CreateFromItemID(id)
				item:ContinueOnItemLoad(function()
					local reagentName = GetMerchantItemInfo(reagent)
					self.buyTable.InitialInventory[reagentName] = GetItemCount(reagentName)
				end)
			end
		end
	end
end

function Hemlock:GetPoisonsInInventory(name)
	self.ignoreLowerRanks = Hemlock.db.profile.options.ignoreLowerRankPoisons

	if self.ignoreLowerRanks then
		-- Count only the rank Hemlock would actually make: the highest one you've LEARNED.
		-- The old version counted the highest rank found in your BAGS, so a stack of
		-- Instant Poison I left over from levelling met the threshold and Hemlock refused
		-- to make Instant Poison II.
		local rankName = self:GetMaxPoisonRank(name)
		if rankName then return GetItemCount(rankName) or 0 end
		-- rank unknown (never had the Poisons window open yet): fall through and count
		-- everything rather than claim you have none and buy a pile of reagents
	end

	-- Every rank counts towards the threshold.
	local totalCount = 0
	local rankStrings = {" X", " IX", " VIII", " VII", " VI", " V", " IV", " III", " II", " I", "I", ""}
	local parts = {}
	for _, suffix in ipairs(rankStrings) do
		local n = GetItemCount(name .. suffix) or 0
		if n > 0 then tinsert(parts, (name .. suffix) .. "=" .. n) end
		totalCount = totalCount + n
	end
	-- This path is the prime suspect for an inflated count, so say what it added up.
	if self.VRLog then
		self:VRLog("    allranks %s total=%d [%s]", tostring(name), totalCount, table.concat(parts, " "))
	end
	return totalCount
end

-- Run fn with the Poisons window open and loaded, opening it first if needed.
-- Classic used a fixed 0.1s delay; recipes here load asynchronously, so poll briefly.
function Hemlock:WithPoisonsWindow(fn, fromClick)
	if PoisonsWindowReady() then
		if self.VRLog then self:VRLog("WithPoisonsWindow: already open, running") end
		pcall(self.RefreshRankCache, self)
		local fnOk, fnErr = pcall(fn)
		if not fnOk and self.VRLog then self:VRLog("ERROR in WithPoisonsWindow callback: %s", tostring(fnErr)) end
		return "ready"
	end
	if not fromClick then
		-- Opening it needs a real click or keypress on the stack. From a timer or an event
		-- WoW refuses the call outright - that refusal is the ADDON_ACTION_BLOCKED line in
		-- the player's error log - and the window never becomes ready, so trying costs 2.5
		-- seconds of polling and an error report before the same prompt appears anyway.
		-- Every other caller is a button, a menu item or a slash command and passes true.
		if self.VRLog then self:VRLog("WithPoisonsWindow: no hardware event, not trying") end
		return "noclick"
	end
	local ok, opened = pcall(C_TradeSkillUI.OpenTradeSkill, POISONS_PROFESSION_ID)
	if self.VRLog then self:VRLog("WithPoisonsWindow: OpenTradeSkill ok=%s opened=%s", tostring(ok), tostring(opened)) end
	if not (ok and opened) then
		local castOk, castErr = pcall(CastSpellByName, self.poisonSpellName)
		if self.VRLog then self:VRLog("WithPoisonsWindow: CastSpellByName(%s) ok=%s err=%s",
			tostring(self.poisonSpellName), tostring(castOk), tostring(castErr)) end
	end
	local tries = 0
	local function wait()
		tries = tries + 1
		if PoisonsWindowReady() then
			if self.VRLog then self:VRLog("WithPoisonsWindow: ready after %d tries, running", tries) end
			pcall(self.RefreshRankCache, self) -- note each poison's highest rank while we can
			local fnOk, fnErr = pcall(fn)
			if not fnOk and self.VRLog then self:VRLog("ERROR in WithPoisonsWindow callback: %s", tostring(fnErr)) end
		elseif tries < 25 then
			C_Timer.After(0.1, wait)
		else
			if self.VRLog then self:VRLogWindow("WithPoisonsWindow gave up") end
			self:Print(self:L("poisons_window_failed"))
			-- What we actually saw, so "it would not open" can be told apart from a window
			-- that opened on the wrong profession or never reported itself ready.
			local info = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
			self:Print(("|cff999999shown=%s profession=%s ready=%s openedviaapi=%s|r"):format(
				tostring(ProfessionsFrame and ProfessionsFrame:IsShown()),
				tostring(info and info.professionID),
				tostring(C_TradeSkillUI.IsTradeSkillReady and C_TradeSkillUI.IsTradeSkillReady()),
				tostring(opened)))
		end
	end
	C_Timer.After(0.1, wait)
	return "trying"
end

-- Remember which rank a poison resolved to, so the UI can show it when the Poisons
-- window is closed - recipes are only readable while that window is open.
function Hemlock:RememberRank(poisonName, rankName, recipeID)
	if not (self.db and self.db.profile) then return end
	self.db.profile.maxRankCache = self.db.profile.maxRankCache or {}
	self.db.profile.maxRankCache[poisonName] = { name = rankName, id = recipeID }
end

-- The highest rank we last saw learned, without needing the Poisons window open.
function Hemlock:GetCachedRank(poisonName)
	local cache = self.db and self.db.profile and self.db.profile.maxRankCache
	local entry = cache and cache[poisonName]
	if entry then return entry.name, entry.id end
end

-- Re-read every tracked poison's highest rank. Only meaningful while the Poisons window
-- is open, so it's called right after anything that opens it.
function Hemlock:RefreshRankCache()
	if not PoisonsWindowReady() then return end
	for poisonName in pairs(self.db.profile.poisonRequirements or {}) do
		local _, recipeID = self:GetMaxPoisonRank(poisonName) -- caches as a side effect
		-- The vendor run plans its shopping from this, because standing at a vendor the
		-- Poisons window is shut and the recipes cannot be read at all.
		if self.RememberRecipe then self:RememberRecipe(poisonName, recipeID) end
	end
end


--[[*** The Poisons window button ***]]--
--
-- Everything here is gated on poisons costing NOTHING to craft, which is what the Reagent
-- Economy legacy perk does. That is deliberately NOT a check for the perk itself: the
-- legacy tree is not readable from Lua, but its effect is - the recipe schematic comes back
-- with an empty reagent list, confirmed in game on 2026-12-22. Without the perk
-- PoisonsAreFree() is never true, the button is never even created, and a rogue without the
-- trait sees no change whatsoever.

function Hemlock:PoisonsAreFree()
	if not (self.db and self.db.profile) then return false end
	for name, wanted in pairs(self.db.profile.poisonRequirements or {}) do
		if (wanted or 0) > 0 and not self.db.profile.dontUse[name] then
			local recipe = self.RefreshRecipe and self:RefreshRecipe(name)
			if recipe and #recipe.reagents == 0 then return true end
		end
	end
	return false
end

-- Poisons below their threshold, as "19x Deadly Poison". Standalone reagents are left out:
-- this button only makes things, and it cannot make Flash Powder.
function Hemlock:PoisonShortfall()
	local lines, total = {}, 0
	if not (self.db and self.db.profile) then return lines, total end
	for name, wanted in pairs(self.db.profile.poisonRequirements or {}) do
		if (wanted or 0) > 0 and not self.db.profile.dontUse[name] then
			local short = wanted - self:GetPoisonsInInventory(name)
			if short > 0 then
				total = total + short
				lines[#lines + 1] = short .. "x " .. name
			end
		end
	end
	table.sort(lines)
	return lines, total
end

local craftButton

-- Blizzard's Create cluster, to sit beside. Its path has moved around between versions of
-- the professions UI, so try the ones that have existed rather than hardcode one, and take
-- the LEFTMOST of them so we land outside the group instead of on top of it. Whichever
-- matched is left in Hemlock.craftButtonAnchor, so a button in the wrong place can be
-- diagnosed by asking rather than by guessing.
local function CraftButtonAnchor()
	local page = ProfessionsFrame and ProfessionsFrame.CraftingPage
	local candidates = {
		{ "CraftingPage.CreateAllButton", page and page.CreateAllButton },
		{ "CraftingPage.CreateMultipleInputBox", page and page.CreateMultipleInputBox },
		{ "CraftingPage.CreateButton", page and page.CreateButton },
		{ "ProfessionsFrameCraftingPageCreateButton", _G and _G.ProfessionsFrameCraftingPageCreateButton },
	}
	local best, how
	for _, candidate in ipairs(candidates) do
		local frame = candidate[2]
		if type(frame) == "table" and type(frame.GetLeft) == "function" and frame:IsShown() then
			local left = frame:GetLeft()
			if left and (not best or left < best:GetLeft()) then
				best, how = frame, candidate[1]
			end
		end
	end
	return best, how or "none"
end

-- Re-run on every show: the crafting page rebuilds its buttons, and an anchor to a frame
-- that has since been re-laid-out is how an addon button ends up floating in the middle of
-- someone's screen.
local function PlaceCraftButton(b)
	local anchor, how = CraftButtonAnchor()
	Hemlock.craftButtonAnchor = how
	b:ClearAllPoints()
	if anchor then
		-- Live in the SAME frame as the button it sits beside, above it. Parented to
		-- ProfessionsFrame while positioned over the crafting page, this button was drawn
		-- underneath the page's artwork: it kept its tooltip and its click, because the
		-- page's panel takes no mouse input, but not one pixel of it was visible. Reported
		-- in game on 2026-12-23. A child draws above its parent, so becoming a child of the
		-- page is the fix; the level bump covers the page's other children too.
		local host = anchor:GetParent() or ProfessionsFrame
		b:SetParent(host)
		b:SetFrameStrata(host:GetFrameStrata())
		b:SetFrameLevel(math.max(host:GetFrameLevel() or 1, anchor:GetFrameLevel() or 1) + 5)
		b:SetPoint("RIGHT", anchor, "LEFT", -6, 0)
	else
		-- Nothing recognisable to sit beside, so use the window's own bottom edge, which is
		-- clear of the page and was visible there before any of this.
		b:SetParent(ProfessionsFrame)
		b:SetFrameLevel((ProfessionsFrame:GetFrameLevel() or 1) + 5)
		b:SetPoint("BOTTOMRIGHT", ProfessionsFrame, "BOTTOMRIGHT", -12, 8)
	end
end

-- Sized to its own label: it sits in a row of Blizzard's buttons, where a fixed width
-- either crowds them or leaves a gap. Re-run on every relabel, since the armed label
-- carries a poison name and a count and is much wider than the resting one.
local function SizeCraftButton(b)
	local textWidth = (b.GetTextWidth and b:GetTextWidth()) or 90
	b:SetSize(math.max(100, textWidth + 28), 22)
end

local function BuildCraftButton()
	if craftButton then return craftButton end
	if not ProfessionsFrame then return nil end
	local ok, b = pcall(CreateFrame, "Button", "HemlockCraftButton", ProfessionsFrame,
		"UIPanelButtonTemplate")
	if not ok or not b then return nil end
	b:SetText(Hemlock:L("freecraft_button"))
	SizeCraftButton(b)
	b:SetScript("OnClick", function() Hemlock:CraftButtonPressed() end)
	b:SetScript("OnEnter", function(self2)
		GameTooltip:SetOwner(self2, "ANCHOR_RIGHT")
		GameTooltip:AddLine(Hemlock:L("freecraft_button"))
		if Hemlock.craftArmed then
			GameTooltip:AddLine(Hemlock.craftArmed, 1, 1, 1)
			GameTooltip:AddLine(Hemlock:L("freecraft_armed_tooltip"), 0.6, 0.6, 0.6, true)
		else
			for _, line in ipairs(Hemlock:PoisonShortfall()) do
				GameTooltip:AddLine(line, 1, 1, 1)
			end
			GameTooltip:AddLine(Hemlock:L("freecraft_tooltip"), 0.6, 0.6, 0.6, true)
		end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	craftButton = b
	return b
end

-- Put the next craft on the button itself instead of in a dialog. The game clamps every
-- free craft to one item (measured in game on 2026-12-22: asked=19 made=1), so a batch is
-- impossible and the player must supply one hardware event per poison either way. A dialog
-- costs a mouse trip and a focus change for each of those; the same button, relabelled with
-- what is left, costs a click in a spot that never moves.
--
-- Returns false if there is nowhere visible to put it, which sends the caller back to the
-- popup rather than leaving a run waiting on a click nobody can make.
-- The one place a press on the craft button is handled, whether it arrived as a mouse
-- click or through the keybinding. Both are hardware events, which is all crafting cares
-- about. Armed means a run has a craft lined up and is waiting for one; the popup the
-- non-free path uses exists only to harvest a press, and this button already is one.
function Hemlock:CraftButtonPressed()
	if self.craftArmed and self.vendorRun and self.vendorRun.pending then
		self:DoPendingCraft()
		self:SetCraftButtonBusy()
	elseif self.vendorRun then
		-- A run is going and is not waiting on a press, so it is mid-cast. Starting a second
		-- run over the top of it would cut the first one's craft short.
		return
	else
		self:StartCraftOnly()
	end
end

-- The binding stands in for clicking the button, so it does nothing when there is no button
-- to click. That also means a HELD key is harmless: the button is disabled for the length of
-- the cast, so the repeats that land during it are dropped, and the first one to arrive
-- after it re-arms makes the next poison.
function Hemlock:CraftKeyPressed()
	local b = _G.HemlockCraftButton
	-- Throttled, because a HELD key arrives as a stream and an unthrottled line per repeat
	-- would push the rest of the run out of a bounded trace - destroying the evidence we
	-- are collecting it for. Also the proof of whether auto-repeat reaches a binding: more
	-- than one line per press means it does.
	local now = GetTime()
	if (now - (self.lastKeyLog or 0)) > 1 then
		self.lastKeyLog = now
		self:VRLog("CraftKeyPressed: button=%s shown=%s enabled=%s armed=%s run=%s",
			tostring(b ~= nil), tostring(b and b:IsShown()), tostring(b and b:IsEnabled()),
			tostring(self.craftArmed), tostring(self.vendorRun and self.vendorRun.phase))
	end
	if not (b and b:IsShown() and b:IsEnabled()) then return end
	self:CraftButtonPressed()
end

-- Give the keybinding a default the first time the button is of any use, so it works out
-- of the box instead of waiting to be discovered in the options.
--
-- Deliberately conservative. Taking a key someone already uses is how an addon earns an
-- uninstall, so this only acts when the key is bound to NOTHING, only once ever, and only
-- here - which means only for a rogue who actually has Reagent Economy and has the Poisons
-- window open, rather than every rogue who installs Hemlock. It also says so in chat, since
-- a key that changes silently is worse than one that was never set.
local DEFAULT_CRAFT_KEY = "F11"

function Hemlock:SeedCraftBinding()
	if not (self.db and self.db.profile) or self.db.profile.bindingSeeded then return end
	self.db.profile.bindingSeeded = true
	if type(GetBindingAction) ~= "function" or type(SetBinding) ~= "function" then return end
	-- Already ours from an earlier character or a hand-made binding: leave it alone.
	if GetBindingKey and GetBindingKey("HEMLOCKFOREVER_CRAFT") then return end
	local taken = GetBindingAction(DEFAULT_CRAFT_KEY)
	if taken and taken ~= "" then
		self:VRLog("SeedCraftBinding: %s already does %s, leaving it", DEFAULT_CRAFT_KEY,
			tostring(taken))
		return
	end
	if not pcall(SetBinding, DEFAULT_CRAFT_KEY, "HEMLOCKFOREVER_CRAFT") then return end
	pcall(SaveBindings, GetCurrentBindingSet and GetCurrentBindingSet() or 1)
	self:VRLog("SeedCraftBinding: bound %s", DEFAULT_CRAFT_KEY)
	self:Print(self:L("freecraft_bound", DEFAULT_CRAFT_KEY))
end

function Hemlock:ArmCraftButton(name, remaining)
	if not (ProfessionsFrame and ProfessionsFrame.IsShown and ProfessionsFrame:IsShown()) then
		return false
	end
	local b = BuildCraftButton()
	if not b then return false end
	self.craftArmed = self:L("freecraft_armed", tostring(name), tostring(remaining))
	b:SetText(self.craftArmed)
	SizeCraftButton(b)
	b:Enable()
	PlaceCraftButton(b)
	b:Show()
	-- Refresh the count under a cursor that is already resting on the button.
	pcall(function() if GameTooltip:IsOwned(b) then b:GetScript("OnEnter")(b) end end)
	return true
end

-- Between the click and the end of the cast there is nothing to click for, and a second
-- CraftRecipe mid-cast would cut the first one short.
function Hemlock:SetCraftButtonBusy()
	self.craftArmed = nil
	if not craftButton then return end
	craftButton:SetText(self:L("freecraft_busy"))
	SizeCraftButton(craftButton)
	craftButton:Disable()
end

function Hemlock:DisarmCraftButton()
	self.craftArmed = nil
	if not craftButton then return end
	craftButton:SetText(self:L("freecraft_button"))
	SizeCraftButton(craftButton)
	craftButton:Enable()
end

function Hemlock:UpdateCraftButton()
	-- A run owns the button while it is armed or casting: relabelling it back to its resting
	-- text here would lose the count, and hiding it would strand the run.
	if self.craftArmed or (self.vendorRun and self.vendorRun.phase == "crafting") then return end
	-- The one authority on whether the open window is Poisons. PoisonShortfall answers from
	-- the bags and PoisonsAreFree from the recipe cache, and neither knows which profession
	-- is showing, so without this the button appeared beside the Create button of every
	-- tradeskill - reported in game on 2026-12-23. It got there through the giving-up branch
	-- of PoisonsWindowOpened, which calls this after six seconds of never becoming ready.
	if not PoisonsWindowReady() then
		if craftButton then craftButton:Hide() end
		return
	end
	local _, total = self:PoisonShortfall()
	if total <= 0 or not self:PoisonsAreFree() then
		if craftButton then craftButton:Hide() end
		return
	end
	local b = BuildCraftButton()
	if not b then return end
	PlaceCraftButton(b)
	b:Show()
	pcall(self.SeedCraftBinding, self)
end

-- Both mean "the window is now showing some tradeskill": which one it is gets decided in
-- PoisonsWindowOpened, exactly as it is for an OnShow.
function Hemlock:TRADE_SKILL_SHOW()
	self:PoisonsWindowOpened()
end

Hemlock.TRADE_SKILL_DATA_SOURCE_CHANGED = Hemlock.TRADE_SKILL_SHOW

function Hemlock:HookPoisonsWindow()
	if self.poisonsHooked then return end
	if not (ProfessionsFrame and ProfessionsFrame.HookScript) then return end
	self.poisonsHooked = true
	ProfessionsFrame:HookScript("OnShow", function() Hemlock:PoisonsWindowOpened() end)
	ProfessionsFrame:HookScript("OnHide", function()
		-- Closing the window is the only way out of an armed run: there is no Cancel on a
		-- button the way there was on the popup, so the run has to end with the window.
		if Hemlock.craftArmed or (Hemlock.vendorRun and Hemlock.vendorRun.phase == "crafting") then
			Hemlock:DisarmCraftButton()
			Hemlock:VRLog("poisons window closed while crafting - ending the run")
			Hemlock:ReportVendorRun()
		end
		if craftButton then craftButton:Hide() end
	end)
	if ProfessionsFrame:IsShown() then self:PoisonsWindowOpened() end
end

-- The window is shown before its recipes can be read, so wait for ready rather than reading
-- nothing and concluding there is nothing to make. PoisonsWindowReady also insists on the
-- Poisons profession, so opening any other tradeskill leaves the button hidden.
function Hemlock:PoisonsWindowOpened()
	-- Switching profession inside the open window lands here as well as opening it does, so a
	-- button resting over Poisons has to go at once rather than when the poll below gives up,
	-- and there is nothing to wait for on a window that is some other tradeskill.
	if OtherProfessionOpen() then
		if self.craftArmed or (self.vendorRun and self.vendorRun.phase == "crafting") then
			self:DisarmCraftButton()
			self:VRLog("another profession opened while crafting - ending the run")
			self:ReportVendorRun()
		end
		if craftButton then craftButton:Hide() end
		self.poisonsOpenPending = nil
		return
	end
	if self.poisonsOpenPending then return end
	self.poisonsOpenPending = true
	local tries = 0
	local function ready()
		tries = tries + 1
		if PoisonsWindowReady() then
			self.poisonsOpenPending = nil
			-- The only place a hand-opened window refreshes what Hemlock remembers.
			pcall(self.RefreshRankCache, self)
			pcall(self.UpdateCraftButton, self)
		elseif tries < 30 then
			C_Timer.After(0.2, ready)
		else
			self.poisonsOpenPending = nil
			pcall(self.UpdateCraftButton, self)
		end
	end
	C_Timer.After(0.1, ready)
end

-- Returns the name and recipe ID of the highest learned rank of a poison.
function Hemlock:GetMaxPoisonRank(poisonName)
	-- With the Poisons window closed there are no recipes to read, so fall back to what
	-- we saw last time. That's what the buy window's tooltips rely on.
	if not PoisonsWindowReady() then
		local cachedName, cachedID = self:GetCachedRank(poisonName)
		if cachedName then return cachedName, cachedID end
	end
	local ranks = {}
	local pattern = gsub(poisonName, "%-", "%%-") -- "Mind-numbing" must not act as a pattern
	for _, recipeID in ipairs(C_TradeSkillUI.GetAllRecipeIDs()) do
		local info = C_TradeSkillUI.GetRecipeInfo(recipeID)
		if info and info.learned and info.name and strfind(info.name, pattern, 1) then
			tinsert(ranks, {info.name, recipeID})
		end
	end
	-- 20 is way more than we need, but eh.
	local rankStrings = {"XX", "XIX", "XVIII", "XVII", "XVI", "XV", "XIV", "XIII", "XII", "XI", "X", "IX", "VIII", "VII", "VI", "V", "IV", "III", "II", "I"}
	for idx, str in ipairs(rankStrings) do
		for k, v in ipairs(ranks) do
			if v[1] == poisonName .. " " .. str then
				self:RememberRank(poisonName, v[1], v[2])
				return v[1], v[2]
			end
		end
	end
	if not ranks[1] then
		-- The live scan came back empty. That is not proof the poison is unknown: the
		-- recipe list may not be populated yet. Prefer what we remembered, because a nil
		-- here sends GetPoisonsInInventory down its count-every-rank path, where leftover
		-- low ranks clear the threshold and the poison is skipped as "already stocked".
		local cachedName, cachedID = self:GetCachedRank(poisonName)
		if cachedName then return cachedName, cachedID end
		return -- genuinely nothing known; the caller counts every rank instead
	end
	self:RememberRank(poisonName, ranks[1][1], ranks[1][2])
	return ranks[1][1], ranks[1][2]
end

function Hemlock:BuyVendorItem(pName, count, countTo)
	if MerchantFrame:IsVisible() then
		for i = 1, GetMerchantNumItems() do
			local name, tex, price, qty, available, usable = GetMerchantItemInfo(i)
			if name then
				local itemName, itemLink, itemRarity, itemLevel, itemMinLevel, itemType, itemSubType, itemStackCount, itemEquipLoc, invTexture = GetItemInfo(GetMerchantItemLink(i))
				if name == pName then
					local ct = 0
					if count == nil and countTo ~= nil and GetMerchantItemLink(i) ~= nil then
						local pCt = GetItemCount(GetMerchantItemLink(i))
						ct = pCt - countTo
					elseif count then
						ct = count
					end
					-- Hemlock:Print("|cff7777ffPlanned:",ct.."x"..itemLink);
					while ct > 0 do
						local ctam
						if (ct > itemStackCount) then
							ctam = itemStackCount
							-- Hemlock:Print("|cffff7777Buying stack:",ctam.."x".. itemName)
						else
							ctam = ct
							-- Hemlock:Print("|cff77ff77Last items:",ctam.."x".. itemName)
						end
						ct = ct - ctam
						-- Hemlock:Print("Need to buy:",ct.."x".. itemName);
						BuyMerchantItem(i, ctam)
					end
					return ct
				end
			end
		end
	end
	return false
end

function Hemlock:GetNeededPoisons(name, frame)
	local v = name
	local amt = self.db.profile.poisonRequirements[name]
	local poison, recipeID = self:GetMaxPoisonRank(v)
	local buyConfirmation = Hemlock.db.profile.options.buyConfirmation
	local popupText = ""
	for k,v in pairs(self.buyTable.ConfirmationPopup) do self.buyTable.ConfirmationPopup[k] = nil end
	self.noMessage = false
	if not poison then
		Hemlock:PrintMessage(self:L("poison_not_learned", name))
		return
	end
	local skillIndex = recipeID -- claimedReagents keeps its classic shape, keyed by recipe
	if not self.claimedReagents[skillIndex] then self.claimedReagents[skillIndex] = {} end
	if poison then
		local schematic = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
		local reagents = {}
		for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
			local reagent = slot.reagents and slot.reagents[1]
			if reagent and reagent.itemID then
				tinsert(reagents, {
					name = C_Item.GetItemNameByID(reagent.itemID) or GetItemInfo(reagent.itemID),
					count = slot.quantityRequired,
					have = GetItemCount(reagent.itemID),
				})
			end
		end
		local count = Hemlock:GetPoisonsInInventory(name)
		local toMake = math.ceil((amt - count) / math.max(schematic.quantityMin or 1, 1))
		if toMake > 0 then
			for _, r in ipairs(reagents) do
				local reagentName, reagentCount, playerReagentCount = r.name, r.count, r.have
				local toBuy = (reagentCount * toMake)
				local need = toBuy
				for k,v in pairs(self.claimedReagents) do
					if v[reagentName] and k ~= skillIndex and playerReagentCount < 0 then
						playerReagentCount = playerReagentCount - v[reagentName]
					end
				end
				toBuy = toBuy - playerReagentCount
				if toBuy > 0 then
					self.buyTable.ConfirmationPopup[reagentName] = toBuy
					self.noMessage = true
				else
					self.claimedReagents[skillIndex][reagentName] = need
				end
			end
			if not self.noMessage then
				C_TradeSkillUI.CraftRecipe(recipeID, toMake)
				self.claimedReagents[skillIndex] = nil
				return
			end
		else
			Hemlock:PrintMessage(self:L("skipping", name, amt, count))
			PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON);
		end
	end
	for rName, rToBuy in pairs(self.buyTable.ConfirmationPopup) do
		if rName and type(rToBuy) ~= "table" then
			popupText = popupText .. "\n" .. rName .. "|cffffd200 x " .. rToBuy .. "|r"
		end
	end
	if popupText ~= "" then
		if buyConfirmation then
			Hemlock:ConfirmationPopup(popupText,frame,name)
		else
			Hemlock:ConfirmationPopupAccepted(frame,name)
		end
	end
end

function Hemlock:L(str, ...)
	local s = nil
	if HemlockLocalization[GetLocale()] and HemlockLocalization[GetLocale()][str] then
		s = HemlockLocalization[GetLocale()][str]
	elseif HemlockLocalization["enUS"] and HemlockLocalization["enUS"][str] then
		s = HemlockLocalization["enUS"][str]
	else
		s = "INVALID LOCALIZATION KEY: " .. str
	end
	for k,v in pairs({...}) do
		s = gsub(s, "$S", v, 1)
	end
	return s
end

-- Classic Hemlock scanned tooltips to cache poison data. The modern profession API loads
-- recipes along with the window, so "scan" now just opens the Poisons window.
function Hemlock:ScanPoisons()
	self:WithPoisonsWindow(function() self:Print(self:L("scan_not_needed")) end, true) -- /hemlock scan
end
