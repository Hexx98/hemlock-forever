if (select(2, UnitClass("player"))) ~= "ROGUE" then return end

--[[*** Hemlock Forever: the minimap button and the settings window ***]]--
-- Hand-rolled rather than LibDBIcon-1.0: nothing in Libs/ provides it, and the whole job
-- is the sixty lines below - an embedded dependency would be the larger of the two.
--
-- The settings window is not new UI at all. AceGUI-3.0 and AceConfigDialog-3.0 were
-- already sitting in Libs/, and the options tree Register() builds already describes every
-- setting; it had simply never been opened in a window. The one thing in the way was the
-- TOC loading AceGUI-3.0.lua directly, which skips AceGUI-3.0.xml and so loaded the
-- library without any of its 23 widgets.

-- The removed classic globals live as file-local shims at the top of Hemlock.lua, which
-- means they are NOT visible here - Hemlock.api is how they cross files, and VendorRun.lua
-- does exactly this. Omitting it is what made the tooltip call a nil GetItemCount and throw
-- for anyone whose other addons had not happened to restore the global: Pawn's compat layer
-- re-creates it (`alias("GetItemCount", C_Item.GetItemCount)`), so with Pawn installed this
-- bug is invisible, which is precisely why it shipped.
local api = Hemlock.api
local GetItemCount = api.GetItemCount

local BUTTON_SIZE = 31
-- Built by media/make-icon.py from media/logo-source.png. Deliberately NOT the same file
-- as the addon list uses: that one is the whole logo, which is mud in the ~20px hole this
-- button has. This one is a tight crop of the hood and eyes, which still reads.
local ICON = "Interface\\AddOns\\HemlockForever\\media\\icon-minimap.tga"
local DEFAULT_ANGLE = 198 -- lower left, where few addons park anything

local button

--[[*** The window ***]]--

function Hemlock:OpenConfigWindow()
	local dialog = LibStub and LibStub("AceConfigDialog-3.0", true)
	if not dialog then
		self:Print(self:L("ui_nodialog"))
		return
	end
	-- Opening an already-open window toggles it shut, so the button works as a switch.
	if dialog.OpenFrames and dialog.OpenFrames["Hemlock"] then
		dialog:Close("Hemlock")
		return
	end
	dialog:SetDefaultSize("Hemlock", 640, 520)
	local ok, err = pcall(dialog.Open, dialog, "Hemlock")
	if not ok then
		-- A missing AceGUI widget shows up here rather than silently doing nothing.
		self:Print("|cffff5555Hemlock:|r " .. tostring(err))
	end
end

--[[*** What the tooltip says ***]]--

-- A cheap read of what you are short of: thresholds against bag counts, no recipes and no
-- trace writes, because this runs every time the cursor crosses the button.
function Hemlock:ShortfallSummary()
	local lines = {}
	for name, wanted in pairs(self.db.profile.poisonRequirements or {}) do
		if (wanted or 0) > 0 and not self.db.profile.dontUse[name] then
			local short = wanted - self:GetPoisonsInInventory(name)
			if short > 0 then tinsert(lines, short .. "x " .. name) end
		end
	end
	for name, wanted in pairs(self.db.profile.reagentRequirements or {}) do
		if (wanted or 0) > 0 and not self.db.profile.dontUse[name] then
			-- pcall'd: this runs on every mouseover, and a tooltip is the last thing that
			-- should be able to throw. A count we cannot read is simply left out.
			local ok, held = pcall(GetItemCount, name)
			local short = wanted - ((ok and held) or 0)
			if ok and short > 0 then tinsert(lines, short .. "x " .. name) end
		end
	end
	table.sort(lines)
	return lines
end

--[[*** The quick menu ***]]--

local dropdown

local function SetMode(mode)
	Hemlock.db.profile.options.vendorRun = mode
	Hemlock:Print(Hemlock:L("option_vendorRun"), "-|cffffd200",
		Hemlock:L("option_vendorRun_" .. mode) .. "|r")
	Hemlock:RefreshOptions()
end

-- An Ace3-shaped menu table, the same thing the poison buttons hand to LibDropdown.
local function QuickMenu()
	local current = Hemlock.db.profile.options.vendorRun or "off"
	local function modeEntry(mode, order)
		return {
			type = "execute",
			order = order,
			name = (current == mode and "|cff00ff00" or "|cffffffff")
				.. Hemlock:L("option_vendorRun_" .. mode) .. "|r",
			desc = "|cffffd200" .. Hemlock:L("option_vendorRun_desc") .. "|r",
			func = function() SetMode(mode) end,
		}
	end
	return {
		type = "group",
		args = {
			off  = modeEntry("off", 1),
			buy  = modeEntry("buy", 2),
			make = modeEntry("make", 3),
			run = {
				type = "execute",
				order = 10,
				name = "|cffffffff" .. Hemlock:L("cmd_run") .. "|r",
				desc = "|cffffd200" .. Hemlock:L("cmd_run_desc") .. "|r",
				func = function() Hemlock:StartVendorRun(true) end,
			},
			craft = {
				type = "execute",
				order = 11,
				name = "|cffffffff" .. Hemlock:L("cmd_craft") .. "|r",
				desc = "|cffffd200" .. Hemlock:L("cmd_craft_desc") .. "|r",
				func = function() Hemlock:StartCraftOnly() end,
			},
			settings = {
				type = "execute",
				order = 20,
				name = "|cffffffff" .. Hemlock:L("ui_settings") .. "|r",
				func = function() Hemlock:OpenConfigWindow() end,
			},
			hide = {
				type = "execute",
				order = 21,
				name = "|cffffffff" .. Hemlock:L("ui_hidebutton") .. "|r",
				desc = "|cffffd200" .. Hemlock:L("ui_hidebutton_desc") .. "|r",
				func = function()
					Hemlock.db.profile.options.minimapHide = true
					Hemlock:UpdateMinimapButton()
					Hemlock:Print(Hemlock:L("ui_hidden"))
				end,
			},
		},
	}
end

--[[*** The button ***]]--

-- Where on the rim to sit. Radius from the minimap's own size rather than a fixed 80, so
-- it still lands on the edge for anyone running a resized or replacement minimap.
local function Reposition()
	if not button then return end
	local angle = math.rad(Hemlock.db.profile.options.minimapAngle or DEFAULT_ANGLE)
	local r = (Minimap:GetWidth() / 2) + 10
	button:ClearAllPoints()
	button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
end

local function DragUpdate()
	local mx, my = Minimap:GetCenter()
	if not mx then return end
	local scale = Minimap:GetEffectiveScale()
	local cx, cy = GetCursorPosition()
	-- Cursor coordinates come back in screen pixels; everything else here is in the
	-- minimap's own scale, so divide before comparing them.
	cx, cy = cx / scale, cy / scale
	Hemlock.db.profile.options.minimapAngle = math.deg(math.atan2(cy - my, cx - mx))
	Reposition()
end

local function BuildTooltip()
	GameTooltip:SetOwner(button, "ANCHOR_LEFT")
	GameTooltip:AddLine("Hemlock Forever")
	local mode = Hemlock.db.profile.options.vendorRun or "off"
	GameTooltip:AddLine(Hemlock:L("option_vendorRun") .. ": |cffffd200"
		.. Hemlock:L("option_vendorRun_" .. mode) .. "|r", 1, 1, 1)
	local short = Hemlock:ShortfallSummary()
	if #short > 0 then
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(Hemlock:L("ui_short"), 1, 0.82, 0)
		for _, line in ipairs(short) do
			GameTooltip:AddLine(line, 1, 1, 1)
		end
	else
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(Hemlock:L("ui_stocked"), 0.4, 1, 0.4)
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine(Hemlock:L("ui_tip_left"), 0.6, 0.6, 0.6)
	GameTooltip:AddLine(Hemlock:L("ui_tip_right"), 0.6, 0.6, 0.6)
	GameTooltip:AddLine(Hemlock:L("ui_tip_shift"), 0.6, 0.6, 0.6)
	GameTooltip:Show()
end

local function CreateButton()
	button = CreateFrame("Button", "HemlockMinimapButton", Minimap)
	button:SetSize(BUTTON_SIZE, BUTTON_SIZE)
	button:SetFrameStrata("MEDIUM")
	button:SetFrameLevel(8)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	button:SetMovable(true)

	local overlay = button:CreateTexture(nil, "OVERLAY")
	overlay:SetSize(53, 53)
	overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	overlay:SetPoint("TOPLEFT")

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetSize(20, 20)
	icon:SetTexture(ICON)
	-- The border art has a hole in it rather than being centred on the frame, so the icon
	-- is placed to match the hole, not the button.
	icon:SetPoint("TOPLEFT", 7, -5)
	-- A square logo inside a round ring reads as a sticker, so round it off. SetMask is the
	-- clean way; the texcoord trim is the fallback, which just crops the corners in a bit.
	if not pcall(icon.SetMask, icon, "Interface\\CharacterFrame\\TempPortraitAlphaMask") then
		icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	end
	button.icon = icon

	button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

	button:SetScript("OnEnter", BuildTooltip)
	button:SetScript("OnLeave", function() GameTooltip:Hide() end)

	button:SetScript("OnDragStart", function(self)
		GameTooltip:Hide()
		self:SetScript("OnUpdate", DragUpdate)
	end)
	button:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
	end)

	button:SetScript("OnClick", function(self, mouseButton)
		GameTooltip:Hide()
		if IsShiftKeyDown() then
			Hemlock:StartVendorRun(true)
			return
		end
		if mouseButton == "RightButton" then
			if dropdown and dropdown:IsShown() then
				dropdown:Hide()
				return
			end
			dropdown = LibStub("LibDropdown-1.0"):OpenAce3Menu(QuickMenu())
			dropdown:SetPoint("TOPRIGHT", self, "BOTTOMLEFT", 0, 0)
		else
			Hemlock:OpenConfigWindow()
		end
	end)

	Reposition()
end

function Hemlock:UpdateMinimapButton()
	if self.db.profile.options.minimapHide then
		if button then button:Hide() end
		return
	end
	if not button then CreateButton() end
	Reposition()
	button:Show()
end

-- The addon-list menu by the minimap, for one TOC line. Costs nothing and covers anyone
-- who keeps their minimap clear of buttons on purpose.
function Hemlock_OnAddonCompartmentClick()
	Hemlock:OpenConfigWindow()
end
