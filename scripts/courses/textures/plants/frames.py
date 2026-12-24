"""How large the photographs are, in points; shared by render.py and cards.py."""
BOUGH_PX = 512            # a bough's length
TUFT_PX = 512             # a strip of meadow, 1.1 m
TREE_PX = {n: 128 for n in ("mugoLow", "mugoHigh", "hazel", "alder")}          # a tree's height; 376 for the others
VIEWS = 6                 # sides a tree is seen from
