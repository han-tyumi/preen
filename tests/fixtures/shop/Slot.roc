Slot := [Shelf, Window].{
	is_visible : Slot -> Bool
	is_visible = |slot| match slot {
		Shelf => False
		Window => True
	}
}
