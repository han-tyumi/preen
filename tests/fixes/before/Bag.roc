Bag := [].{
	size : U64
	size = 33

	is_drink : Str -> Bool
	is_drink = |t| !(t.is_empty()) and t == "café"
}
