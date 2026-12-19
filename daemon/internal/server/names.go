package server

import "math/rand/v2"

var nameAdjectives = []string{
	"amber", "ancient", "autumn", "bold", "brave", "bright", "calm", "clever", "cool", "cosmic",
	"crimson", "crisp", "dapper", "daring", "dusty", "eager", "electric", "fancy", "fearless", "fluffy",
	"frosty", "gentle", "gilded", "glossy", "golden", "graceful", "happy", "hidden", "humble", "icy",
	"jolly", "keen", "lively", "lucky", "lunar", "mellow", "misty", "modest", "nimble", "noble",
	"orbital", "patient", "polished", "proud", "quiet", "rapid", "restless", "rustic", "serene", "shiny",
	"silent", "silver", "sleek", "snowy", "solar", "steady", "stormy", "sunny", "swift", "tidy",
	"tranquil", "velvet", "vivid", "wandering", "wild", "witty", "wooden", "zesty",
}

var nameNouns = []string{
	"aurora", "badger", "bay", "beacon", "birch", "brook", "canyon", "cedar", "comet", "coral",
	"cove", "creek", "delta", "dune", "ember", "falcon", "fern", "fjord", "forest", "fox",
	"glacier", "grove", "harbor", "hawk", "heron", "island", "lagoon", "lantern", "lark", "meadow",
	"mesa", "meteor", "moss", "nebula", "oak", "orchid", "otter", "owl", "pebble", "pine",
	"prairie", "quartz", "raven", "reef", "ridge", "river", "savanna", "sequoia", "shore", "sparrow",
	"spruce", "summit", "thicket", "tide", "tundra", "valley", "willow", "wolf", "wren", "zephyr",
}

// RandomSessionName returns an adjective-noun pair such as "polished-savanna".
func RandomSessionName() string {
	return nameAdjectives[rand.IntN(len(nameAdjectives))] + "-" + nameNouns[rand.IntN(len(nameNouns))]
}
