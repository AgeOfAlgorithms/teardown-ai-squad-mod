# ⚠ This mod only works with Koetama ⚠

![AI Squad (Alpha)](preview.jpg)

On the Steam Workshop: [AI Squad (Alpha)](https://steamcommunity.com/sharedfiles/filedetails/?id=3849008457)

**The soldiers are AI characters: the host needs the free [Koetama](https://github.com/AgeOfAlgorithms/koetama) app running, with a language model set up (your own API key - DeepSeek, OpenAI, Anthropic, Gemini... - or a local model) and allowed for Teardown, plus the [Proximity Comms](https://steamcommunity.com/sharedfiles/filedetails/?id=3812301496) mod.** Without Koetama the soldiers just stand still with "Koetama not detected" over their heads.

# AI Squad (Alpha)

A squad of AI soldiers deploys on any map. They patrol by day, camp at night with one of them on watch, joke and grumble among themselves, and fight what hunts people. Talk to them out loud or in the chat: they answer as themselves, take your orders (or refuse them, if you set it so), and pass orders down their own chain of command.

## Eight soldiers, one chain of command
Four are posted by default: **SSgt Jack** the squad leader, **Sgt Anna** his second, **Spc Sam** the medic and **Pvt Danny** the rookie. Four more can join from the mod's options: **Cpl Bruno** the breacher with his shotgun, **Spc Kate** the marksman, **Spc Oscar** the grenadier with a rocket launcher, and **Pfc Nina** the radio operator. Each has a character of their own: nerve, temper, humour, how well they shoot and how much they talk. When the leader falls, the next in rank takes command.

## What they do
- **Follow and give orders**: follow me, hold position, move there, guard, patrol, rest, regroup, engage, hold fire, return fire only, fire at will, fall back, bandage someone. A soldier can order those below them in rank; the order is carried out at once.
- **Formations**: the leader calls a column, a line, a wedge or spread out, and the squad keeps its places as the leader moves.
- **Fight**: they judge every creature they meet for themselves, call contacts, aim up and down as well as around, fire in bursts, reload, keep their weapon's distance, hold fire when a friend is in the line, and fall back when badly hurt. The marksman fires single aimed rounds; the grenadier keeps rockets for big targets at a safe distance.
- **Protect civilians**: with [AI Villagers](https://steamcommunity.com/sharedfiles/filedetails/?id=3840579200) on the map, the squad knows the villagers as civilians, watches over them and comes when one goes down. Players and villagers who attack people get treated as threats.
- **Rescue**: soldiers bleed and collapse. The medic goes to a squadmate or a civilian who is down and bandages them back up; any soldier can do it.
- **Die, and come back**: a dead soldier falls where he stood and drops his weapons. With the Inventory, a player can strip the body ("Strip" when you stand over it) and take the gear. The host has a respawn list in the pause menu, one button per soldier, which puts that soldier right in front of the host: a dead one comes back remembering that they thought they had died, and that a doctor saved them; a living one is simply brought there.
- **Live**: duty by day, the camp at night, banter, complaints about the food, memories of what you said and did.
- **See, hear and smell** only what they really can, like the villagers.

## Works with
- **[Proximity Comms](https://steamcommunity.com/sharedfiles/filedetails/?id=3812301496)** (required): their voices, speech bubbles and babble.
- **[McPuppet Tactical Gear Pack](https://steamcommunity.com/sharedfiles/filedetails/?id=3843881225)** with the **[McPuppet Inventory System](https://steamcommunity.com/sharedfiles/filedetails/?id=3840357667)**: their uniforms - helmets, woodland shirts, plate carriers by role, boots, the radio pack - with the armour that gear gives. Without the pack they wear plain clothes. A soldier who dies drops their weapon as an Inventory item.
- **Creature mods**: the squad fights [Abyssipede](https://steamcommunity.com/sharedfiles/filedetails/?id=3833158470), [Dreadweaver](https://steamcommunity.com/sharedfiles/filedetails/?id=3837295009) and [Giant Centipedes](https://steamcommunity.com/sharedfiles/filedetails/?id=3838368186), and those creatures hunt the soldiers back.
- **[AI Villagers](https://steamcommunity.com/sharedfiles/filedetails/?id=3840579200)**: civilians to protect, bandage and talk to.
- **[Day & Night & Weather Cycle](https://steamcommunity.com/sharedfiles/filedetails/?id=3838065082)**: their clock, for duty hours and the night watch.
- **Modders**: an API lets any mod read where the soldiers are, tell them things, make its creatures targets and take their shots. See [API.md](API.md).

## Options
- **The squad**: switch each of the eight on or off (four by default).
- **Who commands**: players are officers the soldiers obey, or civilians under the squad's protection.
- **Squad life**: Quiet (the AI only when spoken to, and in a fight) to Rowdy.
- **Conversation length**: how long soldiers talk among themselves.
- **Firepower**: how much their weapons hurt creatures.
- **Combat calls**: short scripted shouts in a fight ("Contact!", "Reloading!") that cost no AI tokens.

## Before you play: the AI costs tokens
The soldiers think and talk with the language model the **host** chose in Koetama, all the time, even when nobody is near - and the host pays for it. Shooting, reloading and keeping distance are reflexes and cost nothing; deciding, ordering and talking use the AI. Fewer soldiers, a quieter squad life and shorter conversations last much longer; Koetama's monthly limit protects you. When it runs out, the soldiers freeze with "Koetama's AI budget ran out" over their heads. What players say near the soldiers is sent to that AI service.

## Alpha
This is an early version: soldiers can get stuck on unusual maps, say odd things, or misjudge a situation. Bug reports and ideas are very welcome on Discord.

## Community

Join the [Discord community](https://discord.gg/gNpRewdkxf) to post bug reports and suggestions.

## Install

Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3849008457), or clone this repository into
`Documents/Teardown/mods/squad`. Enable it under **Global mods** (in multiplayer the host does).

## Credits

Made by AgeOfAlgorithms and Claude (Anthropic). MIT licence.
