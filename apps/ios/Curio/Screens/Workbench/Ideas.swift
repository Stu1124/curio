import Foundation

/// A ready idea for the Workbench deck: a one-sentence prompt plus a cover so the deck looks
/// like the collection it feeds.
struct Idea: Identifiable, Hashable {
    enum Group: String, CaseIterable, Identifiable {
        case arcade = "Arcade", puzzle = "Puzzle", toys = "Toys", tools = "Tools"
        var id: String { rawValue }
    }

    let group: Group
    /// Short name shown on the card's mini cover.
    let name: String
    let prompt: String
    let cover: CoverSpec

    var id: String { prompt }
}

enum Ideas {
    private static func c(_ palette: [String], _ pattern: String, _ seed: Int64) -> CoverSpec {
        CoverSpec(palette: palette, pattern: pattern, seed: CoverSeed(integerLiteral: seed))
    }

    static let all: [Idea] = [
        // Arcade
        Idea(group: .arcade, name: "Keeper",
             prompt: "A lighthouse keeper game: drag the beam across a night sea to guide boats past the rocks into harbor before they crash.",
             cover: c(["#13293d", "#f4ead5", "#ff6b35"], "rings", 4101)),
        Idea(group: .arcade, name: "Downhill",
             prompt: "One-thumb snowboarding: hold to crouch and pick up speed, let go to jump the gaps, and land flat or wipe out.",
             cover: c(["#e9eef2", "#1d3557", "#e63946"], "stripes", 4117)),
        Idea(group: .arcade, name: "Orange Toss",
             prompt: "Keep falling oranges in the air with a paddle that tilts toward your thumb; every orange you keep up raises the multiplier.",
             cover: c(["#fff1d6", "#f77f00", "#2a9d8f"], "dots", 4133)),
        Idea(group: .arcade, name: "Night Shift",
             prompt: "A paper plane glides through an office at night: tap to lift, dodge desk lamps and ceiling fans, and collect sticky notes.",
             cover: c(["#1b1f3b", "#f2e9e4", "#ffb703"], "arcs", 4149)),
        Idea(group: .arcade, name: "High Tide",
             prompt: "Defend a sandcastle from the tide: swipe to pile up sand walls before each wave rolls in, while the water keeps rising.",
             cover: c(["#f1e3c6", "#2f7f8f", "#e76f51"], "waves", 4165)),
        Idea(group: .arcade, name: "Pollen",
             prompt: "A bumblebee gathers pollen from flowers that open and close in rhythm; drag to fly, and stay clear of the spider webs.",
             cover: c(["#f6e7c1", "#2b2d42", "#e9a400"], "dots", 4181)),
        Idea(group: .arcade, name: "Soft Landing",
             prompt: "A lunar lander with two buttons for the left and right engines: set down gently on narrow pads before the fuel runs out.",
             cover: c(["#0f0f14", "#e8e3d9", "#ff4d1c"], "orbits", 4197)),
        Idea(group: .arcade, name: "Root Cellar",
             prompt: "Whack-a-mole in a vegetable garden, except the carrots must be left alone and the moles get sneakier every round.",
             cover: c(["#e8eee9", "#3a5a40", "#d4a373"], "blocks", 4213)),

        // Puzzle
        Idea(group: .puzzle, name: "Junction",
             prompt: "Route colored trains along crossing tracks so each one reaches the station of its own color; the order you send them matters.",
             cover: c(["#f4efe3", "#264653", "#e76f51"], "grid", 4301)),
        Idea(group: .puzzle, name: "Cold to Warm",
             prompt: "A daily word ladder: change one letter at a time to get from COLD to WARM in as few steps as you can.",
             cover: c(["#dfe7ec", "#14213d", "#fca311"], "bands", 4317)),
        Idea(group: .puzzle, name: "Three Glasses",
             prompt: "Pour water between three glasses of different sizes to measure exactly the amount each recipe card asks for.",
             cover: c(["#eaf4f4", "#3d5a80", "#ee6c4d"], "blocks", 4333)),
        Idea(group: .puzzle, name: "Ring Road",
             prompt: "Rotate road tiles until every car in a small town can drive home; levels grow from 3×3 to 6×6.",
             cover: c(["#f2e8cf", "#386641", "#bc4749"], "grid", 4349)),
        Idea(group: .puzzle, name: "Pixel Zoo",
             prompt: "Nonograms that reveal tiny pixel animals, with a pencil, an eraser, and a hint that fills in one row.",
             cover: c(["#fdf6ec", "#2d3142", "#ef8354"], "grid", 4365)),
        Idea(group: .puzzle, name: "Greenhouse",
             prompt: "Push flower pots onto the sunny squares of a greenhouse without trapping any of them in a corner.",
             cover: c(["#e9f5db", "#31572c", "#f4a259"], "blocks", 4381)),
        Idea(group: .puzzle, name: "Lamplight",
             prompt: "Light every lamp on the board: tapping one flips it and its neighbours. Hand-made levels from easy to devious.",
             cover: c(["#1c1c28", "#f9e0a8", "#ff7b54"], "dots", 4397)),
        Idea(group: .puzzle, name: "Birdsong",
             prompt: "A memory game of bird calls: each round adds one more bird to the song, and you tap it back in order.",
             cover: c(["#f7ede2", "#2a4d69", "#f28482"], "arcs", 4413)),

        // Toys
        Idea(group: .toys, name: "Raked",
             prompt: "A zen sand garden: drag to rake patterns, place smooth stones, and tap to let the wind slowly smooth it over.",
             cover: c(["#efe4d0", "#6b4f3a", "#c8553d"], "waves", 4501)),
        Idea(group: .toys, name: "Chimes",
             prompt: "A wind chime of glass tubes that ring when you swipe across them, tuned so any swipe sounds nice.",
             cover: c(["#e3eef0", "#1d4e5f", "#e9c46a"], "stripes", 4517)),
        Idea(group: .toys, name: "Bonsai",
             prompt: "Grow a bonsai: tap to add branches, drag to trim, and watch it change slowly with the seasons.",
             cover: c(["#f3ead8", "#2f3e46", "#d1495b"], "arcs", 4533)),
        Idea(group: .toys, name: "Mirror Box",
             prompt: "A kaleidoscope you paint into with your finger, with 3 to 12 mirrors and a button that shuffles the colors.",
             cover: c(["#14110f", "#f1e6d0", "#ff4d1c"], "burst", 4549)),
        Idea(group: .toys, name: "Lava",
             prompt: "A lava lamp you can stir: drag to push the warm blobs around and tap to change the colors.",
             cover: c(["#2d1e2f", "#f7b32b", "#e4572e"], "orbits", 4565)),
        Idea(group: .toys, name: "Harbor Night",
             prompt: "Fireworks over a harbor: tap anywhere to launch a shell; hold longer for a bigger burst.",
             cover: c(["#0d1b2a", "#e0e1dd", "#ff6b35"], "burst", 4581)),
        Idea(group: .toys, name: "Clatter",
             prompt: "A marble run you build by dragging ramps and funnels into place, then drop marbles and watch them clatter down.",
             cover: c(["#f4f1de", "#3d405b", "#e07a5f"], "blocks", 4597)),
        Idea(group: .toys, name: "Small Tank",
             prompt: "A tiny aquarium: feed the fish, watch them grow and follow your finger, and the tank remembers them.",
             cover: c(["#d8eef0", "#0b3954", "#ff5a5f"], "rings", 4613)),

        // Tools
        Idea(group: .tools, name: "Twenty-Five",
             prompt: "A focus timer drawn as a tomato being peeled: 25 and 5 minute cycles, a soft chime, and a count of today's sessions.",
             cover: c(["#fbe8e1", "#c1121f", "#283618"], "rings", 4701)),
        Idea(group: .tools, name: "Even Split",
             prompt: "Split the bill: enter the total and tip, tap who had what, and see exactly what each person owes.",
             cover: c(["#eef0eb", "#153243", "#f4a259"], "bands", 4717)),
        Idea(group: .tools, name: "Year Grid",
             prompt: "A habit tracker drawn as a grid of the whole year, where each day you tap fills in its square.",
             cover: c(["#f5f3ee", "#2b2d42", "#ef233c"], "grid", 4733)),
        Idea(group: .tools, name: "Tick",
             prompt: "A metronome with a swinging pendulum, tap tempo, and an accent on the first beat of each bar.",
             cover: c(["#f0ead2", "#283618", "#bc6c25"], "stripes", 4749)),
        Idea(group: .tools, name: "Carry-On",
             prompt: "A packing list for trips that remembers what you always bring and lets you tick things off as you pack.",
             cover: c(["#e7ecef", "#274c77", "#e3b23c"], "blocks", 4765)),
        Idea(group: .tools, name: "Thirsty",
             prompt: "A plant watering log: add your plants, tap when you water them, and see which ones are thirsty today.",
             cover: c(["#edf6e5", "#2d6a4f", "#e76f51"], "dots", 4781)),
        Idea(group: .tools, name: "Spin It",
             prompt: "A decision wheel: type your options, spin it, and it slows down to a satisfying click on the answer.",
             cover: c(["#fff8e7", "#1d3557", "#e63946"], "burst", 4797)),
        Idea(group: .tools, name: "Four Count",
             prompt: "A breathing guide: a circle that grows and shrinks for box breathing, with a soft tone and a session timer.",
             cover: c(["#e8eef2", "#3c6e71", "#f4a261"], "rings", 4813)),
    ]

    static func ideas(in group: Idea.Group) -> [Idea] { all.filter { $0.group == group } }

    /// Short lines the empty editor cycles through.
    static let placeholders = [
        "A one-thumb game where you…",
        "A lighthouse that guides boats home…",
        "A timer that looks like a tomato…",
        "A puzzle about trains and colors…",
        "A sand garden you can rake…",
        "A drum machine for my pocket…",
    ]
}
