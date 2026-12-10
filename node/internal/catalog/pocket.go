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

// modelFor is the best-tested model that runs comfortably in memBytes: the
// wizard's own rule (a quarter more memory than the model asks for), but
// with no fallback to a model that does not fit.
func modelFor(c *Catalog, memBytes uint64) *Item {
	memGB := float64(memBytes) / 1e9
	var best *Item
	for i := range c.Items {
		it := &c.Items[i]
		// A model with no file is for Ollama on a computer; a device that
		// runs models itself cannot download it.
		if it.Kind != KindModel || it.File == "" || it.Rank <= 0 || memGB < float64(it.RAMGB)*1.25 {
			continue
		}
		if best == nil || it.Rank < best.Rank {
			best = it
		}
	}
	return best
}
