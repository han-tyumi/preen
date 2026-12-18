import Bag
import Level
import Stash

Gear :: [].{

	## How many pieces are worth keeping, when the text is a level.
	worth_keeping : List(U64), Str -> Try(U64, [NotLevelUp])
	worth_keeping = |pieces, text| {
		level = U64.from_str(text) ? |_| NotLevelUp

		# Pieces of a lower level are never worn.
		kept = pieces.keep_if(|piece| !piece.is_lt(level.max(Level.first)))
		Ok(kept.len().min(Stash.size).min(Bag.size))
	}
}
