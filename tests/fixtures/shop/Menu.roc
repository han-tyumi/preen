Menu :: [].{
	is_drink : Str -> Bool
	is_drink = |name| ["café", "thé"].any(|d| d == name)
}
