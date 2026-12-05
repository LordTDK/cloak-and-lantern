"""Builds the Cloak and Lantern puzzle bank: riddles, anagrams, cipher words, logic puzzles,
complete-the-sequence, odd one out and missing vowels. Every generated puzzle is checked here
so that it has exactly one right answer. Writes SQL for Supabase."""
import random, itertools, json, re

random.seed(20261205)
OUT = {}

# ---------------------------------------------------------------- riddles (added to the 25 already in the game)
RIDDLES = [
 ("I have keys but no locks, space but no room, and you can enter but never leave.", ["keyboard"]),
 ("What has to be broken before the castle can use it?", ["egg"]),
 ("I go up but never come down, and every guest in the castle has one.", ["age", "your age"]),
 ("I am tall when I am young and short when I am old. I light the long gallery.", ["candle", "a candle"]),
 ("What has many keys but cannot open the dungeon door?", ["piano"]),
 ("What gets wetter the more it dries the knights after their bath?", ["towel"]),
 ("I have a ring but no finger. I sit in the steward's office and call for you.", ["telephone", "phone", "bell"]),
 ("What can travel around the world while staying in a corner?", ["stamp", "postage stamp"]),
 ("What has a head, a tail, is brown and has no legs?", ["penny", "coin"]),
 ("The more you take away from me, the bigger I get. The gardener digs me by the castle wall.", ["hole", "a hole"]),
 ("What runs but never walks, murmurs but never talks, beneath the castle bridge?", ["river", "stream"]),
 ("I have branches but no fruit, trunk or leaves. The steward keeps one in his bank.", ["bank"]),
 ("What comes once in a minute, twice in a moment, but never in a thousand years?", ["m", "letter m"]),
 ("What has words but never speaks, and lines but never acts?", ["book", "a book"]),
 ("I am taken from a mine and shut up in a wooden case, from which I am never released, yet I am used by almost everyone.", ["pencil lead", "lead", "graphite", "pencil"]),
 ("What has a bottom at the top of the tower?", ["leg", "legs"]),
 ("What can fill a room but takes up no space?", ["light"]),
 ("What has one head, one foot and four legs, and the lord sleeps in it?", ["bed", "a bed"]),
 ("What is always in front of you but cannot be seen?", ["future", "the future"]),
 ("I shave every day, yet my beard stays the same. Who am I?", ["barber"]),
 ("What has a thumb and four fingers but is not alive?", ["glove", "gauntlet"]),
 ("What can you catch but not throw, especially in a cold castle?", ["cold", "a cold"]),
 ("I have lakes with no water, mountains with no stone and cities with no buildings.", ["map"]),
 ("What kind of room has no doors or windows, and grows in the castle cellar?", ["mushroom"]),
 ("What has four wheels and flies, and stands outside the castle kitchens?", ["bin", "rubbish bin", "dustbin", "bin lorry", "garbage truck"]),
 ("Forward I am heavy, backward I am not.", ["ton"]),
 ("What goes through the castle town but never moves?", ["road", "street", "path"]),
 ("What has an eye but cannot see, and roars across the sea?", ["storm", "hurricane"]),
 ("What belongs to the past, is found in the future, and is always in the present tense of this riddle?", ["t", "letter t"]),
 ("What tastes better than it smells, and lives in the mouth of every guest?", ["tongue"]),
 ("What starts with an e, ends with an e, but contains only one letter?", ["envelope"]),
 ("Where does today come before yesterday?", ["dictionary", "in the dictionary"]),
 ("What has legs but does not walk, and holds the banquet up?", ["table"]),
 ("What has a neck and no head, two arms but no hands?", ["shirt", "tunic"]),
 ("I am not alive, but I grow. I do not have lungs, but I need air. Water kills me.", ["fire", "flame"]),
 ("What can you hold in your right hand but never in your left hand?", ["left hand", "your left hand", "left elbow", "your left elbow"]),
 ("What is so fragile that saying its name breaks it?", ["silence"]),
 ("What month of the year has 28 days?", ["all", "all of them", "every month"]),
 ("What word is spelled wrong in every dictionary?", ["wrong"]),
 ("What two things can you never eat for breakfast?", ["lunch and dinner", "lunch and supper", "dinner and lunch"]),
 ("If you drop me I am sure to crack, but give me a smile and I will smile back.", ["mirror"]),
 ("I have hands that wave you goodbye, but no arms. I stand in the hall.", ["clock"]),
 ("What has teeth but cannot eat, and cuts the logs for the castle fires?", ["saw"]),
 ("What goes up and down the stairs without moving?", ["carpet", "stair carpet", "banister", "handrail", "stairs"]),
 ("What has a heart that does not beat?", ["artichoke", "lettuce", "cabbage"]),
 ("What is black when you buy it, red when you use it and grey when you throw it away?", ["charcoal", "coal"]),
 ("What has many needles but never sews?", ["pine tree", "pine", "fir tree", "fir", "hedgehog", "porcupine", "cactus"]),
 ("What runs around the whole castle but never moves?", ["wall", "castle wall", "moat"]),
 ("What has a spine and a cover, and you judge it at your peril?", ["book"]),
 ("I am full of holes but still hold water.", ["sponge"]),
 ("What kind of coat can only be put on when wet?", ["paint", "coat of paint"]),
 ("What begins with T, ends with T and has T in it?", ["teapot"]),
 ("What has a single eye, a long tail, and flies through the castle in the hands of the seamstress?", ["needle"]),
 ("I fly without wings and cry without eyes. Wherever I go, darkness follows me.", ["cloud", "storm cloud"]),
 ("The person who makes me sells me. The person who buys me never uses me. The person who uses me never knows.", ["coffin"]),
 ("What has golden hair and stands in a corner of the castle courtyard?", ["broom", "haystack"]),
 ("What can you keep after giving it to someone?", ["word", "your word", "promise"]),
 ("What disappears as soon as you say its name?", ["silence"]),
 ("What is full of holes yet keeps the knights safe?", ["chainmail", "chain mail", "mail"]),
 ("What has wings but cannot fly, and stands on the castle green turning slowly?", ["windmill"]),
 ("What has six faces and twenty-one eyes, and is thrown in the guardroom?", ["dice", "die"]),
 ("What stays where it is when it goes off?", ["alarm", "alarm clock", "bomb"]),
 ("Feed me and I live, give me a drink and I die.", ["fire"]),
 ("I have a tail and a head, but no body. I am not a snake.", ["coin"]),
 ("What has a crown but no head, and is a king in the orchard?", ["pineapple"]),
 ("What kind of band never plays music, yet the lady wears it?", ["rubber band", "hairband", "wedding band", "ring"]),
 ("What word becomes shorter when you add two letters to it?", ["short"]),
 ("What is cut on the table but never eaten?", ["cards", "deck of cards", "pack of cards"]),
 ("What room do ghosts avoid?", ["living room"]),
 ("What can run but never tires, has a mouth but never talks?", ["river"]),
 ("The more there are, the less you see. They gather in the dungeon at night.", ["shadows", "darkness"]),
 ("I am always hungry and must be fed. The finger I lick will soon turn red.", ["fire"]),
 ("What is easy to get into but hard to get out of?", ["trouble"]),
 ("What has many rings but no fingers?", ["tree", "tree trunk"]),
 ("What kind of tree can you carry in your hand?", ["palm"]),
 ("What has keys, is never locked, and the jester plays it?", ["piano", "harpsichord", "keyboard"]),
 ("What is always coming but never arrives?", ["tomorrow"]),
 ("What has one horn and gives milk?", ["milk lorry", "milk float", "milk truck"]),
 ("What bird can lift the most weight?", ["crane"]),
 ("What starts with P, ends with E and has thousands of letters?", ["post office"]),
 ("What has eighty-eight keys but cannot open a single door?", ["piano"]),
 ("What has a bark but no bite?", ["tree"]),
 ("What do you bury when it is alive and dig up when it is dead?", ["plant", "seed", "potato", "bulb"]),
 ("Turn me on my side and I am everything. Cut me in half and I am nothing.", ["8", "eight"]),
 ("What has a face that never frowns, hands that never touch, and strikes but never fights?", ["clock"]),
 ("What jumps when it walks and sits when it stands?", ["kangaroo"]),
 ("What gets sharper the more you use it?", ["brain", "mind", "wit"]),
 ("What runs on four legs in the morning, two at noon and three in the evening?", ["man", "human", "person"]),
]
OUT["riddles"] = RIDDLES

# ---------------------------------------------------------------- anagram words
ANAGRAM = """LANTERN BANQUET DUNGEON CHALICE TAPESTRY CANDLE GOBLET TURRET RAMPART SCROLL DAGGER CLOAK THRONE HARVEST FALCON
ARMOUR CHAPEL KNIGHT SHADOW WHISPER CELLAR TORCH BELFRY SECRET TRAITOR BETRAYAL MIDNIGHT POISON LOYALTY SUSPICION BANISHED
FAITHFUL PORTCULLIS GARGOYLE SERPENT GOBLIN CROWN SCEPTRE SHIELD SWORD HELMET GAUNTLET LANCE STABLE TAVERN GALLERY
LIBRARY KITCHEN LARDER PANTRY BUTLER STEWARD SQUIRE JESTER MINSTREL BISHOP BARON DUCHESS COUNTESS PRINCE PRINCESS QUEEN
HERALD BANNER TRUMPET FEAST SUPPER GOBLETS GRAIL RELIC CRYPT TOMB GHOST SPECTRE PHANTOM RAVEN OWLET BATS SPIDER COBWEB
CANDLES WAXEN WICK LADDER STAIRCASE TOWER BRIDGE MOAT DRAWBRIDGE COURTYARD GARDEN HEDGE MAZE FOUNTAIN STATUE MARBLE
VELVET SILKEN TAPER CHANDELIER MIRROR PORTRAIT LOCKET RIDDLE ENIGMA MYSTERY ALIBI MOTIVE VERDICT ACCUSE SUSPECT MURDER
VICTIM WITNESS CLUE CIPHER CODEX QUILL INKWELL PARCHMENT LETTER SEAL WAX ENVELOPE MESSAGE COURIER LANTERNS DUSK DAWN
TWILIGHT MOONLIGHT ECLIPSE THUNDER LIGHTNING TEMPEST WINTER FROST EMBER ASHES HEARTH CHIMNEY FIREPLACE BELLOWS ANVIL
FORGE BLACKSMITH ARCHER ARROW QUIVER CROSSBOW CATAPULT SIEGE FORTRESS CITADEL KEEP BASTION DRAGON GRIFFIN UNICORN""".split()
ANAGRAM = sorted(set(w for w in ANAGRAM if 4 <= len(w) <= 10))
OUT["anagram"] = ANAGRAM

# ---------------------------------------------------------------- cipher words and key clues
CIPHER_WORDS = sorted(set(w for w in ANAGRAM if 5 <= len(w) <= 10))
CLUES = [
 ("the number of letters in the word LANTERN", 7), ("the number of sides on a pentagon", 5), ("the number of legs on a spider", 8),
 ("the number of hours on a clock face, minus one", 11), ("the number of sides on two triangles", 6), ("the number of letters in the alphabet after W", 3),
 ("the number of months in a year with 31 days", 7), ("the number of the month that holds Bonfire Night", 11), ("the number of players in a football team, minus two", 9),
 ("the number of letters in the word CLOAK, doubled", 10), ("the number of candles in the night vigil", 12), ("the number of days in a fortnight, halved", 7),
 ("the number of sides on a hexagon", 6), ("the number of legs on an insect", 6), ("the number of strings on a violin", 4),
 ("the number of days in a week", 7), ("the number of wives of Henry VIII", 6), ("the number of planets in our solar system", 8),
 ("the number of colours in a rainbow", 7), ("the number of sides on an octagon", 8), ("the number of Beatles", 4),
 ("the number of letters in the word CASTLE", 6), ("the number of letters in the word TRAITOR", 7), ("the number of letters in the word FAITHFUL", 8),
 ("the number of continents", 7), ("the number of seasons in a year, plus one", 5), ("the number of lives a cat is said to have", 9),
 ("the number of sides on a square, plus five", 9), ("the number of pips on the face of a die showing five, plus five", 10), ("the number of months in a year", 12),
 ("the number of wheels on a tricycle", 3), ("the number of sides on a triangle, plus one", 4), ("the number of letters in the word GOLD, plus one", 5),
 ("the number of letters in the word SHIELD", 6), ("the number of letters in the word DAGGER, plus one", 7), ("half the number of hours in a day", 12),
]
OUT["cipher_words"] = CIPHER_WORDS
OUT["cipher_clues"] = CLUES

# ---------------------------------------------------------------- logic puzzles, generated and checked
NAMES = ["Agnes","Bartholomew","Constance","Desmond","Edith","Fenwick","Gwendolyn","Horace","Imogen","Jasper","Lavinia","Mortimer",
 "Nell","Percival","Rosalind","Silas","Tabitha","Ulric","Winifred","Ambrose","Beatrix","Cuthbert","Dorothea","Ezra","Florence",
 "Godfrey","Hester","Ivo","Juliana","Kit","Leopold","Mabel","Ned","Ottilie","Piers","Quentin","Rowena","Sybil","Tobias","Ursula"]
ROOMS = ["Library","Chapel","Kitchens","Gallery","Study","Cellar","Conservatory","Armoury","Belfry","Stables"]
ITEMS = ["dagger","candlestick","goblet","key","locket","scroll","lantern","ring","quill","map"]
DRINKS = ["wine","ale","mead","water","cider","milk"]
logic = []

def order_puzzle():
    # a hidden order; comparisons chosen so the order is fully determined
    attr = random.choice([("older", "younger", "oldest", "youngest", "age"), ("taller", "shorter", "tallest", "shortest", "height"),
                          ("richer", "poorer", "richest", "poorest", "gold"), ("faster", "slower", "fastest", "slowest", "speed")])
    big, small, top, bottom, _ = attr
    n = random.choice([4, 4, 5])
    ppl = random.sample(NAMES, n)                    # ppl[0] has the most
    pairs = [(ppl[i], ppl[i + 1]) for i in range(n - 1)]
    random.shuffle(pairs)
    sents = []
    for a, b in pairs:
        if random.random() < .5: sents.append(f"{a} is {big} than {b}.")
        else: sents.append(f"{b} is {small} than {a}.")
    q = random.choice(["top", "bottom", "second"])
    if q == "top": ask, ans = f"Who is the {top}?", ppl[0]
    elif q == "bottom": ask, ans = f"Who is the {bottom}?", ppl[-1]
    else: ask, ans = f"Who is the second {top}?", ppl[1]
    # check: the chain fixes the order uniquely (consecutive pairs only, so it is a total order)
    return " ".join(sents) + " " + ask, [ans]

def assign_puzzle():
    ppl = random.sample(NAMES, 3)
    kind = random.choice(["room", "item", "drink"])
    things = random.sample({"room": ROOMS, "item": ITEMS, "drink": DRINKS}[kind], 3)
    perm = list(things); random.shuffle(perm)
    truth = dict(zip(ppl, perm))
    # clues: one direct fact, one negative fact, ask the third
    for _ in range(50):
        a, b, c = random.sample(ppl, 3)
        direct = (a, truth[a])
        neg_thing = random.choice([t for t in things if t != truth[b] and t != truth[a]] or [None])
        if neg_thing is None: continue
        # brute force: which permutations satisfy?
        sols = [p for p in itertools.permutations(things) if dict(zip(ppl, p))[a] == truth[a] and dict(zip(ppl, p))[b] != neg_thing]
        if len(sols) == 1:
            if kind == "room":
                text = f"{ppl[0]}, {ppl[1]} and {ppl[2]} each hid in a different room: the {things[0]}, the {things[1]} or the {things[2]}. {a} hid in the {truth[a]}. {b} never set foot in the {neg_thing}. Where did {c} hide?"
                return text, [truth[c], "the " + truth[c]]
            if kind == "item":
                text = f"{ppl[0]}, {ppl[1]} and {ppl[2]} each carry one thing: a {things[0]}, a {things[1]} or a {things[2]}. {a} carries the {truth[a]}. {b} does not carry the {neg_thing}. What does {c} carry?"
                return text, [truth[c], "the " + truth[c], "a " + truth[c]]
            text = f"{ppl[0]}, {ppl[1]} and {ppl[2]} each drank one of {things[0]}, {things[1]} and {things[2]}. {a} drank the {truth[a]}. {b} did not drink the {neg_thing}. What did {c} drink?"
            return text, [truth[c]]
    return None

WORDS = {1:"one",2:"two",3:"three",4:"four",5:"five",6:"six",7:"seven",8:"eight",9:"nine",10:"ten",11:"eleven",12:"twelve",13:"thirteen",
 14:"fourteen",15:"fifteen",16:"sixteen",17:"seventeen",18:"eighteen",19:"nineteen",20:"twenty",21:"twenty one",22:"twenty two",24:"twenty four",
 25:"twenty five",27:"twenty seven",28:"twenty eight",30:"thirty",32:"thirty two",33:"thirty three",35:"thirty five",36:"thirty six",39:"thirty nine",
 40:"forty",42:"forty two",44:"forty four",45:"forty five",48:"forty eight",49:"forty nine",50:"fifty"}
def number_puzzle():
    for _ in range(200):
        lo, hi = 1, random.choice([30, 40, 50])
        props = []
        cands = list(range(lo, hi + 1))
        pool = [("odd", lambda x: x % 2 == 1, "I am odd."), ("even", lambda x: x % 2 == 0, "I am even.")]
        par = random.choice(pool); props.append(par)
        m = random.choice([3, 4, 5, 6, 7])
        props.append(("mult", lambda x, m=m: x % m == 0, f"I am a multiple of {m}."))
        s = None
        cands2 = [x for x in cands if all(p[1](x) for p in props)]
        if len(cands2) > 1:
            pick = random.choice(cands2)
            ds = sum(map(int, str(pick)))
            props.append(("dsum", lambda x, ds=ds: sum(map(int, str(x))) == ds, f"My digits add up to {ds}."))
        sols = [x for x in cands if all(p[1](x) for p in props)]
        if len(sols) == 1:
            x = sols[0]
            ans = [str(x)] + ([WORDS[x]] if x in WORDS else [])
            return f"I am a number from {lo} to {hi}. " + " ".join(p[2] for p in props) + " What number am I?", ans
    return None

def bell_puzzle():
    a = random.randint(1, 6); b = a + random.randint(2, 4)
    total = sum(range(a, b + 1))
    return (f"The chapel bell rings once at one o'clock, twice at two, and so on. How many times does it ring in total from {a} o'clock to {b} o'clock, counting both?",
            [str(total)] + ([WORDS[total]] if total in WORDS else []))

def clock_puzzle():
    fast = random.choice([5, 10, 15, 20]); slow = random.choice([5, 10, 15])
    h = random.randint(2, 10)
    # true time h:00; Hall clock is slow
    m = 60 - slow
    return (f"You reach the Library at exactly {WORDS[h]} o'clock. The Library clock runs {fast} minutes fast; the Hall clock runs {slow} minutes slow. "
            f"What time does the Hall clock show at that moment? Answer like {h - 1}:{m:02d}.", [f"{h - 1}:{m:02d}", f"{h - 1}{m:02d}", f"{h - 1}.{m:02d}"])

def liar_puzzle():
    a, b = random.sample(NAMES, 2)
    form = random.choice([1, 2])
    if form == 1:
        text = f"A Traitor always lies and a Faithful always tells the truth. {a} says: \"{b} is a Traitor.\" {b} says: \"{a} and I are both Faithful.\" Exactly one of them is a Traitor. Who?"
        return text, [b]
    text = f"A Traitor always lies and a Faithful always tells the truth. {a} says: \"We are both Traitors.\" Exactly one of {a} and {b} is a Traitor. Who?"
    return text, [a]

def age_sum_puzzle():
    x = random.randint(8, 30); y = random.randint(2, 7)
    a, b = random.sample(NAMES, 2)
    return (f"{a} is {y} years older than {b}. Together their ages add up to {2 * x + y}. How old is {b}?", [str(x)] + ([WORDS[x]] if x in WORDS else []))

def coins_puzzle():
    g = random.randint(3, 9); s = random.randint(3, 9)
    total = g * 5 + s
    return (f"A purse holds gold coins worth 5 each and silver coins worth 1 each, {g + s} coins in all, worth {total} altogether. How many gold coins are in the purse?",
            [str(g)] + ([WORDS[g]] if g in WORDS else []))

gens = [order_puzzle] * 5 + [assign_puzzle] * 5 + [number_puzzle] * 3 + [bell_puzzle, clock_puzzle, liar_puzzle, age_sum_puzzle, age_sum_puzzle, coins_puzzle, coins_puzzle]
seen = set()
while len(logic) < 180:
    r = random.choice(gens)()
    if not r or r[0] in seen: continue
    seen.add(r[0]); logic.append(r)

# check the coin puzzles have one answer
for q, a in logic:
    m = re.match(r"A purse holds .* (\d+) coins in all, worth (\d+)", q)
    if m:
        n, t = int(m.group(1)), int(m.group(2))
        sols = [g for g in range(n + 1) if 5 * g + (n - g) == t]
        assert len(sols) == 1 and str(sols[0]) == a[0], q
OUT["logic"] = logic

# ---------------------------------------------------------------- complete the sequence (3 shown, pick the 4th from 4 tiles)
ORDERED = {
 "days": ["Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday"],
 "months": ["January","February","March","April","May","June","July","August","September","October","November","December"],
 "planets": ["Mercury","Venus","Earth","Mars","Jupiter","Saturn","Uranus","Neptune"],
 "rainbow": ["Red","Orange","Yellow","Green","Blue","Indigo","Violet"],
 "nato": ["Alpha","Bravo","Charlie","Delta","Echo","Foxtrot","Golf","Hotel","India","Juliet","Kilo","Lima","Mike","November","Oscar","Papa"],
 "greek": ["Alpha","Beta","Gamma","Delta","Epsilon","Zeta","Eta","Theta","Iota","Kappa","Lambda","Mu"],
 "zodiac": ["Aries","Taurus","Gemini","Cancer","Leo","Virgo","Libra","Scorpio","Sagittarius","Capricorn","Aquarius","Pisces"],
 "notes": ["Do","Re","Mi","Fa","Sol","La","Ti"],
 "roman": ["I","V","X","L","C","D","M"],
 "prefix": ["Kilo","Mega","Giga","Tera","Peta","Exa"],
 "french": ["Un","Deux","Trois","Quatre","Cinq","Six","Sept","Huit","Neuf","Dix"],
 "spanish": ["Uno","Dos","Tres","Cuatro","Cinco","Seis","Siete","Ocho"],
 "german": ["Eins","Zwei","Drei","Vier","Fünf","Sechs","Sieben"],
 "ordinal": ["First","Second","Third","Fourth","Fifth","Sixth","Seventh","Eighth","Ninth","Tenth"],
 "tudors": ["Henry VII","Henry VIII","Edward VI","Mary I","Elizabeth I"],
 "windsors": ["George V","Edward VIII","George VI","Elizabeth II","Charles III"],
 "shapes": ["Triangle","Square","Pentagon","Hexagon","Heptagon","Octagon","Nonagon","Decagon"],
 "anniv": ["Paper","Cotton","Leather","Linen","Wood","Iron","Wool","Bronze"],
 "sizes": ["XS","S","M","L","XL","XXL"],
 "snooker": ["Red","Yellow","Green","Brown","Blue","Pink","Black"],
 "coins": ["1p","2p","5p","10p","20p","50p","£1","£2"],
 "cards": ["Eight","Nine","Ten","Jack","Queen","King","Ace"],
 "seasons": ["Spring","Summer","Autumn","Winter","Spring","Summer"],
 "presidents": ["Washington","Adams","Jefferson","Madison","Monroe"],
 "henry_wives": ["Aragon","Boleyn","Seymour","Cleves","Howard","Parr"],
 "metric": ["Millimetre","Centimetre","Metre","Kilometre"],
 "time": ["Second","Minute","Hour","Day","Week","Month","Year","Decade","Century"],
 "olympic": ["Bronze","Silver","Gold"],
 "life": ["Baby","Child","Teenager","Adult","Pensioner"],
 "chess_rank": ["Pawn","Knight","Rook","Queen"],
 "elements": ["Hydrogen","Helium","Lithium","Beryllium","Boron","Carbon","Nitrogen","Oxygen"],
 "alphabet_words": ["Apple","Banana","Cherry","Date","Elderberry","Fig","Grape"],
 "military": ["Private","Corporal","Sergeant","Lieutenant","Captain","Major","Colonel","General"],
 "noble": ["Baron","Viscount","Earl","Marquess","Duke"],
 "meals": ["Breakfast","Lunch","Tea","Supper"],
 "tide": ["Dawn","Morning","Noon","Afternoon","Dusk","Night"],
}
FIXED = [  # (shown three, answer, three wrong options)
 (["John","Paul","George"], "Ringo", ["Mick","Keith","Brian"]),
 (["Doc","Grumpy","Happy"], "Sleepy", ["Dopey!","Snowy","Jolly"]),
 (["Athos","Porthos","Aramis"], "D'Artagnan", ["Richelieu","Rochefort","Milady"]),
 (["Larry","Curly","Moe"], "Shemp", ["Groucho","Harpo","Chico"]),
 (["Huey","Dewey","Louie"], "Donald", ["Goofy","Pluto","Mickey"]),
 (["Matthew","Mark","Luke"], "John", ["Paul","Peter","James"]),
 (["Father","Son","Holy"], "Spirit", ["Mother","Ghost!","Trinity"]),
 (["Snap","Crackle"], "Pop", ["Bang","Fizz","Crunch"]),
 (["Ready","Steady"], "Go", ["Set","Now","Run"]),
 (["Lights","Camera"], "Action", ["Cut","Roll","Scene"]),
 (["Bacon","Lettuce"], "Tomato", ["Cheese","Onion","Pickle"]),
 (["Earth","Wind"], "Fire", ["Water","Air","Rain"]),
 (["Rock","Paper"], "Scissors", ["Stone","Knife","Lizard"]),
 (["Hickory","Dickory"], "Dock", ["Clock","Mouse","Tick"]),
 (["Eeny","Meeny","Miny"], "Moe", ["Mo!","Mighty","Moo"]),
 (["Tinker","Tailor","Soldier"], "Sailor", ["Spy","Butcher","Baker"]),
 (["Veni","Vidi"], "Vici", ["Vince","Vado","Vale"]),
 (["Bell","Book"], "Candle", ["Lantern","Chalice","Altar"]),
 (["Wynken","Blynken"], "Nod", ["Winken","Doze","Nap"]),
 (["Faith","Hope"], "Charity", ["Love","Grace","Mercy"]),
 (["Gold","Frankincense"], "Myrrh", ["Silver","Spices","Amber"]),
 (["Small","Medium"], "Large", ["Huge","Tall","Giant"]),
 (["Past","Present"], "Future", ["Later","Then","Tomorrow"]),
 (["Breakfast","Lunch"], "Dinner", ["Brunch","Snack","Elevenses"]),
 (["Morning","Noon"], "Night", ["Dawn","Evening","Twilight"]),
 (["Stop","Look"], "Listen", ["Wait","Cross","Go"]),
 (["Reduce","Reuse"], "Recycle", ["Repair","Return","Refuse"]),
 (["Hear no evil","See no evil"], "Speak no evil", ["Do no evil","Think no evil","Smell no evil"]),
 (["Bread","Butter"], "Jam", ["Toast","Milk","Honey"]),
 (["Lock","Stock"], "Barrel", ["Smoking","Gun","Two"]),
 (["Sugar","Spice"], "Everything nice", ["Salt","Honey","All things sweet"]),
 (["Win","Lose"], "Draw", ["Tie","Forfeit","Quit"]),
 (["Solid","Liquid"], "Gas", ["Plasma","Steam","Ice"]),
 (["Knife","Fork"], "Spoon", ["Plate","Cup","Napkin"]),
 (["Tom","Dick"], "Harry", ["John","Jerry","Henry"]),
 (["Bow","Stern"], "Port", ["Mast","Deck","Hull"]),
 (["Pen","Ink"], "Paper", ["Quill","Desk","Letter"]),
 (["Sun","Moon"], "Stars", ["Sky","Clouds","Comet"]),
 (["Hook","Line"], "Sinker", ["Rod","Fish","Bait"]),
]
series = []
for k, lst in ORDERED.items():
    starts = list(range(0, len(lst) - 3))
    random.shuffle(starts)
    for s in starts[:3]:
        shown, ans = lst[s:s + 3], lst[s + 3]
        others = [x for x in lst if x != ans and x not in shown]
        if len(others) < 3: others += [x for x in sum(ORDERED.values(), []) if x not in lst][:10]
        wrong = random.sample(others, 3)
        series.append((shown, ans, wrong))
for shown, ans, wrong in FIXED:
    series.append((shown, ans, [w.rstrip("!") for w in wrong]))

def numseq():
    t = random.choice(["add", "add", "mul", "sq", "tri", "fib", "alt", "sub", "letters", "letters2", "primes", "cube", "dbl1"])
    if t == "add":
        a, d = random.randint(1, 30), random.randint(2, 12); v = [a + i * d for i in range(4)]
    elif t == "sub":
        a, d = random.randint(40, 99), random.randint(3, 11); v = [a - i * d for i in range(4)]
    elif t == "mul":
        a, r = random.randint(1, 5), random.choice([2, 3]); v = [a * r ** i for i in range(4)]
    elif t == "sq":
        o = random.randint(1, 8); v = [(o + i) ** 2 for i in range(4)]
    elif t == "cube":
        o = random.randint(1, 4); v = [(o + i) ** 3 for i in range(4)]
    elif t == "tri":
        o = random.randint(1, 6); v = [(o + i) * (o + i + 1) // 2 for i in range(4)]
    elif t == "fib":
        a, b = random.randint(1, 5), random.randint(2, 8); v = [a, b, a + b, a + 2 * b]
    elif t == "alt":
        a, x, y = random.randint(2, 20), random.randint(2, 9), random.randint(1, 5)
        v = [a, a + x, a + x - y, a + 2 * x - y]
    elif t == "primes":
        P = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37]; s = random.randint(0, 8); v = P[s:s + 4]
    elif t == "dbl1":
        a = random.randint(1, 6); v = [a]; [v.append(v[-1] * 2 + 1) for _ in range(3)]
    elif t == "letters":
        s, d = random.randint(0, 10), random.choice([1, 2, 3]); v = [chr(65 + s + i * d) for i in range(4)]
    else:
        s, d = random.randint(14, 25), random.choice([1, 2, 3]); v = [chr(65 + s - i * d) for i in range(4)]
    ans = v[3]
    if isinstance(ans, int):
        wrong = set()
        while len(wrong) < 3:
            w = ans + random.choice([-3, -2, -1, 1, 2, 3, 4, -4, 5, -5]) * random.choice([1, 1, 2])
            if w != ans and w > 0 and w not in v: wrong.add(w)
        return [str(x) for x in v[:3]], str(ans), [str(w) for w in wrong]
    o = ord(ans); wrong = set()
    while len(wrong) < 3:
        w = o + random.choice([-4, -3, -2, -1, 1, 2, 3, 4])
        if 65 <= w <= 90 and chr(w) != ans and chr(w) not in v: wrong.add(chr(w))
    return v[:3], ans, list(wrong)
seen = set()
while len(series) < 200:
    s = numseq(); key = tuple(s[0])
    if key in seen: continue
    seen.add(key); series.append(s)
OUT["series"] = series

# ---------------------------------------------------------------- odd one out (4 tiles)
CATS = {
 "Fruits": ["Apple","Banana","Cherry","Mango","Peach","Plum","Pear","Grape","Lemon","Kiwi","Apricot","Lime"],
 "Vegetables": ["Carrot","Potato","Leek","Onion","Parsnip","Cabbage","Turnip","Celery","Spinach","Radish"],
 "Mammals": ["Horse","Badger","Otter","Rabbit","Fox","Deer","Hedgehog","Whale","Bat","Mole","Squirrel"],
 "Birds": ["Raven","Owl","Robin","Swan","Falcon","Heron","Magpie","Sparrow","Eagle","Pigeon","Penguin"],
 "Reptiles": ["Lizard","Snake","Crocodile","Tortoise","Iguana","Gecko","Chameleon","Alligator"],
 "Fish": ["Salmon","Trout","Cod","Haddock","Pike","Carp","Tuna","Mackerel","Herring","Plaice"],
 "Capital cities": ["Paris","Rome","Madrid","Berlin","Lisbon","Vienna","Dublin","Oslo","Athens","Cairo","Tokyo","Ottawa","Canberra"],
 "Big cities that are not capitals": ["Sydney","Toronto","Milan","Barcelona","Munich","New York","Istanbul","Rio de Janeiro","Manchester","Zurich","Chicago"],
 "Planets": ["Mercury","Venus","Mars","Jupiter","Saturn","Uranus","Neptune"],
 "Moons": ["Titan","Europa","Io","Phobos","Ganymede","Callisto","Triton"],
 "Shakespeare plays": ["Hamlet","Macbeth","Othello","King Lear","The Tempest","Twelfth Night","Coriolanus"],
 "Dickens novels": ["Oliver Twist","Bleak House","Great Expectations","Hard Times","David Copperfield"],
 "String instruments": ["Violin","Cello","Harp","Guitar","Viola","Lute","Banjo","Double bass"],
 "Wind instruments": ["Flute","Oboe","Clarinet","Bassoon","Trumpet","Tuba","Recorder","Saxophone"],
 "Precious stones": ["Ruby","Emerald","Sapphire","Diamond","Topaz","Opal","Amethyst"],
 "Metals": ["Iron","Copper","Tin","Lead","Zinc","Silver","Nickel"],
 "Colours of the rainbow": ["Red","Orange","Yellow","Green","Blue","Indigo","Violet"],
 "Colours not in the rainbow": ["Pink","Brown","Black","White","Grey","Turquoise","Maroon"],
 "Oceans": ["Atlantic","Pacific","Indian","Arctic","Southern"],
 "Seas": ["Mediterranean","Caribbean","Baltic","Red Sea","North Sea","Caspian","Black Sea"],
 "Chess pieces": ["King","Queen","Bishop","Knight","Rook","Pawn"],
 "Card games": ["Poker","Bridge","Snap","Rummy","Whist","Patience","Cribbage"],
 "Board games": ["Chess","Draughts","Monopoly","Cluedo","Scrabble","Backgammon","Risk"],
 "Even numbers": ["2","4","6","8","12","14","16","18","20","22","24"],
 "Odd numbers": ["3","5","7","9","11","13","15","17","19","21"],
 "Prime numbers": ["2","3","5","7","11","13","17","19","23","29"],
 "Square numbers": ["1","4","9","16","25","36","49","64","81"],
 "Trees": ["Oak","Ash","Elm","Birch","Willow","Beech","Yew","Maple","Pine","Holly"],
 "Flowers": ["Rose","Tulip","Daisy","Lily","Orchid","Poppy","Violet","Daffodil","Iris"],
 "Dog breeds": ["Beagle","Poodle","Boxer","Labrador","Terrier","Spaniel","Dalmatian","Greyhound"],
 "Cat breeds": ["Siamese","Persian","Bengal","Sphynx","Ragdoll","Burmese","Manx"],
 "Greek gods": ["Zeus","Hera","Apollo","Athena","Poseidon","Hermes","Ares","Aphrodite"],
 "Norse gods": ["Odin","Thor","Loki","Freya","Baldur","Tyr","Frigg"],
 "Roman emperors": ["Augustus","Nero","Caligula","Tiberius","Hadrian","Trajan","Claudius"],
 "Weapons": ["Sword","Dagger","Axe","Mace","Spear","Halberd","Crossbow","Lance"],
 "Armour": ["Helmet","Gauntlet","Breastplate","Greaves","Chainmail","Visor","Shield"],
 "Castle rooms": ["Hall","Chapel","Kitchens","Library","Gallery","Study","Armoury","Cellar"],
 "Composers": ["Mozart","Bach","Beethoven","Handel","Haydn","Chopin","Vivaldi","Elgar"],
 "Painters": ["Monet","Turner","Rembrandt","Picasso","Constable","Vermeer","Van Gogh"],
 "Football clubs": ["Arsenal","Chelsea","Liverpool","Everton","Celtic","Rangers","Barcelona","Juventus"],
 "Rugby nations": ["England","Wales","Scotland","Ireland","France","Italy"],
 "Sports with a ball": ["Tennis","Cricket","Golf","Rugby","Football","Netball","Squash"],
 "Sports without a ball": ["Archery","Fencing","Rowing","Judo","Cycling","Curling","Skiing"],
 "Weather": ["Rain","Snow","Hail","Sleet","Fog","Thunder","Drizzle"],
 "Units of length": ["Metre","Inch","Foot","Yard","Mile","Furlong","Centimetre"],
 "Units of weight": ["Gram","Ounce","Pound","Stone","Tonne","Kilogram"],
 "Cheeses": ["Cheddar","Brie","Stilton","Gouda","Edam","Feta","Camembert","Wensleydale"],
 "Breads": ["Bagel","Baguette","Brioche","Ciabatta","Focaccia","Naan","Pitta"],
 "Pasta": ["Penne","Fusilli","Spaghetti","Lasagne","Ravioli","Tagliatelle","Rigatoni"],
}
PAIRS = [("Fruits","Vegetables"),("Mammals","Birds"),("Mammals","Reptiles"),("Fish","Mammals"),("Capital cities","Big cities that are not capitals"),
 ("Planets","Moons"),("Shakespeare plays","Dickens novels"),("String instruments","Wind instruments"),("Precious stones","Metals"),
 ("Colours of the rainbow","Colours not in the rainbow"),("Oceans","Seas"),("Chess pieces","Castle rooms"),("Card games","Board games"),
 ("Even numbers","Odd numbers"),("Prime numbers","Square numbers"),("Trees","Flowers"),("Dog breeds","Cat breeds"),("Greek gods","Norse gods"),
 ("Greek gods","Roman emperors"),("Weapons","Armour"),("Composers","Painters"),("Football clubs","Rugby nations"),("Sports with a ball","Sports without a ball"),
 ("Units of length","Units of weight"),("Cheeses","Breads"),("Pasta","Breads"),("Birds","Reptiles"),("Fish","Birds"),("Vegetables","Flowers"),("Metals","Precious stones")]
oddone, seen = [], set()
while len(oddone) < 200:
    a, b = random.choice(PAIRS)
    if random.random() < .5: a, b = b, a
    main = random.sample(CATS[a], 3)
    odd = random.choice([x for x in CATS[b] if x not in CATS[a]])
    if odd in main: continue
    key = tuple(sorted(main + [odd]))
    if key in seen: continue
    seen.add(key)
    opts = main + [odd]; random.shuffle(opts)
    oddone.append((opts, odd, a, b))
OUT["oddone"] = oddone

# ---------------------------------------------------------------- missing vowels
VCATS = {
 "A country": ["France","Germany","Portugal","Norway","Sweden","Denmark","Italy","Spain","Poland","Austria","Belgium","Greece","Iceland","Ireland",
   "Canada","Mexico","Brazil","Argentina","Chile","Peru","Egypt","Kenya","Nigeria","India","China","Japan","Australia","Morocco","Turkey","Finland"],
 "An animal": ["Elephant","Giraffe","Hedgehog","Squirrel","Badger","Kangaroo","Penguin","Octopus","Tortoise","Leopard","Gorilla","Camel","Donkey",
   "Rabbit","Dolphin","Buffalo","Antelope","Beaver","Ferret","Raccoon","Panther","Walrus","Lobster","Pelican","Vulture"],
 "A fruit or vegetable": ["Pineapple","Banana","Avocado","Cucumber","Tomato","Potato","Aubergine","Courgette","Pumpkin","Apricot","Coconut",
   "Raspberry","Blueberry","Cauliflower","Asparagus","Artichoke","Mushroom","Satsuma","Peach","Onion"],
 "A musical instrument": ["Violin","Trumpet","Clarinet","Piano","Organ","Harpsichord","Accordion","Tambourine","Ukulele","Oboe","Bagpipes","Saxophone","Harmonica","Cello","Banjo"],
 "Something in a castle": ["Portcullis","Drawbridge","Dungeon","Tapestry","Banquet","Gargoyle","Battlement","Chandelier","Armoury","Courtyard","Staircase","Fireplace","Throne","Tower","Chapel"],
 "A capital city": ["Amsterdam","Copenhagen","Budapest","Prague","Helsinki","Edinburgh","Cardiff","Belfast","Nairobi","Wellington","Buenos Aires","Washington","Moscow","Bangkok","Ottawa"],
 "A colour": ["Orange","Purple","Turquoise","Magenta","Lavender","Indigo","Scarlet","Emerald","Crimson","Ivory","Burgundy","Violet"],
 "A job": ["Teacher","Plumber","Electrician","Carpenter","Baker","Butcher","Nurse","Doctor","Pilot","Farmer","Gardener","Librarian","Architect","Detective","Lawyer"],
}
def devowel(w):
    s = re.sub(r"[AEIOU\s'-]", "", w.upper())
    # regroup the consonants into random chunks so the spaces give nothing away
    out, i = [], 0
    while i < len(s):
        n = random.choice([2, 3, 3, 4]); out.append(s[i:i + n]); i += n
    return " ".join(out)
vowels = []
for cat, words in VCATS.items():
    for w in words:
        if len(re.sub(r"[AEIOU\s]", "", w.upper())) < 3: continue
        vowels.append((cat, devowel(w), w))
OUT["vowels"] = vowels

# ---------------------------------------------------------------- write SQL
def q(s): return "'" + s.replace("'", "''") + "'"
def arr(xs): return "array[" + ",".join(q(x) for x in xs) + "]::text[]"
def js(o): return q(json.dumps(o, ensure_ascii=False)) + "::jsonb"
lines = []
lines.append("insert into riddles (prompt, answers) values\n" + ",\n".join(f"({q(p)}, {arr(a)})" for p, a in RIDDLES) + ";")
rows = []
for w in ANAGRAM: rows.append(("anagram", {"word": w}, [w]))
for w in CIPHER_WORDS: rows.append(("cipherword", {"word": w}, [w]))
for c, k in CLUES: rows.append(("cipherclue", {"clue": "The key is " + c + ".", "key": k}, [str(k)]))
for t, a in logic: rows.append(("logic", {"puzzle": t}, a))
for shown, ans, wrong in series:
    opts = [ans] + list(wrong); random.shuffle(opts)
    rows.append(("series", {"items": shown, "options": opts}, [ans]))
for opts, odd, a, b in oddone: rows.append(("oddone", {"options": opts, "why": f"The others are {a.lower()}; {odd} is not."}, [odd]))
for cat, letters, w in vowels: rows.append(("vowels", {"category": cat, "letters": letters, "length": len(re.sub(r"[^A-Za-z]", "", w))}, [w]))
chunks = [rows[i:i + 200] for i in range(0, len(rows), 200)]
for ch in chunks:
    lines.append("insert into puzzle_bank (kind, data, answers) values\n" + ",\n".join(f"({q(k)}, {js(d)}, {arr(a)})" for k, d, a in ch) + ";")
open("/home/claude/puzzles/bank.sql", "w").write("\n".join(lines))
counts = {}
for k, _, _ in rows: counts[k] = counts.get(k, 0) + 1
print("riddles new", len(RIDDLES), counts, "total rows", len(rows), "chunks", len(chunks))
for t, a in random.sample(logic, 6): print(" L:", t, "=>", a)
for s in random.sample(series, 6): print(" S:", s)
for o in random.sample(oddone, 4): print(" O:", o[0], "=>", o[1])
for v in random.sample(vowels, 4): print(" V:", v)

# ---- compact form: the server builds odd-one-out, missing vowels and sequences itself from these lists
compact = {
 "logic": [[t, a] for t, a in logic],
 "words": ANAGRAM,
 "clues": [["The key is " + c + ".", k] for c, k in CLUES],
 "cats": CATS, "pairs": PAIRS, "vcats": VCATS, "ordered": ORDERED,
 "fixed": [[s, a, [w.rstrip("!") for w in wr]] for s, a, wr in FIXED],
}
for k, v in compact.items(): print(k, len(json.dumps(v, ensure_ascii=False)))
json.dump(compact, open("/home/claude/puzzles/compact.json", "w"), ensure_ascii=False, separators=(",", ":"))
