package catalog

// Pocket builds a first selection for a device with little room: a phone or
// a tablet. It takes, in this order and only while the total stays within
// half of the free space: the map's fonts and world overview, the essential
// set of each subject in the catalog's order, the smallest Wikipedia, and
// the best-tested assistant model that runs in memBytes of memory. The
// person can add to it or take from it afterwards.
func Pocket(c *Catalog, freeBytes int64, memBytes uint64) Selection {
	sel := Selection{Tiers: map[string]string{}, Regions: []string{}, Models: []string{}, Extra: []string{}}
	budget := freeBytes / 2
	fits := func(next Selection) bool {
		ids, err := c.Resolve(next)
		return err == nil && c.TotalSize(ids) <= budget
	}
	// try keeps a change to the selection only if the whole still fits.
	try := func(change func(*Selection)) {
		next := sel
		next.Tiers = map[string]string{}
		for k, v := range sel.Tiers {
			next.Tiers[k] = v
		}
		next.Models = append([]string{}, sel.Models...)
		next.Extra = append([]string{}, sel.Extra...)
		change(&next)
		if fits(next) {
			sel = next
		}
	}
	for _, it := range c.Items {
		if it.Kind == KindMapAssets || it.Kind == KindMapWorld {
			id := it.ID
			try(func(s *Selection) { s.Extra = append(s.Extra, id) })
		}
	}
	for _, cat := range c.Categories {
		if cat.Kind == "tiered" && len(cat.Tiers[TierNames[0]]) > 0 {
			id := cat.ID
			try(func(s *Selection) { s.Tiers[id] = TierNames[0] })
		}
	}
	if wiki := c.Category("wikipedia"); wiki != nil {
		var smallest *Option
		for i, o := range wiki.Options {
			if len(o.Items) == 0 {
				continue
			}
			if smallest == nil || c.TotalSize(o.Items) < c.TotalSize(smallest.Items) {
				smallest = &wiki.Options[i]
			}
		}
		if smallest != nil {
			try(func(s *Selection) { s.Wikipedia = smallest.ID })
		}
	}
	if m := modelFor(c, memBytes); m != nil {
		try(func(s *Selection) { s.Models = append(s.Models, m.ID) })
	}
	return sel
}

// FitsDevice reports whether a model runs well on a device that runs models
// from their files (the Apple app), which is allowed memBytes of memory.
// The file is memory-mapped, so it needs about its size plus a quarter for
// the context, within four fifths of what the app is allowed. (Measured on
// an iPhone 17 Pro Max: models up to 2.5 GB took 1.1 to 1.3 GB of the
// 6.4 GB allowed.) A computer running Ollama uses the catalog's ramGB.
func FitsDevice(it *Item, memBytes uint64) bool {
	return float64(it.Size)*1.25 <= float64(memBytes)*0.8
}

// modelFor is the best-tested model that runs well in memBytes, with no
// fallback to a model that does not fit.
func modelFor(c *Catalog, memBytes uint64) *Item {
	var best *Item
	for i := range c.Items {
		it := &c.Items[i]
		// A model with no file is for Ollama on a computer; a device that
		// runs models itself cannot download it.
		if it.Kind != KindModel || it.File == "" || it.Rank <= 0 || !FitsDevice(it, memBytes) {
			continue
		}
		if best == nil || it.Rank < best.Rank {
			best = it
		}
	}
	return best
}
