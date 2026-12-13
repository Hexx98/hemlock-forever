if (select(2, UnitClass("player"))) ~= "ROGUE" then return end
local addOnName = ...

-- main frame. Local on purpose: this used to be a plain global called `frame`, which is
-- about the most collidable name an addon can leave lying around in _G. Everything below
-- uses the OnShow handler's own `frame` parameter, so nothing else had to change.
local frame = CreateFrame("Frame","HemlockOptions")
frame.name = addOnName
-- InterfaceOptions_AddCategory was replaced by the Settings API on modern clients.
if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
	local category = Settings.RegisterCanvasLayoutCategory(frame, frame.name)
	-- Do NOT overwrite category.ID. Blizzard puts a NUMBER there, and that number is what
	-- C_SettingsUtil.OpenSettingsPanel wants; writing the addon's name over it is what made
	-- /hemlock options throw "bad argument #1 to 'OpenSettingsPanel' (outside of expected
	-- range)" - a string where an integer was being range-checked. Keep the real id and
	-- hand the category itself to whoever needs to open this panel.
	Settings.RegisterAddOnCategory(category)
	frame.settingsCategory = category
end
if not frame.settingsCategory and InterfaceOptions_AddCategory then
	InterfaceOptions_AddCategory(frame)
end
frame:Hide()

frame:SetScript("OnShow", function(frame)
	local options = {}
	local title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -16)
	title:SetText(addOnName)

	local description = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	description:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
	description:SetText("Minimalistic addon to automate poison buying and creation, for WoW Forever")

	local function newCheckbox(name, label, description, onClick)
		-- InterfaceOptionsCheckButtonTemplate may not exist on this client
		local ok, check = pcall(CreateFrame, "CheckButton", "HemlockCheckBox" .. name, frame, "InterfaceOptionsCheckButtonTemplate")
		if not ok then
			check = CreateFrame("CheckButton", "HemlockCheckBox" .. name .. "Alt", frame, "UICheckButtonTemplate")
			_G["HemlockCheckBox" .. name] = check
		end
		check:SetScript("OnClick", function(self)
			local tick = self:GetChecked()
			onClick(self, tick and true or false)
			if tick then
				PlaySound(856)
			else
				PlaySound(857)
			end
		end)
		check.label = _G[check:GetName() .. "Text"] or check.Text or check.text
		if not check.label then
			check.label = check:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			check.label:SetPoint("LEFT", check, "RIGHT", 2, 0)
		end
		check.label:SetText(label)
		check.tooltipText = label
		check.tooltipRequirement = description
		return check
	end

	smartPoisonCount = newCheckbox(
		"SmartPoisonCount",
		Hemlock:L("option_smartPoisonCount"),
		Hemlock:L("option_smartPoisonCount_desc"),
		function(self, value) Hemlock.db.profile.options.smartPoisonCount = value; Hemlock:InitFrames() end)
	smartPoisonCount:SetChecked(Hemlock.db.profile.options.smartPoisonCount)
	smartPoisonCount:SetPoint("TOPLEFT", description, "BOTTOMLEFT", -2, -16)

	chatMessages = newCheckbox(
		"ChatMessages",
		Hemlock:L("option_chatMessages"),
		Hemlock:L("option_chatMessages_desc"),
		function(self, value) Hemlock.db.profile.options.chatMessages = value end)
	chatMessages:SetChecked(Hemlock.db.profile.options.chatMessages)
	chatMessages:SetPoint("TOPLEFT", smartPoisonCount, "BOTTOMLEFT", 0, -8)

	alternativeWoundPoisonIcon = newCheckbox(
		"AlternativeWoundPoisonIcon",
		Hemlock:L("option_alternativeWoundPoisonIcon"),
		Hemlock:L("option_alternativeWoundPoisonIcon_desc"),
		function(self, value) Hemlock.db.profile.options.alternativeWoundPoisonIcon = value; Hemlock:InitFrames() end)
	alternativeWoundPoisonIcon:SetChecked(Hemlock.db.profile.options.alternativeWoundPoisonIcon)
	alternativeWoundPoisonIcon:SetPoint("TOPLEFT", chatMessages, "BOTTOMLEFT", 0, -8)

	alternativeCripplingPoisonIcon = newCheckbox(
		"AlternativeCripplingPoisonIcon",
		Hemlock:L("option_alternativeCripplingPoisonIcon"),
		Hemlock:L("option_alternativeCripplingPoisonIcon_desc"),
		function(self, value) Hemlock.db.profile.options.alternativeCripplingPoisonIcon = value; Hemlock:InitFrames() end)
	alternativeCripplingPoisonIcon:SetChecked(Hemlock.db.profile.options.alternativeCripplingPoisonIcon)
	alternativeCripplingPoisonIcon:SetPoint("TOPLEFT", alternativeWoundPoisonIcon, "BOTTOMLEFT", 0, -8)

	buyConfirmation = newCheckbox(
		"BuyConfirmation",
		Hemlock:L("option_buyConfirmation"),
		Hemlock:L("option_buyConfirmation_desc"),
		function(self, value) Hemlock.db.profile.options.buyConfirmation = value; Hemlock:InitFrames() end)
	buyConfirmation:SetChecked(Hemlock.db.profile.options.buyConfirmation)
	buyConfirmation:SetPoint("TOPLEFT", alternativeCripplingPoisonIcon, "BOTTOMLEFT", 0, -8)

	ignoreLowerRankPoisons = newCheckbox(
		"IgnoreLowerRankPoisons",
		Hemlock:L("option_ignoreLowerRankPoisons"),
		Hemlock:L("option_ignoreLowerRankPoisons_desc"),
		function(self, value) Hemlock.db.profile.options.ignoreLowerRankPoisons = value; Hemlock:InitFrames() end)
	ignoreLowerRankPoisons:SetChecked(Hemlock.db.profile.options.ignoreLowerRankPoisons)
	ignoreLowerRankPoisons:SetPoint("TOPLEFT", buyConfirmation, "BOTTOMLEFT", 0, -8)

	-- The vendor run is one three-state setting ("off" / "buy" / "make") shown as two
	-- checkboxes, so the nonsense combination - make without buy - cannot be ticked.
	-- Blizzard's dropdown templates are unreliable on this client; two checkboxes are not.
	vendorRunBuy = newCheckbox(
		"VendorRunBuy",
		Hemlock:L("option_vendorRunBuy"),
		Hemlock:L("option_vendorRunBuy_desc"),
		function(self, value)
			if value then
				if (Hemlock.db.profile.options.vendorRun or "off") == "off" then
					Hemlock.db.profile.options.vendorRun = "buy"
				end
			else
				Hemlock.db.profile.options.vendorRun = "off"
			end
			if HemlockCheckBoxVendorRunMake then
				HemlockCheckBoxVendorRunMake:SetChecked(Hemlock.db.profile.options.vendorRun == "make")
			end
		end)
	vendorRunBuy:SetChecked((Hemlock.db.profile.options.vendorRun or "off") ~= "off")
	vendorRunBuy:SetPoint("TOPLEFT", ignoreLowerRankPoisons, "BOTTOMLEFT", 0, -8)

	vendorRunMake = newCheckbox(
		"VendorRunMake",
		Hemlock:L("option_vendorRunMake"),
		Hemlock:L("option_vendorRunMake_desc"),
		function(self, value)
			-- Making implies buying, so ticking this turns both on.
			Hemlock.db.profile.options.vendorRun = value and "make" or "buy"
			if HemlockCheckBoxVendorRunBuy then
				HemlockCheckBoxVendorRunBuy:SetChecked(true)
			end
		end)
	vendorRunMake:SetChecked((Hemlock.db.profile.options.vendorRun or "off") == "make")
	vendorRunMake:SetPoint("TOPLEFT", vendorRunBuy, "BOTTOMLEFT", 16, -8)

	local reset = CreateFrame("Button", "HemlockResetButton", frame, "UIPanelButtonTemplate")
	reset:SetText(Hemlock:L("option_reset_button"))
	reset:SetWidth(177)
	reset:SetHeight(24)
	reset:SetPoint("TOPLEFT", vendorRunMake, "BOTTOMLEFT", 1, -15)
	reset:SetScript("OnClick", function()
		Hemlock:Reset();
		PlaySound(856);
	end)
	reset.tooltipText = Hemlock:L("option_reset_tooltip_title")
	reset.newbieText = Hemlock:L("option_reset_tooltip_desc")

	frame:SetScript("OnShow", nil)
end)