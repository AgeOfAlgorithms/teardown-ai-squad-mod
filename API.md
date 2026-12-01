# AI Squad: API for other mods

The soldiers read and write ordinary **registry keys on the host**, in `server.*` callbacks. You include nothing. If
the squad isn't running, nothing reads your keys. To check: `squad.present` (true once the soldiers exist) and
`squad.version` (1).

The squad shares the keys of the **AI Villagers** mod wherever they mean the same thing, so a mod that already works
with villagers works with soldiers without a change.

## Your creature and the soldiers

Describe your creature exactly as for the villagers (AI Villagers' API.md, "Quick start"):

```lua
SetString("villagers.kind.wolf.name", "a grey wolf")
SetString("villagers.kind.wolf.note", "a big hungry wolf from the hills; it goes for sheep and children")
SetFloat("villagers.kind.wolf.danger", 0.6)
-- each wolf: a body tagged vlkind=wolf, or villagers.thing.<id>.kind / .x .y .z (or .body), .doing, .hidden, .gone
```

What the soldiers make of it is the squad's **stance**, one for the whole squad:

| stance | what they do |
|---|---|
| `hostile` | fire on sight (unless told to hold fire) |
| `watch` | keep an eye on it; fire only once it has hurt or taken someone |
| `friendly` | leave it alone |

The stance starts from your `danger` (0.5 or more: hostile; under 0.2, or a reputation `like` / `love` / `revere`:
friendly; else watch). The first soldier to see a new kind reads your note and decides for the squad; a kind that hurts
or grabs anyone becomes hostile whatever was decided. Read it back: `squad.stance.<kind>`.

### Hunting soldiers

Soldiers are prey like villagers, under the same keys. Their ids start with `sq_` and they are on `villagers.list`:

```lua
for id in string.gmatch(GetString("villagers.list"), "[^,]+") do
	local b = "villagers.v." .. id .. "."          -- .name .x .y .z .hp .alive .asleep .downed .noise .carried .shape
	-- GetBool(b .. "soldier") is true for a soldier
end
```

Hurt them through `villagers.hurt.<n % 16>.*` (`.target` = the id, `.amount` of 100, `.by`, `.x .y .z`, `.knock`),
hold them with `villagers.carry.<id>.x / .y / .z / .by`, slow them with `villagers.slow.<id>.factor / .until`. A
soldier's hitbox is an invisible shape on collision layer 64 (`villagers.v.<id>.shape`). A firing soldier's `.noise`
is 1.

### Taking the soldiers' fire

The soldiers' rounds are their own ray test, not engine bullets. To let them hit your creature, do one of:

1. **Read `squad.shot.*`** (a ring of 16; fields first, `squad.shot.last` last):

```lua
local seen = GetInt("squad.shot.last")
function server.tick()
	local last = GetInt("squad.shot.last")
	while seen < last do
		seen = seen + 1
		local b = "squad.shot." .. (seen % 16) .. "."
		-- .thing (your villagers.thing id, or "b<handle>" for a tagged body), .kind, .body, .amount (a rifle round 5,
		-- a marksman's 12, a pistol's 3, a shotgun pellet 3.2: sized for creatures with 120-160 health),
		-- .x .y .z (where it hit), .fx .fy .fz (where it came from), .by (soldier id), .name, .weapon
		-- .handled is true when the squad already put the damage into the creature's own queue: skip those
		if GetString(b .. "kind") == "wolf" and not GetBool(b .. "handled") then hurtMyWolf(GetInt(b .. "body"), GetFloat(b .. "amount")) end
	end
end
```

2. Do nothing: the same hits also arrive on `villagers.strike.*`, the ring villagers' punches use.

Without hit points of your own a round counts when it passes within 0.75 m of the thing's position. Rockets are the
engine's own: you get its `explosion` event as from a player's launcher.

## The squad (out, twice a second)

| key | meaning |
|---|---|
| `squad.present`, `squad.version` | true, 1 |
| `squad.list` | `"jack,anna,..."`: the soldiers' ids, in order of command |
| `squad.leader` | the id of the one who commands now ("" when nobody is on their feet) |
| `squad.s.<id>.name / .rank / .role` | "Jack", "Staff Sergeant", "squad leader" |
| `squad.s.<id>.x / .y / .z / .hp / .alive / .downed` | where and how they are |
| `squad.s.<id>.fighting / .target / .firemode / .doing` | in a fight, at what, `free` / `return` / `hold`, in words |
| `squad.s.<id>.bus` | their id on the shared bus (`sq_<id>`) |
| `squad.stance.<kind>` | the squad's stance on your kind |

## Telling a soldier something: `squad.tell.<id>` (or `squad.tell.all`)

`SetString("squad.tell.jack", "Headquarters on the radio: a convoy needs escort at the bridge at dawn.")` reaches that
soldier as something they were told: an event, a memory, and a fresh decision. Cleared once read. `all`: everyone
(the one in command reacts first). News for anyone who can sense it goes through `villagers.news.*` as for villagers.

## Talking

The soldiers are Proximity Comms agents named `sq_<id>`; what they say is in its `proxchat.said.*` ring like any
agent's line.
