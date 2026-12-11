-- pet: active Hunter/Warlock/class pet snapshot (name, family, level, vitals,
-- XP, classic happiness/loyalty, attack power, armor). Inspired by WoWState
-- (MIT, Brian Sunter, https://github.com/briansunter/wow-state).
local ADDON, FD = ...

local function Pet()
	if not FD.Try(UnitExists, "pet") then
		FD.Mark("pet", "UnitExists(pet)=false")
		return { active = false }
	end

	local out = { active = true }
	FD.Put(out, "name", FD.Str(FD.Try(UnitName, "pet")))
	FD.Put(out, "family", FD.Str(FD.Try(UnitCreatureFamily, "pet")))
	FD.Put(out, "creatureType", FD.Str(FD.Try(UnitCreatureType, "pet")))
	FD.Put(out, "level", FD.Num(FD.Try(UnitLevel, "pet")))
	FD.Put(out, "health", FD.Num(FD.Try(UnitHealth, "pet")))
	FD.Put(out, "healthMax", FD.Num(FD.Try(UnitHealthMax, "pet")))
	FD.Put(out, "power", FD.Num(FD.Try(UnitPower, "pet")))
	FD.Put(out, "powerMax", FD.Num(FD.Try(UnitPowerMax, "pet")))

	local curXP, nextXP = FD.Try(GetPetExperience)
	FD.Put(out, "xp", FD.Num(curXP))
	FD.Put(out, "xpMax", FD.Num(nextXP))
	local hap, dmgPct, loyaltyRate = FD.Try(GetPetHappiness)
	FD.Put(out, "happiness", FD.Num(hap))
	FD.Put(out, "damagePct", FD.Num(dmgPct))
	FD.Put(out, "loyaltyRate", FD.Num(loyaltyRate))
	FD.Put(out, "loyalty", FD.Str(FD.Try(GetPetLoyalty)))

	local base, pos, neg = FD.Try(UnitAttackPower, "pet")
	base = FD.Num(base)
	if base then
		pos = FD.Num(pos) or 0
		neg = FD.Num(neg) or 0
		out.attackPower = {
			base = base,
			posBuff = pos,
			negBuff = neg,
			total = base + pos + neg,
		}
	end
	local armorBase, armorEff = FD.Try(UnitArmor, "pet")
	FD.Put(out, "armor", FD.Num(armorEff) or FD.Num(armorBase))

	FD.Mark("pet", "Unit*(pet) + GetPet*")
	return out
end

FD.RegisterCollector("pet", Pet, { order = 21 })
