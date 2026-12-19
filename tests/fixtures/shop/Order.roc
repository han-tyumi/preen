import discounts/Rate

Order :: [].{

	## `Rate.Options` is options, so this takes two arguments.
	cost : U64, U64, Rate.Options -> U64
	cost = |price, amount, { percent, most }| (price * amount * percent // 100).min(most)

	## `Rate.Kind` is a third argument.
	is_cheap : U64, U64, Rate.Kind -> Bool
	is_cheap = |price, amount, kind| match kind {
		Season => price * amount < 100
		Clearance => True
	}
}
