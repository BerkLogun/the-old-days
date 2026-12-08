class_name AudioBuses
## Names of the audio buses (layout: game/audio/bus_layout.tres). Every sound
## plays on one of these, so the player can balance them later and voice chat
## can be ducked or muted without touching the code that plays it.
##
## Rule: sounds are started by presentation code (item models, the animator's
## footsteps, world props), never by rules code such as ItemHolder or
## InteractionService. Remote players hear the same sounds because their
## presentation runs from the same replicated state.

## Everything ends here; the volume setting acts on it.
const MASTER := &"Master"
## Positional sounds of the world: footsteps, lighter, cans, doors, engines.
const WORLD := &"World"
## Players' voices (future proximity voice chat).
const VOICE := &"Voice"
## Radios and other music sources in the world.
const MUSIC := &"Music"
## Background loops: street noise, wind, birds.
const AMBIENCE := &"Ambience"
## Menu clicks and HUD sounds (not positional).
const UI := &"UI"

## Every bus below Master, in layout order.
const ALL: Array[StringName] = [WORLD, VOICE, MUSIC, AMBIENCE, UI]
