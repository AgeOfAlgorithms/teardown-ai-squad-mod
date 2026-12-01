-- AI Squad: options (Mod Manager). The host's choice counts: their AI budget pays for the soldiers.

local PACES = {"Quiet", "Calm", "Lively", "Rowdy"}
local WHAT = {
	"Routine only; the AI answers when someone talks to a soldier, and in a fight. Cheapest.",
	"Soldiers decide for themselves and chat now and then.",
	"Soldiers decide for themselves, joke and grumble among themselves. (default)",
	"A talkative squad. Uses the most AI tokens.",
}
local LENGTHS = {"Short", "Normal", "Long", "Very long"}
local LWHAT = {
	"Soldiers talking to each other: a quick exchange, 2-3 lines.",
	"Soldiers talking to each other: 2-6 lines, by how talkative they are. (default)",
	"Soldiers talking to each other: 4-12 lines.",
	"Soldiers talking to each other: 6-18 lines. Uses the most AI tokens.",
}
local POWER = {"Low", "Normal", "High"}
local PWHAT = {
	"Their weapons hurt creatures less: fights last, the squad needs you.",
	"A full squad firing together brings a big creature down in about ten seconds. (default)",
	"Their weapons hurt creatures more: the squad handles most things alone.",
}
-- savegame.mod.sol.<id> = "on" / "off" (main.lua SqPicked); unset: the default four (sq_config.lua defaultVillagers,
-- marked true here). The ids, names and jobs are sq_people.lua's, in order of command: keep this list in step.
local PEOPLE = {
	{"jack", "SSgt Jack", "squad leader", true}, {"anna", "Sgt Anna", "second in command", true},
	{"bruno", "Cpl Bruno", "breacher, shotgun"}, {"kate", "Spc Kate", "marksman"},
	{"sam", "Spc Sam", "medic", true}, {"oscar", "Spc Oscar", "grenadier, rockets"},
	{"nina", "Pfc Nina", "radio operator"}, {"danny", "Pvt Danny", "rifleman, the rookie", true},
}

local function picked(pp)
	local v = GetString("savegame.mod.sol." .. pp[1])
	if v == "on" then return true elseif v == "off" then return false end
	return pp[4] == true
end

local function row(names, key, default, width)
	local v = GetInt(key)
	if v < 1 or v > #names then v = default end
	width = width or 190
	for i, name in ipairs(names) do
		UiPush()
		UiTranslate((i - (#names + 1) / 2) * width, 0)
		if i == v then UiColor(0.75, 0.9, 1) else UiColor(0.55, 0.55, 0.55) end
		if UiTextButton(name, width - 20, 40) then SetInt(key, i) end
		UiPop()
	end
	return GetInt(key) >= 1 and GetInt(key) <= #names and GetInt(key) or default
end

-- two choices kept as words under a string key
local function pair(key, a, b, la, lb)
	local v = GetString(key) == b and b or a
	UiPush()
	UiTranslate(-150, 0)
	if v == a then UiColor(0.75, 0.9, 1) else UiColor(0.55, 0.55, 0.55) end
	if UiTextButton(la, 280, 40) then SetString(key, a) end
	UiTranslate(300, 0)
	if v == b then UiColor(0.75, 0.9, 1) else UiColor(0.55, 0.55, 0.55) end
	if UiTextButton(lb, 280, 40) then SetString(key, b) end
	UiPop()
	return GetString(key) == b and b or a
end

local function soldierGrid()
	local on = 0
	for i, pp in ipairs(PEOPLE) do
		local off = not picked(pp)
		if not off then on = on + 1 end
		local col, line = (i - 1) % 4, math.floor((i - 1) / 4)
		UiPush()
		UiTranslate((col - 1.5) * 250, line * 58)
		if off then UiColor(0.45, 0.45, 0.45) else UiColor(0.7, 1, 0.75) end
		UiFont("bold.ttf", 23)
		if UiTextButton(pp[2] .. (off and "  (off)" or ""), 235, 38) then SetString("savegame.mod.sol." .. pp[1], off and "on" or "off") end
		UiTranslate(0, 23)
		UiFont("regular.ttf", 16)
		UiColor(0.75, 0.75, 0.75, off and 0.5 or 1)
		UiText(pp[3])
		UiPop()
	end
	return on
end

local function head(text)
	UiFont("regular.ttf", 24)
	UiColor(1, 1, 1)
	UiText(text)
	UiTranslate(0, 40)
	UiFont("bold.ttf", 26)
end

local function note(text)
	UiTranslate(0, 40)
	UiFont("regular.ttf", 19)
	UiColor(0.85, 0.85, 0.85)
	UiText(text)
	UiTranslate(0, 42)
end

function draw()
	UiTranslate(UiCenter(), 46)
	UiAlign("center middle")
	UiFont("bold.ttf", 40)
	UiColor(1, 1, 1)
	UiText("AI Squad (Alpha)")
	UiTranslate(0, 52)
	head("The squad")
	local on = soldierGrid()
	UiTranslate(0, 2 * 58 - 12)
	note(on .. " of " .. #PEOPLE .. " posted (4 by default), listed in order of command. Each one uses AI tokens all the time. Applies when a map starts.")
	head("Who commands")
	local c = pair("savegame.mod.command", "players", "squad", "Players command", "The sergeant commands")
	note(c == "players" and "Players are officers attached to the squad: soldiers follow what you tell them. (default)"
		or "Players are civilians under the squad's protection: soldiers hear you out but take orders only from their own.")
	head("Squad life")
	local p = row(PACES, "savegame.mod.pace", 3)
	note(WHAT[p])
	head("Conversation length")
	local l = row(LENGTHS, "savegame.mod.talk", 2)
	note(LWHAT[l])
	head("Firepower")
	local f = row(POWER, "savegame.mod.firepower", 2)
	note(PWHAT[f])
	head("Combat calls")
	local b = pair("savegame.mod.barks", "on", "off", "On", "Off")
	note(b == "on" and "Short scripted shouts in a fight (\"Contact!\", \"Reloading!\") that cost no AI tokens. (default)"
		or "Soldiers only say what the AI writes.")
	UiFont("regular.ttf", 18)
	UiColor(0.8, 0.8, 0.8)
	UiText("The soldiers think and talk through Proximity Comms and the host's Koetama (its Large Language Models card).")
	UiTranslate(0, 24)
	UiText("Without Koetama, or when its monthly AI limit runs out, they stand still with the reason over their heads.")
	UiTranslate(0, 44)
	UiFont("bold.ttf", 26)
	UiColor(1, 1, 1)
	if UiTextButton("Close", 200, 42) then Menu() end
end
