-- stats: numeric panel values + expanded combat/defense/spell/rating stats.
-- Keeps SPEC section 5 fields exact (`primary`, `armor`, `attackPower`, `crit`,
-- `itemLevel`, `power`, `charPane`) and adds detailed combat stats inspired by
-- WoWState (MIT, Brian Sunter, https://github.com/briansunter/wow-state).
local ADDON, FD = ...

local STAT_KEYS = { "STR", "AGI", "STA", "INT", "SPI" }
local POWER_NAMES = { [0] = "MANA", [1] = "RAGE", [2] = "FOCUS", [3] = "ENERGY" }
local RESIST_SCHOOL_NAMES = {
	[2] = "fire", [3] = "nature", [4] = "frost", [5] = "shadow", [6] = "arcane",
}
local SPELL_SCHOOL_NAMES = {
	[2] = "holy", [3] = "fire", [4] = "nature", [5] = "frost", [6] = "shadow", [7] = "arcane",
}
local SECONDARY_POWERS = {
	{ "comboPoints", "ComboPoints", 4, { ROGUE = true, DRUID = true } },
	{ "runes", "Runes", 5, { DEATHKNIGHT = true } },
	{ "soulShards", "SoulShards", 7, { WARLOCK = true } },
	{ "holyPower", "HolyPower", 9, { PALADIN = true } },
	{ "chi", "Chi", 12, { MONK = true } },
	{ "arcaneCharges", "ArcaneCharges", 16, { MAGE = true } },
	{ "essence", "Essence", 19, { EVOKER = true } },
}
local COMBAT_RATING_CONSTANTS = {
	{ "weaponSkill", "CR_WEAPON_SKILL" },
	{ "defenseSkill", "CR_DEFENSE_SKILL" },
	{ "dodge", "CR_DODGE" },
	{ "parry", "CR_PARRY" },
	{ "block", "CR_BLOCK" },
	{ "hitMelee", "CR_HIT_MELEE" },
	{ "hitRanged", "CR_HIT_RANGED" },
	{ "hitSpell", "CR_HIT_SPELL" },
	{ "critMelee", "CR_CRIT_MELEE" },
	{ "critRanged", "CR_CRIT_RANGED" },
	{ "critSpell", "CR_CRIT_SPELL" },
	{ "hasteMelee", "CR_HASTE_MELEE" },
	{ "hasteRanged", "CR_HASTE_RANGED" },
	{ "hasteSpell", "CR_HASTE_SPELL" },
	{ "expertise", "CR_EXPERTISE" },
	{ "armorPenetration", "CR_ARMOR_PENETRATION" },
	{ "mastery", "CR_MASTERY" },
	{ "versatilityDamageDone", "CR_VERSATILITY_DAMAGE_DONE" },
	{ "versatilityDamageTaken", "CR_VERSATILITY_DAMAGE_TAKEN" },
	{ "speed", "CR_SPEED" },
	{ "lifesteal", "CR_LIFESTEAL" },
	{ "avoidance", "CR_AVOIDANCE" },
	{ "resilienceCritTaken", "CR_RESILIENCE_CRIT_TAKEN" },
	{ "resiliencePlayerDamageTaken", "CR_RESILIENCE_PLAYER_DAMAGE_TAKEN" },
}

local function FirstNumber(...)
	for i = 1, select("#", ...) do
		local n = FD.Num(select(i, ...))
		if n then return n end
	end
	return nil
end

local function CollectSecondaryPowers(primaryType, classFile)
	local enumPower = type(Enum) == "table" and type(Enum.PowerType) == "table" and Enum.PowerType or nil
	local out = {}
	for i = 1, #SECONDARY_POWERS do
		local def = SECONDARY_POWERS[i]
		local key, enumKey, fallbackID, classes = def[1], def[2], def[3], def[4]
		if not classes or not classFile or classes[classFile] then
			local pid = (enumPower and FD.Num(enumPower[enumKey])) or fallbackID
			local pMax = FD.Num(FD.Try(UnitPowerMax, "player", pid))
			if pMax and pMax > 0 and pid ~= primaryType then
				out[key] = {
					current = FD.Num(FD.Try(UnitPower, "player", pid)),
					max = pMax,
					powerType = pid,
				}
			end
		end
	end
	if next(out) then return out end
	return nil
end

local function CollectCombatRatings()
	if type(GetCombatRating) ~= "function" and type(GetCombatRatingBonus) ~= "function" then
		return nil
	end
	local ratings = {}
	for i = 1, #COMBAT_RATING_CONSTANTS do
		local entry = COMBAT_RATING_CONSTANTS[i]
		local id = FD.Num(_G[entry[2]])
		if id then
			local r = FD.Num(FD.Try(GetCombatRating, id))
			local b = FD.Num(FD.Try(GetCombatRatingBonus, id))
			if (r and r ~= 0) or (b and b ~= 0) then
				local row = {}
				FD.Put(row, "rating", r)
				FD.Put(row, "bonus", b)
				ratings[entry[1]] = row
			end
		end
	end
	if next(ratings) then return ratings end
	return nil
end

local function Stats()
	local out = {}

	-- SPEC section 5: plain `health`, `healthMax` numbers
	FD.Put(out, "health", FD.Num(FD.Call(UnitHealth, "player")))
	FD.Put(out, "healthMax", FD.Num(FD.Call(UnitHealthMax, "player")))

	-- power entries: {type, name, cur, max}. Check all primary power types (0..3)
	-- without breaking on empty intermediate types (e.g., Rogues have 0 Mana/Rage/Focus
	-- and 100 Energy at index 3). Always include the character's active primary type.
	local primaryPowerType = FD.Num(FD.Try(UnitPowerType, "player"))
	out.power = {}
	for i = 0, 3 do
		local cur = FD.Num(FD.Try(UnitPower, "player", i))
		local mx = FD.Num(FD.Try(UnitPowerMax, "player", i))
		local hasPower = (cur and cur > 0) or (mx and mx > 0)
		if hasPower or i == primaryPowerType then
			local pName = POWER_NAMES[i]
			if not pName then
				local _, token = FD.Try(UnitPowerType, "player", i)
				pName = FD.Str(token) or ("POWER" .. i)
			end
			out.power[#out.power + 1] = {
				type = pName,
				name = pName,
				cur = cur or 0,
				max = mx or 0,
			}
		end
	end

	local _, classFile = FD.Try(UnitClass, "player")
	local secPow = CollectSecondaryPowers(primaryPowerType, FD.Str(classFile))
	if secPow then out.secondaryPowers = secPow end

	-- primary attributes via UnitStat: (stat, effective, posBuff, negBuff) (item 16)
	local primary = {}
	local gotPrimary = false
	for i = 1, #STAT_KEYS do
		local stat, effective, posBuff, negBuff = FD.Call(UnitStat, "player", i)
		if stat == nil then stat, effective, posBuff, negBuff = FD.Try(UnitStat, i) end
		local n = FD.Num(stat)
		if n then
			gotPrimary = true
			local e = { base = n }
			local eff = FD.Num(effective)
			e.effective = eff or n
			FD.Put(e, "posBuff", FD.Num(posBuff))
			FD.Put(e, "negBuff", FD.Num(negBuff))
			primary[STAT_KEYS[i]] = e
		end
	end
	if gotPrimary then
		out.primary = primary
		FD.Mark("stats.primary", "UnitStat")
	end

	-- armor + breakdown (UnitArmor returns base, effective, _, posBuff, negBuff)
	local armorBase, armorEff, _, armorPos, armorNeg = FD.Call(UnitArmor, "player")
	local armor = FD.Num(armorEff) or FD.Num(armorBase)
	if armor then out.armor = armor end
	do
		local ap = {}
		FD.Put(ap, "base", FD.Num(armorBase))
		FD.Put(ap, "effective", armor)
		if FD.Num(armorNeg) ~= nil then
			FD.Put(ap, "posBuff", FD.Num(armorPos))
			FD.Put(ap, "negBuff", FD.Num(armorNeg))
		else
			FD.Put(ap, "bonus", FD.Num(armorPos))
		end
		if next(ap) then out.armorParts = ap end
	end

	-- elemental resistances (fire, nature, frost, shadow, arcane)
	do
		local res = {}
		for school = 2, 6 do
			local rBase, rTotal, rBonus, rMinus = FD.Try(UnitResistance, "player", school)
			rBase, rTotal = FD.Num(rBase), FD.Num(rTotal)
			local sName = RESIST_SCHOOL_NAMES[school]
			if sName and (rTotal or rBase) then
				local entry = {}
				FD.Put(entry, "base", rBase)
				FD.Put(entry, "total", rTotal)
				FD.Put(entry, "bonus", FD.Num(rBonus))
				FD.Put(entry, "minus", FD.Num(rMinus))
				res[sName] = entry
			end
		end
		if next(res) then out.resistances = res end
	end

	-- defense & avoidance
	do
		local defBase, defMod = FD.Try(UnitDefense, "player")
		defBase = FD.Num(defBase)
		if defBase then
			local mod = FD.Num(defMod)
			out.defense = { base = defBase, modifier = mod, total = defBase + (mod or 0) }
		end
	end
	FD.Put(out, "dodge", FD.Num(FD.Try(GetDodgeChance)))
	FD.Put(out, "parry", FD.Num(FD.Try(GetParryChance)))
	FD.Put(out, "block", FD.Num(FD.Try(GetBlockChance)))
	FD.Put(out, "blockValue", FD.Num(FD.Try(GetShieldBlock)))

	-- attack power (keep SPEC `attackPower` and scalar `rangedAttackPower` exact)
	local ap, apPos, apNeg = FD.Call(UnitAttackPower, "player")
	ap = FD.Num(ap)
	if ap then
		out.attackPower = { base = ap, posBuff = FD.Num(apPos), negBuff = FD.Num(apNeg) }
	end
	local rap, rapPos, rapNeg = FD.Call(UnitRangedAttackPower, "player")
	local rapNum = FirstNumber(rap, rapPos, rapNeg)
	if rapNum then out.rangedAttackPower = rapNum end
	if FD.Num(rap) then
		local rparts = { base = FD.Num(rap) }
		FD.Put(rparts, "posBuff", FD.Num(rapPos))
		FD.Put(rparts, "negBuff", FD.Num(rapNeg))
		out.rangedAttackPowerParts = rparts
	end

	-- weapon damage, speeds, expertise, ArP
	do
		local mhMin, mhMax, ohMin, ohMax, pos, neg, pct = FD.Try(UnitDamage, "player")
		local mhSpeed, ohSpeed = FD.Try(UnitAttackSpeed, "player")
		local md = {}
		FD.Put(md, "mainHandMin", FD.Num(mhMin))
		FD.Put(md, "mainHandMax", FD.Num(mhMax))
		FD.Put(md, "offHandMin", FD.Num(ohMin))
		FD.Put(md, "offHandMax", FD.Num(ohMax))
		FD.Put(md, "posBuff", FD.Num(pos))
		FD.Put(md, "negBuff", FD.Num(neg))
		FD.Put(md, "percent", FD.Num(pct))
		FD.Put(md, "mainHandSpeed", FD.Num(mhSpeed))
		FD.Put(md, "offHandSpeed", FD.Num(ohSpeed))
		if next(md) then out.meleeDamage = md end
	end
	do
		local rSpeed, rMin, rMax, rPos, rNeg, rPct = FD.Try(UnitRangedDamage, "player")
		rSpeed, rMin, rMax = FD.Num(rSpeed), FD.Num(rMin), FD.Num(rMax)
		if rSpeed or rMin or rMax then
			local rd = {}
			FD.Put(rd, "speed", rSpeed)
			FD.Put(rd, "min", rMin)
			FD.Put(rd, "max", rMax)
			FD.Put(rd, "posBuff", FD.Num(rPos))
			FD.Put(rd, "negBuff", FD.Num(rNeg))
			FD.Put(rd, "percent", FD.Num(rPct))
			out.rangedDamage = rd
		end
	end
	do
		local mhExp, ohExp, rExp = FD.Try(GetExpertise)
		mhExp = FD.Num(mhExp)
		if mhExp then
			local exp = { mainHand = mhExp }
			FD.Put(exp, "offHand", FD.Num(ohExp))
			FD.Put(exp, "ranged", FD.Num(rExp))
			out.expertise = exp
		end
	end
	FD.Put(out, "armorPenetration", FD.Num(FD.Try(GetArmorPenetration)))

	-- SPEC: crit = {melee, ranged, spell} + per-school spell crit
	local crit = {}
	local m = FD.Num(FD.Call(GetCritChance))
	if m then crit.melee = m end
	local r = FD.Num(FD.Call(GetRangedCritChance))
	if r then crit.ranged = r end
	local s = FD.Num(FD.Try(GetSpellCritChance))
	if s then crit.spell = s end
	do
		local bySchool = {}
		local firstSchoolCrit = nil
		for school = 2, 7 do
			local v = FD.Num(FD.Try(GetSpellCritChance, school))
			local sName = SPELL_SCHOOL_NAMES[school]
			if v and sName then
				bySchool[sName] = v
				if firstSchoolCrit == nil then firstSchoolCrit = v end
			end
		end
		if next(bySchool) then out.spellCritBySchool = bySchool end
		if not crit.spell and firstSchoolCrit then crit.spell = firstSchoolCrit end
	end
	if next(crit) then out.crit = crit end

	-- spell power, healing, penetration, mana regen
	do
		local sp = {}
		for school = 2, 7 do
			local v = FD.Num(FD.Try(GetSpellBonusDamage, school))
			local sName = SPELL_SCHOOL_NAMES[school]
			if v and sName then sp[sName] = v end
		end
		if next(sp) then out.spellBonusDamage = sp end
	end
	FD.Put(out, "spellBonusHealing", FD.Num(FD.Try(GetSpellBonusHealing)))
	FD.Put(out, "spellPenetration", FD.Num(FD.Try(GetSpellPenetration)))
	do
		local baseRegen, castRegen = FD.Try(GetManaRegen)
		FD.Put(out, "manaRegenBase", FD.Num(baseRegen))
		FD.Put(out, "manaRegenCasting", FD.Num(castRegen))
	end

	-- hit, haste, mastery, versatility, tertiaries, combat ratings
	FD.Put(out, "hitModifier", FD.Num(FD.Try(GetHitModifier)))
	FD.Put(out, "spellHitModifier", FD.Num(FD.Try(GetSpellHitModifier)))
	local haste = FD.Num(FD.Call(GetHaste))
	if haste then out.hastePct = haste end
	FD.Put(out, "meleeHaste", FD.Num(FD.Try(GetMeleeHaste)))
	FD.Put(out, "spellHaste", FD.Num(FD.Try(GetSpellHaste)))
	FD.Put(out, "rangedHaste", FD.Num(FD.Try(GetRangedHaste)))

	do
		local mEff, mCoeff = FD.Try(GetMasteryEffect)
		FD.Put(out, "mastery", FD.Num(mEff) or FD.Num(FD.Try(GetMastery)))
		FD.Put(out, "masteryBonus", FD.Num(mCoeff))
	end
	local ratings = CollectCombatRatings()
	if ratings then out.combatRatings = ratings end

	do
		local crDmg = FD.Num(_G.CR_VERSATILITY_DAMAGE_DONE)
		local crTaken = FD.Num(_G.CR_VERSATILITY_DAMAGE_TAKEN)
		if crDmg then
			local dmgRow = ratings and ratings.versatilityDamageDone
			local takenRow = ratings and ratings.versatilityDamageTaken
			local dmgBonus = (dmgRow and dmgRow.bonus) or FD.Num(FD.Try(GetCombatRatingBonus, crDmg))
			local dmgExtra = FD.Num(FD.Try(GetVersatilityBonus, crDmg))
			local takenBonus = (takenRow and takenRow.bonus) or (crTaken and FD.Num(FD.Try(GetCombatRatingBonus, crTaken)))
			local takenExtra = crTaken and FD.Num(FD.Try(GetVersatilityBonus, crTaken))
			local rating = (dmgRow and dmgRow.rating) or FD.Num(FD.Try(GetCombatRating, crDmg))
			local vers = {}
			if dmgBonus or dmgExtra then vers.damageDone = (dmgBonus or 0) + (dmgExtra or 0) end
			if takenBonus or takenExtra then vers.damageTaken = (takenBonus or 0) + (takenExtra or 0) end
			if rating then vers.rating = rating end
			if next(vers) then out.versatility = vers end
		end
	end
	FD.Put(out, "leech", FD.Num(FD.Try(GetLifesteal)))
	FD.Put(out, "avoidance", FD.Num(FD.Try(GetAvoidance)))
	FD.Put(out, "speed", FD.Num(FD.Try(GetSpeed)))

	if ratings and ratings.hasteMelee and ratings.hasteMelee.rating ~= nil then
		out.hasteRating = ratings.hasteMelee.rating
	elseif type(CR_HASTE_MELEE) == "number" then
		FD.Put(out, "hasteRating", FD.Num(FD.Try(GetCombatRating, CR_HASTE_MELEE)))
	end
	if ratings and ratings.critMelee and ratings.critMelee.rating ~= nil then
		out.critRating = ratings.critMelee.rating
	elseif type(CR_CRIT_MELEE) == "number" then
		FD.Put(out, "critRating", FD.Num(FD.Try(GetCombatRating, CR_CRIT_MELEE)))
	end

	-- movement speed
	do
		local curSpd, runSpd, flightSpd, swimSpd = FD.Try(GetUnitSpeed, "player")
		local spd = {}
		FD.Put(spd, "current", FD.Num(curSpd))
		FD.Put(spd, "run", FD.Num(runSpd))
		FD.Put(spd, "flight", FD.Num(flightSpd))
		FD.Put(spd, "swim", FD.Num(swimSpd))
		if next(spd) then out.movementSpeed = spd end
	end

	-- equipped item level is the SECOND return of GetAverageItemLevel
	local ilvlOverall, ilvlEquipped, ilvlPvp = FD.Call(GetAverageItemLevel)
	local ilvl = FD.Num(ilvlEquipped)
	if ilvl then out.itemLevel = ilvl end
	do
		local det = {}
		FD.Put(det, "overall", FD.Num(ilvlOverall))
		FD.Put(det, "equipped", ilvl)
		FD.Put(det, "pvp", FD.Num(ilvlPvp))
		if next(det) then out.itemLevelDetails = det end
	end

	-- optional character-pane extras, guarded
	local nFrames = FD.Num(FD.Call(GetNumStatFrames))
	if nFrames and nFrames > 0 then
		local pane = {}
		for i = 1, nFrames do
			local label, value = FD.Call(GetStat, i)
			if label and value ~= nil then
				pane[#pane + 1] = { label = tostring(label), value = FD.Num(value) }
			end
		end
		if #pane > 0 then out.charPane = pane end
	end

	FD.Mark("stats", "Unit*/Get*Chance + extended combat stats")
	return out
end

FD.RegisterCollector("stats", Stats, { order = 20 })
