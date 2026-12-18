import Stash
import Level
import Bag

Gear := [].{

	## How many pieces are worth keeping, when the text is a level.
	worth_keeping : List(U64), Str -> Try(U64, [NotLevelUp])
	worth_keeping = |pieces, text| {
		level = U64.from_str(text).map_err(|_| NotLevelUp)?
		# Pieces of a lower level are never worn.
		kept = List.keep_if(pieces, |piece| !(piece.is_lt(level.max(Level.first))))
		Ok(kept.len().min(Stash.size).min(Bag.size))
	}
}
